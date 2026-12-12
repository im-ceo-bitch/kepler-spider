#![cfg(feature="transport")]
use futures::StreamExt;
use libp2p::{identity,request_response::{self,Event,Message},swarm::SwarmEvent,SwarmBuilder};
use spyder_communication::{mailbox::{self,Capabilities,MailboxStore,Request,Response},mailbox_transport,transport,wire::CipherFrame};
use std::time::Duration;
#[tokio::test]
async fn offline_mailbox_roundtrip_over_quic(){
 let mut node=SwarmBuilder::with_new_identity().with_tokio().with_quic().with_behaviour(|_|mailbox_transport::behaviour(request_response::ProtocolSupport::Inbound)).unwrap().build();
 let rp=*node.local_peer_id();node.listen_on("/ip4/127.0.0.1/udp/0/quic-v1".parse().unwrap()).unwrap();
 let mut a=transport::build(identity::Keypair::generate_ed25519()).unwrap();let mut b=transport::build(identity::Keypair::generate_ed25519()).unwrap();
 let mut store=MailboxStore::open(std::path::Path::new(":memory:"),&[9;32]).unwrap();let caps=Capabilities::generate().unwrap();let frame=CipherFrame{version:1,kind:3,ciphertext:vec![1,2,3,4]};let id=mailbox::packet_id(&caps.id(),&frame);let mut stage=0;
 assert!(matches!(store.handle(Request::Register{read:*caps.read,write_commitment:mailbox::write_hash(&caps.write),admission:[9;32]},100).unwrap(),Response::Registered));
 tokio::time::timeout(Duration::from_secs(30),async{loop{tokio::select!{
  ev=node.select_next_some()=>match ev{
   SwarmEvent::NewListenAddr{address,..} if stage==0=>{stage=1;transport::add_address(&mut a,rp,address.clone());transport::add_address(&mut b,rp,address);b.behaviour_mut().mailboxes.send_request(&rp,Request::Register{read:*caps.read,write_commitment:mailbox::write_hash(&caps.write),admission:[9;32]});},
   SwarmEvent::Behaviour(Event::Message{message:Message::Request{request,channel,..},..})=>{let response=store.handle_network(request,100).unwrap();node.behaviour_mut().send_response(channel,response).unwrap();},_=>{}},
  ev=a.select_next_some()=>match ev{
   SwarmEvent::Behaviour(transport::BehaviourEvent::Mailboxes(Event::Message{peer,message:Message::Response{response,..},..}))=>{assert_eq!(peer,rp);assert!(matches!(response,Response::Stored{packet} if packet==id));assert_eq!(stage,2);stage=3;b.behaviour_mut().mailboxes.send_request(&rp,Request::Fetch{read:*caps.read,limit:4});},
   SwarmEvent::Behaviour(transport::BehaviourEvent::Mailboxes(Event::OutboundFailure{error,..}))=>panic!("{error:?}"),_=>{}},
  ev=b.select_next_some()=>match ev{
   SwarmEvent::Behaviour(transport::BehaviourEvent::Mailboxes(Event::Message{peer,message:Message::Response{response,..},..}))=>{assert_eq!(peer,rp);match response{
    Response::Rejected if stage==1=>{assert_eq!(stage,1);stage=2;a.behaviour_mut().mailboxes.send_request(&rp,Request::Put{mailbox:caps.id(),write:*caps.write,frame:frame.clone()});},
    Response::Packets{items}=>{if stage==3{assert_eq!(items.len(),1);assert_eq!(items[0].id,id);assert_eq!(items[0].frame.ciphertext,frame.ciphertext);stage=4;b.behaviour_mut().mailboxes.send_request(&rp,Request::Delete{read:*caps.read,packet:id});}else{assert_eq!(stage,5);assert!(items.is_empty());break;}},
    Response::Deleted=>{assert_eq!(stage,4);stage=5;b.behaviour_mut().mailboxes.send_request(&rp,Request::Fetch{read:*caps.read,limit:4});},_=>panic!("unexpected response")}},
   SwarmEvent::Behaviour(transport::BehaviourEvent::Mailboxes(Event::OutboundFailure{error,..}))=>panic!("{error:?}"),_=>{}}
 }}}).await.unwrap();
}
