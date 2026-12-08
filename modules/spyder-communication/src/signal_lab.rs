//! Research adapter for upstream libsignal v0.86.0 (AGPL-3.0-only dependency).
//! No homegrown ratchet. In-memory state only: never enable for production or
//! reuse a lab identity after restarting. Persistent transactional stores pending.
use crate::{binding::VerifiedBinding, wire::{CipherFrame,MAX_CIPHERTEXT}};
use libsignal_protocol as signal;
use signal::{IdentityKeyStore, SessionStore, GenericSignedPreKey, PreKeyStore, SignedPreKeyStore, KyberPreKeyStore};
use rand09::Rng;
use rand09::{rngs::OsRng, TryRngCore as _};
use std::time::{SystemTime, UNIX_EPOCH};

pub struct LabSession { store: signal::InMemSignalProtocolStore }
fn now_ms()->Result<u64,String>{ SystemTime::now().duration_since(UNIX_EPOCH).map_err(|_| "invalid local clock")?.as_millis().try_into().map_err(|_| "invalid local clock".into()) }
fn remote(binding:&VerifiedBinding)->Result<(signal::ProtocolAddress,signal::IdentityKey),String>{
    if !binding.usable_at(now_ms()?) {return Err("expired peer binding".into());}
    let b=binding.binding();
    // Every enrolled Spyder device has a distinct address; Signal device number 1
    // is a fixed local namespace convention, not a globally allocated device ID.
    let addr=signal::ProtocolAddress::new(format!("{}:{}:{}",b.genesis_hash,b.identity_id,b.device_key),signal::DeviceId::new(1).map_err(|_| "invalid device number")?);
    let raw=hex::decode(&b.signal_identity).map_err(|_| "bad identity encoding")?;
    let id=signal::IdentityKey::decode(&raw).map_err(|_| "bad Signal identity")?;
    Ok((addr,id))
}
// Upstream returns CurveError for signatures and SignalProtocolError for protocol operations.
// Keep the diagnostic independent of the upstream error type and never expose key material.
fn crypto_err<E>(_:E)->String {"Signal operation rejected".into()}
async fn pin(store:&mut signal::InMemSignalProtocolStore,addr:&signal::ProtocolAddress,id:&signal::IdentityKey)->Result<(),String>{
    if let Some(old)=store.identity_store.get_identity(addr).await.map_err(crypto_err)? {
        if old!=*id {return Err("identity changed; explicit trust reset required".into());}
    } else { store.identity_store.save_identity(addr,id).await.map_err(crypto_err)?; }
    Ok(())
}
impl LabSession {
    /// Caller constructs lab-only keys/prekeys with libsignal. No wallet keys.
    pub fn new(store:signal::InMemSignalProtocolStore)->Self{Self{store}}
    /// Lab-only, fresh identity and one prekey bundle; do not reuse after restart.
    pub async fn generate() -> Result<(Self, signal::PreKeyBundle, String), String> {
        let mut rng=OsRng.unwrap_err();
        let identity=signal::IdentityKeyPair::generate(&mut rng);
        let registration:u32=rng.random_range(1..=16383);
        let mut store=signal::InMemSignalProtocolStore::new(identity,registration).map_err(crypto_err)?;
        let one=signal::KeyPair::generate(&mut rng);
        let signed=signal::KeyPair::generate(&mut rng);
        let pq=signal::kem::KeyPair::generate(signal::kem::KeyType::Kyber1024,&mut rng);
        let signed_sig=identity.private_key().calculate_signature(&signed.public_key.serialize(),&mut rng).map_err(crypto_err)?;
        let pq_sig=identity.private_key().calculate_signature(&pq.public_key.serialize(),&mut rng).map_err(crypto_err)?;
        let ts=signal::Timestamp::from_epoch_millis(now_ms()?);
        store.pre_key_store.save_pre_key(1u32.into(),&signal::PreKeyRecord::new(1u32.into(),&one)).await.map_err(crypto_err)?;
        store.signed_pre_key_store.save_signed_pre_key(1u32.into(),&signal::SignedPreKeyRecord::new(1u32.into(),ts,&signed,&signed_sig)).await.map_err(crypto_err)?;
        store.kyber_pre_key_store.save_kyber_pre_key(1u32.into(),&signal::KyberPreKeyRecord::new(1u32.into(),ts,&pq,&pq_sig)).await.map_err(crypto_err)?;
        let bundle=signal::PreKeyBundle::new(registration,signal::DeviceId::new(1).map_err(|_| "invalid device number")?,Some((1u32.into(),one.public_key)),1u32.into(),signed.public_key,signed_sig.to_vec(),1u32.into(),pq.public_key.clone(),pq_sig.to_vec(),*identity.identity_key()).map_err(crypto_err)?;
        let public=hex::encode(identity.identity_key().serialize());
        Ok((Self{store},bundle,public))
    }
    pub async fn establish(&mut self,peer:&VerifiedBinding,bundle:&signal::PreKeyBundle)->Result<(),String>{
        let (addr,id)=remote(peer)?;
        if *bundle.identity_key().map_err(crypto_err)?!=id || bundle.device_id().map_err(crypto_err)?!=signal::DeviceId::new(1).map_err(|_| "invalid device number")? {return Err("prekey bundle does not match verified device".into());}
        let mut stage=self.store.clone(); pin(&mut stage,&addr,&id).await?;
        if stage.session_store.load_session(&addr).await.map_err(crypto_err)?.is_some(){return Err("existing session; explicit rekey required".into());}
        let mut rng=OsRng.unwrap_err();
        signal::process_prekey_bundle(&addr,&mut stage.session_store,&mut stage.identity_store,bundle,SystemTime::now(),&mut rng).await.map_err(crypto_err)?;
        self.store=stage; Ok(())
    }
    pub async fn seal(&mut self,peer:&VerifiedBinding,plain:&[u8])->Result<CipherFrame,String>{
        if plain.is_empty()||plain.len()>MAX_CIPHERTEXT-8192{return Err("invalid plaintext size".into());}
        let (addr,id)=remote(peer)?;let mut stage=self.store.clone();pin(&mut stage,&addr,&id).await?;
        let mut rng=OsRng.unwrap_err();
        let encrypted=signal::message_encrypt(plain,&addr,&mut stage.session_store,&mut stage.identity_store,SystemTime::now(),&mut rng).await.map_err(crypto_err)?;
        let kind=encrypted.message_type() as u8;let ciphertext=encrypted.serialize().to_vec();
        // Protocol v4 required; no X3DH/legacy/cleartext fallback.
        if ciphertext.first().map(|b| b>>4)!=Some(4){return Err("unsupported Signal version".into());}
        let frame=CipherFrame{version:1,kind,ciphertext};frame.validate()?;self.store=stage;Ok(frame)
    }
    pub async fn open(&mut self,peer:&VerifiedBinding,frame:&CipherFrame)->Result<Vec<u8>,String>{
        frame.validate()?;
        if frame.ciphertext.first().map(|b| b>>4)!=Some(4){return Err("unsupported Signal version".into());}
        let (addr,id)=remote(peer)?;let mut stage=self.store.clone();pin(&mut stage,&addr,&id).await?;
        let msg=match frame.kind{
            2=>signal::CiphertextMessage::SignalMessage(signal::SignalMessage::try_from(frame.ciphertext.as_slice()).map_err(crypto_err)?),
            3=>{let pre=signal::PreKeySignalMessage::try_from(frame.ciphertext.as_slice()).map_err(crypto_err)?;if pre.identity_key()!=&id{return Err("sender identity mismatch".into());}signal::CiphertextMessage::PreKeySignalMessage(pre)},
            _=>return Err("unsupported ciphertext kind".into()),
        };
        let mut rng=OsRng.unwrap_err();
        let plain=signal::message_decrypt(&msg,&addr,&mut stage.session_store,&mut stage.identity_store,&mut stage.pre_key_store,&stage.signed_pre_key_store,&mut stage.kyber_pre_key_store,&mut rng).await.map_err(crypto_err)?;
        if plain.is_empty()||plain.len()>MAX_CIPHERTEXT-8192{return Err("invalid decoded size".into());}
        self.store=stage;Ok(plain)
    }
}
