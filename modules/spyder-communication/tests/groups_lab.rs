#![cfg(feature="mls-lab")]
use openmls::prelude::{*,tls_codec::*};
use openmls_rust_crypto::OpenMlsRustCrypto;
use spyder_communication::groups::lab;
#[test]
fn independent_members_exchange_mls_application(){
 let a=OpenMlsRustCrypto::default();let b=OpenMlsRustCrypto::default();
 let (ac,asig)=lab::participant(&a,b"fixture-a".to_vec()).unwrap();let (bc,bsig)=lab::participant(&b,b"fixture-b".to_vec()).unwrap();
 let kp=KeyPackage::builder().build(lab::SUITE,&b,&bsig,bc).unwrap();
 let config=MlsGroupCreateConfig::builder().ciphersuite(lab::SUITE).build();let mut ga=MlsGroup::new(&a,&asig,&config,ac).unwrap();
 let (_,welcome,_)=ga.add_members(&a,&asig,core::slice::from_ref(kp.key_package())).unwrap();ga.merge_pending_commit(&a).unwrap();
 let raw=welcome.tls_serialize_detached().unwrap();let incoming=MlsMessageIn::tls_deserialize(&mut raw.as_slice()).unwrap();let MlsMessageBodyIn::Welcome(w)=incoming.extract() else{panic!("expected welcome")};
 let mut gb=StagedWelcome::new_from_welcome(&b,&MlsGroupJoinConfig::default(),w,Some(ga.export_ratchet_tree().into())).unwrap().into_group(&b).unwrap();
 let raw=lab::application(&mut ga,&a,&asig,b"hello group").unwrap().tls_serialize_detached().unwrap();let msg=MlsMessageIn::tls_deserialize(&mut raw.as_slice()).unwrap().try_into_protocol_message().unwrap();let p=gb.process_message(&b,msg).unwrap();let ProcessedMessageContent::ApplicationMessage(m)=p.into_content() else{panic!("expected application")};assert_eq!(m.into_bytes(),b"hello group");
}
