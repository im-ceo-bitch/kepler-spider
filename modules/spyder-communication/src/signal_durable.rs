//! Persistent one-device Signal adapter. All writes are staged in the existing
//! encrypted RatchetTxn and committed by Messenger with journal/outbox changes.
//! One writer per database; never clone or publish private protocol state.
//! Requires independent security review and authenticated one-time bundle distribution.
use crate::{binding::VerifiedBinding, messaging::{RatchetTxn,TransactionalSession},wire::{CipherFrame,MAX_CIPHERTEXT}};
use libsignal_protocol as sig;
use sig::{GenericSignedPreKey,IdentityKeyStore,SessionStore,PreKeyStore,SignedPreKeyStore,KyberPreKeyStore};
use async_trait::async_trait;
use rand09::{Rng,TryRngCore as _,rngs::OsRng};
use sha2::{Digest,Sha256};
use std::{cell::RefCell,time::{SystemTime,UNIX_EPOCH}};
use zeroize::Zeroizing;
type R<T> = Result<T,String>;
type S<T> = sig::error::Result<T>;
const IDENTITY:&str="signal.identity.v1";
const REG:&str="signal.registration.v1";
const NEXT:&str="signal.next-prekey.v1";
fn rejected<E>(_:E)->String {"Signal operation rejected".into()}
fn storage_error<E>(_:E)->sig::SignalProtocolError {sig::SignalProtocolError::InvalidState("spyder-storage","protocol record rejected".into())}
fn now()->R<u64>{SystemTime::now().duration_since(UNIX_EPOCH).map_err(rejected)?.as_millis().try_into().map_err(rejected)}
fn endpoint(v:&VerifiedBinding)->R<(sig::ProtocolAddress,sig::IdentityKey)>{
    if !v.usable_at(now()?) {return Err("expired Signal endpoint".into())}
    let b=v.binding();let id=sig::IdentityKey::decode(&hex::decode(&b.signal_identity).map_err(rejected)?).map_err(rejected)?;
    let address=sig::ProtocolAddress::new(format!("{}:{}:{}",b.genesis_hash,b.identity_id,b.device_key),sig::DeviceId::new(1).map_err(rejected)?);
    Ok((address,id))
}
fn session_key(addr:&sig::ProtocolAddress)->String {format!("signal.session.{}",hex::encode(Sha256::digest(addr.to_string().as_bytes())))}
fn identity_key(addr:&sig::ProtocolAddress)->String {format!("signal.pin.{}",hex::encode(Sha256::digest(addr.to_string().as_bytes())))}
fn allocation_key(addr:&sig::ProtocolAddress)->String {format!("signal.alloc.{}",hex::encode(Sha256::digest(addr.to_string().as_bytes())))}
fn allocation_owner_value(addr:&sig::ProtocolAddress,key:&sig::IdentityKey)->String{format!("{}:{}",allocation_key(addr),hex::encode(key.serialize()))}
fn allocation_owner(id:u32)->String{format!("signal.owner.{id}")}
fn pre(id:u32)->String{format!("signal.pre.{id}")}
fn signed(id:u32)->String{format!("signal.signed.{id}")}
fn kyber(id:u32)->String{format!("signal.kyber.{id}")}
fn bytes(v:u32)->Zeroizing<Vec<u8>>{Zeroizing::new(v.to_be_bytes().to_vec())}
fn read_u32(tx:&RatchetTxn<'_>,key:&str)->R<u32>{let b=tx.get(key)?.ok_or("missing Signal state")?;Ok(u32::from_be_bytes(b.as_slice().try_into().map_err(rejected)?))}
fn local_identity(tx:&RatchetTxn<'_>,local:&VerifiedBinding)->R<sig::IdentityKeyPair>{
    let (_,expected)=endpoint(local)?;let raw=tx.get(IDENTITY)?.ok_or("Signal identity not provisioned")?;
    let key=sig::IdentityKeyPair::try_from(raw.as_slice()).map_err(rejected)?;
    let derived=sig::IdentityKeyPair::try_from(key.private_key().clone()).map_err(rejected)?;
    if key.identity_key()!=&expected||derived.identity_key()!=&expected{return Err("local Signal key mismatch".into())}Ok(key)
}
fn provision_identity(tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,key:&sig::IdentityKeyPair)->R<()> {
    let (_,expected)=endpoint(local)?;
    let derived=sig::IdentityKeyPair::try_from(key.private_key().clone()).map_err(rejected)?;
    if key.identity_key()!=&expected||derived.identity_key()!=&expected{return Err("local Signal key mismatch".into())}
    if tx.get(IDENTITY)?.is_some(){local_identity(tx,local)?;read_u32(tx,REG)?;read_u32(tx,NEXT)?;return Ok(())}
    // Do not recreate partially lost protocol state.
    if tx.get(REG)?.is_some()||tx.get(NEXT)?.is_some(){return Err("incomplete Signal identity".into())}
    let mut rng=OsRng.unwrap_err();
    tx.put(IDENTITY,Zeroizing::new(key.serialize().into_vec()))?;
    tx.put(REG,bytes(rng.random_range(1..=16383)))?;tx.put(NEXT,bytes(1))
}
/// No last-resort Kyber keys. Each returned bundle is for a single allocation.
/// The host must distribute each bundle to at most one authenticated initiator.
/// Never publish the returned bundle before the caller commits the transaction.
fn issue_bundle(tx:&mut RatchetTxn<'_>,local:&VerifiedBinding)->R<sig::PreKeyBundle>{
    let key=local_identity(tx,local)?;let reg=read_u32(tx,REG)?;let n=read_u32(tx,NEXT)?;
    if n==0||n==u32::MAX{return Err("prekey identifier exhausted".into())}
    if tx.get(&pre(n))?.is_some()||tx.get(&signed(n))?.is_some()||tx.get(&kyber(n))?.is_some(){return Err("prekey identifier reused".into())}
    let mut rng=OsRng.unwrap_err();let one=sig::KeyPair::generate(&mut rng);let sp=sig::KeyPair::generate(&mut rng);
    let pq=sig::kem::KeyPair::generate(sig::kem::KeyType::Kyber1024,&mut rng);
    let sp_sig=key.private_key().calculate_signature(&sp.public_key.serialize(),&mut rng).map_err(rejected)?;
    let pq_sig=key.private_key().calculate_signature(&pq.public_key.serialize(),&mut rng).map_err(rejected)?;
    let timestamp=sig::Timestamp::from_epoch_millis(now()?);
    let one_record=sig::PreKeyRecord::new(n.into(),&one);
    let sp_record=sig::SignedPreKeyRecord::new(n.into(),timestamp,&sp,&sp_sig);
    let pq_record=sig::KyberPreKeyRecord::new(n.into(),timestamp,&pq,&pq_sig);
    tx.put(&pre(n),Zeroizing::new(one_record.serialize().map_err(rejected)?))?;
    tx.put(&signed(n),Zeroizing::new(sp_record.serialize().map_err(rejected)?))?;
    tx.put(&kyber(n),Zeroizing::new(pq_record.serialize().map_err(rejected)?))?;
    tx.put(NEXT,bytes(n+1))?;
    sig::PreKeyBundle::new(reg,sig::DeviceId::new(1).map_err(rejected)?,Some((n.into(),one.public_key)),n.into(),sp.public_key,sp_sig.to_vec(),n.into(),pq.public_key.clone(),pq_sig.to_vec(),*key.identity_key()).map_err(rejected)
}
// libsignal requires separate mutable store references. This short-lived view
// shares only the transaction overlay, never a second DB or an async lock.
// Each RefCell borrow ends before returning from the synchronous callback body.
struct Records<'a,'b,'c>{tx:&'a RefCell<&'b mut RatchetTxn<'c>>,address:&'a sig::ProtocolAddress,expected:sig::IdentityKey,local:sig::IdentityKeyPair,registration:u32}
impl Records<'_, '_, '_>{
    fn get(&self,k:&str)->S<Option<Zeroizing<Vec<u8>>>>{self.tx.borrow().get(k).map_err(storage_error)}
    fn put(&self,k:&str,v:Vec<u8>)->S<()>{self.tx.borrow_mut().put(k,Zeroizing::new(v)).map_err(storage_error)}
    fn delete(&self,k:&str)->S<()>{self.tx.borrow_mut().delete(k).map_err(storage_error)}
    fn check_allocation(&self,id:u32)->S<()> {
        if let Some(owner)=self.get(&allocation_owner(id))?{if owner.as_slice()!=allocation_owner_value(self.address,&self.expected).as_bytes(){return Err(storage_error(()))}}Ok(())
    }
    fn check(&self,a:&sig::ProtocolAddress)->S<()>{if a!=self.address{return Err(sig::SignalProtocolError::UntrustedIdentity(a.clone()))}Ok(())}
}
#[async_trait(?Send)]
impl IdentityKeyStore for Records<'_, '_, '_>{
    async fn get_identity_key_pair(&self)->S<sig::IdentityKeyPair>{Ok(self.local)}
    async fn get_local_registration_id(&self)->S<u32>{Ok(self.registration)}
    async fn save_identity(&mut self,a:&sig::ProtocolAddress,id:&sig::IdentityKey)->S<sig::IdentityChange>{
        self.check(a)?;if id!=&self.expected{return Err(sig::SignalProtocolError::UntrustedIdentity(a.clone()))}
        if self.get_identity(a).await?.is_some_and(|old|old!=*id){return Err(sig::SignalProtocolError::UntrustedIdentity(a.clone()))}
        self.put(&identity_key(a),id.serialize().into_vec())?;Ok(sig::IdentityChange::NewOrUnchanged)
    }
    async fn is_trusted_identity(&self,a:&sig::ProtocolAddress,id:&sig::IdentityKey,_:sig::Direction)->S<bool>{
        self.check(a)?;Ok(id==&self.expected&&self.get_identity(a).await?.is_none_or(|old|old==*id))
    }
    async fn get_identity(&self,a:&sig::ProtocolAddress)->S<Option<sig::IdentityKey>>{self.check(a)?;self.get(&identity_key(a))?.map(|raw|sig::IdentityKey::decode(&raw)).transpose()}
}
#[async_trait(?Send)]
impl SessionStore for Records<'_, '_, '_>{
    async fn load_session(&self,a:&sig::ProtocolAddress)->S<Option<sig::SessionRecord>>{self.check(a)?;self.get(&session_key(a))?.map(|raw|sig::SessionRecord::deserialize(&raw)).transpose()}
    async fn store_session(&mut self,a:&sig::ProtocolAddress,r:&sig::SessionRecord)->S<()>{self.check(a)?;self.put(&session_key(a),r.serialize()?)}
}
#[async_trait(?Send)]
impl PreKeyStore for Records<'_, '_, '_>{
    async fn get_pre_key(&self,id:sig::PreKeyId)->S<sig::PreKeyRecord>{self.check_allocation(id.into())?;let raw=self.get(&pre(id.into()))?.ok_or(sig::SignalProtocolError::InvalidPreKeyId)?;sig::PreKeyRecord::deserialize(&raw)}
    async fn save_pre_key(&mut self,_:sig::PreKeyId,_:&sig::PreKeyRecord)->S<()>{Err(storage_error(()))}
    async fn remove_pre_key(&mut self,id:sig::PreKeyId)->S<()>{self.check_allocation(id.into())?;self.delete(&pre(id.into()))}
}
#[async_trait(?Send)]
impl SignedPreKeyStore for Records<'_, '_, '_>{
    async fn get_signed_pre_key(&self,id:sig::SignedPreKeyId)->S<sig::SignedPreKeyRecord>{self.check_allocation(id.into())?;let raw=self.get(&signed(id.into()))?.ok_or(sig::SignalProtocolError::InvalidSignedPreKeyId)?;sig::SignedPreKeyRecord::deserialize(&raw)}
    async fn save_signed_pre_key(&mut self,_:sig::SignedPreKeyId,_:&sig::SignedPreKeyRecord)->S<()>{Err(storage_error(()))}
}
#[async_trait(?Send)]
impl KyberPreKeyStore for Records<'_, '_, '_>{
    async fn get_kyber_pre_key(&self,id:sig::KyberPreKeyId)->S<sig::KyberPreKeyRecord>{self.check_allocation(id.into())?;let raw=self.get(&kyber(id.into()))?.ok_or(sig::SignalProtocolError::InvalidKyberPreKeyId)?;sig::KyberPreKeyRecord::deserialize(&raw)}
    async fn save_kyber_pre_key(&mut self,_:sig::KyberPreKeyId,_:&sig::KyberPreKeyRecord)->S<()>{Err(storage_error(()))}
    async fn mark_kyber_pre_key_used(&mut self,id:sig::KyberPreKeyId,ec:sig::SignedPreKeyId,_:&sig::PublicKey)->S<()>{
        let n:u32=id.into();let e:u32=ec.into();self.check_allocation(n)?;if n!=e||self.get(&kyber(n))?.is_none(){return Err(sig::SignalProtocolError::InvalidKyberPreKeyId)}
        self.delete(&kyber(n))?;self.delete(&signed(n))
    }
}
/// Stateless adapter: restarting the process recreates this object, NOT its keys.
#[derive(Default)]
pub struct DurableSignal;
impl DurableSignal{
    pub(crate) fn prepare(tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,key:&sig::IdentityKeyPair)->R<()>{provision_identity(tx,local,key)}
    pub(crate) fn provision(tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,key:&sig::IdentityKeyPair)->R<sig::PreKeyBundle>{provision_identity(tx,local,key)?;issue_bundle(tx,local)}
    pub(crate) fn replenish(tx:&mut RatchetTxn<'_>,local:&VerifiedBinding)->R<sig::PreKeyBundle>{issue_bundle(tx,local)}
    /// Consult the same durable records as session establishment before
    /// adding a continuity record to a journal from an older installation.
    #[cfg(feature="transport")]
    pub(crate) fn check_previous_pin(tx: &RatchetTxn<'_>, peer: &VerifiedBinding) -> R<()> {
        let (address, expected) = endpoint(peer)?;
        if let Some(raw) = tx.get(&identity_key(&address))? {
            if sig::IdentityKey::decode(&raw).map_err(rejected)? != expected {
                return Err("previous session identity changed".into());
            }
        } else if tx.get(&session_key(&address))?.is_some() {
            return Err("missing session pin".into());
        }
        if let Some(raw) = tx.get(&allocation_key(&address))? {
            if raw.get(4..37) != Some(expected.serialize().as_ref()) {
                return Err("previous allocation identity changed".into());
            }
        }
        Ok(())
    }
    pub(crate) fn ready(tx:&RatchetTxn<'_>,peer:&VerifiedBinding)->R<bool>{
        let (address,expected)=endpoint(peer)?;
        if let Some(raw)=tx.get(&session_key(&address))?{
            let pinned=tx.get(&identity_key(&address))?.ok_or("missing session pin")?;
            if sig::IdentityKey::decode(&pinned).map_err(rejected)?!=expected{return Err("session pin changed".into())}
            sig::SessionRecord::deserialize(&raw).map_err(rejected)?;Ok(true)
        }else{Ok(false)}
    }
    /// One persistent allocation per verified device, including retries/restarts.
    /// Cap allocations until a reviewed expiry/retirement policy is implemented.
    pub(crate) fn allocate(tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,encode:impl FnOnce(sig::PreKeyBundle)->R<Vec<u8>>)->R<Vec<u8>>{
        let (address,expected)=endpoint(peer)?;let scope=allocation_key(&address);
        if Self::ready(tx,peer)?{return Err("session already exists".into())}
        let owner=allocation_owner_value(&address,&expected);let expected=expected.serialize().into_vec();
        if let Some(raw)=tx.get(&scope)?{
            if raw.len()<37||raw[4..37]!=expected[..]{return Err("allocation identity changed".into())}
            let id=u32::from_be_bytes(raw[..4].try_into().map_err(rejected)?);
            if tx.get(&pre(id))?.is_none()||tx.get(&signed(id))?.is_none()||tx.get(&kyber(id))?.is_none(){return Err("allocation consumed; explicit recovery required".into())}
            return Ok(raw[37..].to_vec())
        }
        let n=read_u32(tx,NEXT)?;if n>256{return Err("prekey allocation capacity reached".into())}
        let bundle=issue_bundle(tx,local)?;let encoded=encode(bundle)?;
        if encoded.is_empty()||encoded.len()>8192||expected.len()!=33{return Err("invalid allocation encoding".into())}
        let mut record=n.to_be_bytes().to_vec();record.extend_from_slice(&expected);record.extend_from_slice(&encoded);
        tx.put(&scope,Zeroizing::new(record))?;tx.put(&allocation_owner(n),Zeroizing::new(owner.into_bytes()))?;Ok(encoded)
    }
    pub(crate) async fn establish(tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,bundle:&sig::PreKeyBundle)->R<()> {
        let (address,expected)=endpoint(peer)?;let key=local_identity(tx,local)?;let reg=read_u32(tx,REG)?;
        if *bundle.identity_key().map_err(rejected)?!=expected||bundle.device_id().map_err(rejected)?!=sig::DeviceId::new(1).map_err(rejected)?{return Err("prekey bundle mismatch".into())}
        let signed_id:u32=bundle.signed_pre_key_id().map_err(rejected)?.into();
        let kyber_id:u32=bundle.kyber_pre_key_id().map_err(rejected)?.into();
        let one_id:u32=bundle.pre_key_id().map_err(rejected)?.ok_or("missing one-time prekey")?.into();
        if signed_id==0||signed_id!=kyber_id||signed_id!=one_id{return Err("invalid one-time bundle identifiers".into())}
        let shared=RefCell::new(tx);let view=||Records{tx:&shared,address:&address,expected,local:key,registration:reg};let mut sessions=view();let mut identities=view();
        if sessions.load_session(&address).await.map_err(rejected)?.is_some(){return Err("session already exists".into())}
        identities.save_identity(&address,&expected).await.map_err(rejected)?;
        let mut rng=OsRng.unwrap_err();sig::process_prekey_bundle(&address,&mut sessions,&mut identities,bundle,SystemTime::now(),&mut rng).await.map_err(rejected)
    }
}
impl TransactionalSession for DurableSignal{
    async fn seal(&self,tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,plain:&[u8])->R<CipherFrame>{
        if plain.is_empty()||plain.len()>MAX_CIPHERTEXT-8192{return Err("invalid plaintext size".into())}
        let (address,expected)=endpoint(peer)?;let key=local_identity(tx,local)?;let reg=read_u32(tx,REG)?;
        let shared=RefCell::new(tx);let view=||Records{tx:&shared,address:&address,expected,local:key,registration:reg};let mut sessions=view();let mut identities=view();
        identities.save_identity(&address,&expected).await.map_err(rejected)?;
        let mut rng=OsRng.unwrap_err();let encrypted=sig::message_encrypt(plain,&address,&mut sessions,&mut identities,SystemTime::now(),&mut rng).await.map_err(rejected)?;
        let frame=CipherFrame{version:1,kind:encrypted.message_type() as u8,ciphertext:encrypted.serialize().to_vec()};
        frame.validate()?;if frame.ciphertext.first().map(|b|b>>4)!=Some(4){return Err("unsupported Signal version".into())}Ok(frame)
    }
    async fn open(&self,tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,frame:&CipherFrame)->R<Zeroizing<Vec<u8>>>{
        frame.validate()?;if frame.ciphertext.first().map(|b|b>>4)!=Some(4){return Err("unsupported Signal version".into())}
        let (address,expected)=endpoint(peer)?;let key=local_identity(tx,local)?;let reg=read_u32(tx,REG)?;
        let msg=match frame.kind{2=>sig::CiphertextMessage::SignalMessage(sig::SignalMessage::try_from(frame.ciphertext.as_slice()).map_err(rejected)?),3=>{let p=sig::PreKeySignalMessage::try_from(frame.ciphertext.as_slice()).map_err(rejected)?;if p.identity_key()!=&expected{return Err("sender identity mismatch".into())}sig::CiphertextMessage::PreKeySignalMessage(p)},_=>return Err("unsupported ciphertext kind".into())};
        let shared=RefCell::new(tx);let view=||Records{tx:&shared,address:&address,expected,local:key,registration:reg};let mut sessions=view();let mut identities=view();let mut prekeys=view();let signed=view();let mut kyber=view();
        identities.save_identity(&address,&expected).await.map_err(rejected)?;
        let mut rng=OsRng.unwrap_err();let plain=Zeroizing::new(sig::message_decrypt(&msg,&address,&mut sessions,&mut identities,&mut prekeys,&signed,&mut kyber,&mut rng).await.map_err(rejected)?);
        if plain.is_empty()||plain.len()>MAX_CIPHERTEXT-8192{return Err("invalid decoded size".into())}Ok(plain)
    }
}
