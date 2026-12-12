#![cfg(feature="transport")]
use spyder_communication::{mailbox_transport::RouteRecord,mailbox::{self,Capabilities,MailboxStore,Request,Response},storage::Store,wire::CipherFrame};
use libp2p::{identity,PeerId};
use zeroize::Zeroizing;
use serde_json::json;
fn id()->PeerId{identity::Keypair::generate_ed25519().public().to_peer_id()}
#[test]
fn private_plan_pins_scope_and_encrypted_restart(){
    let own=id();let other=id();let relay=id();let caps=Capabilities::generate().unwrap();
    let value=json!({"owner":own.to_string(),"peer":other.to_string(),"read":[{"relay":relay.to_string(),"read":hex::encode(&caps.read[..])}],"write":[],"addresses":[{"relay":relay.to_string(),"address":format!("/ip4/127.0.0.1/tcp/4001/p2p/{relay}")}]});
    let bytes=Zeroizing::new(serde_json::to_vec(&value).unwrap());
    let dir=std::env::temp_dir().join(format!("spyder-mailbox-plan-{}",own));std::fs::create_dir(&dir).unwrap();let db=dir.join("local.sqlite");
    let mut s=Store::open(&db,Zeroizing::new([7;32])).unwrap();s.put_batch(&[("mailbox-routes-v1","scope",&bytes)]).unwrap();drop(s);
    let s=Store::open(&db,Zeroizing::new([7;32])).unwrap();let saved=s.get("mailbox-routes-v1","scope").unwrap().unwrap();
    let plan:RouteRecord=serde_json::from_slice(&saved).unwrap();let(read,write,addresses)=plan.decode_routes(own,other,"scope").unwrap();
    assert_eq!(read.len(),1);assert!(write.is_empty());assert_eq!(addresses.len(),1);assert_eq!(*read[0].read,*caps.read);
    assert!(plan.decode_routes(id(),other,"scope").is_err());assert!(plan.decode_routes(own,id(),"scope").is_err());
    let mut invalid=value.clone();invalid["addresses"][0]["address"]=json!(format!("/dns4/a.workers.dev/tcp/4001/p2p/{relay}"));
    let invalid:RouteRecord=serde_json::from_value(invalid).unwrap();assert!(invalid.decode_routes(own,other,"scope").is_err());
    drop(s);let raw=std::fs::read(&db).unwrap();assert!(!raw.windows(64).any(|v|v==hex::encode(&caps.read[..]).as_bytes()));std::fs::remove_dir_all(dir).unwrap();
}
#[test]
fn three_replicas_one_failure_and_duplicate_delete(){
    let frame=CipherFrame{version:1,kind:3,ciphertext:vec![1;32]};
    let mut nodes=Vec::new();for _ in 0..3{let c=Capabilities::generate().unwrap();let mut s=MailboxStore::open(std::path::Path::new(":memory:"),&[9;32]).unwrap();
        assert!(matches!(s.handle(Request::Register{read:*c.read,write_commitment:mailbox::write_hash(&c.write),admission:[9;32]},10).unwrap(),Response::Registered));
        assert!(matches!(s.handle(Request::Put{mailbox:c.id(),write:*c.write,frame:frame.clone()},11).unwrap(),Response::Stored{..}));nodes.push((s,c));}
    nodes.remove(0);for (mut s,c) in nodes{let Response::Packets{items}=s.handle(Request::Fetch{read:*c.read,limit:4},12).unwrap()else{panic!()};assert_eq!(items[0].frame.ciphertext,frame.ciphertext);
        for _ in 0..2{assert!(matches!(s.handle(Request::Delete{read:*c.read,packet:items[0].id},13).unwrap(),Response::Deleted));}
        s.handle(Request::Put{mailbox:c.id(),write:*c.write,frame:frame.clone()},14).unwrap();let Response::Packets{items}=s.handle(Request::Fetch{read:*c.read,limit:4},15).unwrap()else{panic!()};assert!(items.is_empty());}
}
