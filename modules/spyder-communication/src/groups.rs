//! MLS credential authorization: a separate MLS Ed25519 signing key is signed
//! by the enrolled Spyder device. Verify before accepting any MLS key package,
//! welcome, proposal, commit or changed credential. Never trust a display name.
use crate::binding::VerifiedBinding;
use ed25519_dalek::{Signature,VerifyingKey};
use serde::{Serialize,Deserialize};
#[derive(Clone,Debug,Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GroupCredential{pub chain_id:String,pub genesis_hash:String,pub identity_id:String,pub device_key:String,pub mls_key:[u8;32],pub expires_ms:u64,pub signature:Vec<u8>}
impl GroupCredential{
 pub fn signing_bytes(&self)->Result<Vec<u8>,String>{let mut b=b"SPYDER-MLS-CREDENTIAL-V1\0".to_vec();for s in [&self.chain_id,&self.genesis_hash,&self.identity_id,&self.device_key]{if s.is_empty()||s.len()>128||!s.is_ascii(){return Err("invalid credential context".into())}b.extend((s.len() as u16).to_be_bytes());b.extend(s.as_bytes());}b.extend(self.mls_key);b.extend(self.expires_ms.to_be_bytes());Ok(b)}
 pub fn verify(&self,device:&VerifiedBinding,now:u64)->Result<(),String>{let b=device.binding();if !device.usable_at(now)||self.expires_ms<=now||self.expires_ms>device.usable_until_ms()||self.chain_id!=b.chain_id||self.genesis_hash!=b.genesis_hash||self.identity_id!=b.identity_id||self.device_key!=b.device_key{return Err("MLS credential trust mismatch".into())}let mls=VerifyingKey::from_bytes(&self.mls_key).map_err(|_|"invalid MLS key")?;let raw:[u8;32]=hex::decode(&b.device_key).map_err(|_|"bad device key")?.try_into().map_err(|_|"bad key length")?;if mls.is_weak()||self.mls_key==raw||hex::encode(self.mls_key)==b.identity_id||hex::encode(self.mls_key)==b.transport_public_key{return Err("MLS key must be distinct".into())}let v=VerifyingKey::from_bytes(&raw).map_err(|_|"invalid device key")?;let sig=Signature::from_slice(&self.signature).map_err(|_|"invalid signature length")?;v.verify_strict(&self.signing_bytes()?,&sig).map_err(|_|"invalid MLS credential signature".into())}
}
/// Lab only: upstream MLS primitives. Storage provider, authorization of every
/// leaf/commit, durable epoch ordering and relay fan-out are release gates.
#[cfg(feature="mls-lab")]
pub mod lab{
 use openmls::prelude::*;
 use openmls_basic_credential::SignatureKeyPair;
 use openmls_rust_crypto::OpenMlsRustCrypto;
 pub const SUITE:Ciphersuite=Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;
 pub fn participant(provider:&OpenMlsRustCrypto,identity:Vec<u8>)->Result<(CredentialWithKey,SignatureKeyPair),String>{let signer=SignatureKeyPair::new(SUITE.signature_algorithm()).map_err(|_|"MLS signer failure")?;signer.store(provider.storage()).map_err(|_|"MLS key storage failure")?;let credential=CredentialWithKey{credential:BasicCredential::new(identity).into(),signature_key:signer.public().into()};Ok((credential,signer))}
 pub fn application(group:&mut MlsGroup,provider:&OpenMlsRustCrypto,signer:&SignatureKeyPair,bytes:&[u8])->Result<MlsMessageOut,String>{if bytes.is_empty()||bytes.len()>24*1024{return Err("invalid MLS application size".into())}group.create_message(provider,signer,bytes).map_err(|_|"MLS encryption failure".into())}
}
