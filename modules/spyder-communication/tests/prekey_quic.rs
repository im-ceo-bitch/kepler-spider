#![cfg(feature="transport")]
use futures::StreamExt;
use libp2p::{identity,request_response::{Event,Message},swarm::SwarmEvent};
use spyder_communication::{binding::{Binding,SignedBinding},prekey::{Request,Response},transport};
use std::time::Duration;
/// Tests only the new wire protocol. The native host, not the codec, verifies signatures.
#[tokio::test]
async fn prekey_request_response_is_correlated_over_quic(){
    let mut a=transport::build(identity::Keypair::generate_ed25519()).unwrap();
    let mut b=transport::build(identity::Keypair::generate_ed25519()).unwrap();
    let ap=*a.local_peer_id();let bp=*b.local_peer_id();
    b.listen_on("/ip4/127.0.0.1/udp/0/quic-v1".parse().unwrap()).unwrap();
    let mut sent=None;
    tokio::time::timeout(Duration::from_secs(20),async{
        loop{tokio::select!{
            ev=b.select_next_some()=>match ev{
                SwarmEvent::NewListenAddr{address,..} if sent.is_none()=>{
                    transport::add_address(&mut a,bp,address);
                    let binding=Binding{chain_id:"fixture".into(),genesis_hash:"fixture".into(),identity_id:"fixture".into(),device_key:"fixture".into(),transport_public_key:"fixture".into(),signal_identity:"fixture".into(),issued_ms:1,expires_ms:2,suite:"fixture".into()};
                    sent=Some(a.behaviour_mut().prekeys.send_request(&bp,Request{name:"alice".into(),signed:SignedBinding{binding,signature:"fixture".into()}}));
                },
                SwarmEvent::Behaviour(transport::BehaviourEvent::Prekeys(Event::Message{peer,message:Message::Request{request,channel,..},..}))=>{
                    assert_eq!(peer,ap);assert_eq!(request.name,"alice");
                    b.behaviour_mut().prekeys.send_response(channel,Response::Rejected).unwrap();
                },_=>{}
            },
            ev=a.select_next_some()=>match ev{
                SwarmEvent::Behaviour(transport::BehaviourEvent::Prekeys(Event::Message{peer,message:Message::Response{request_id,response},..}))=>{
                    assert_eq!(peer,bp);assert_eq!(Some(request_id),sent);assert!(matches!(response,Response::Rejected));break;
                },
                SwarmEvent::Behaviour(transport::BehaviourEvent::Prekeys(Event::OutboundFailure{error,..}))=>panic!("{error:?}"),_=>{}
            }
        }}
    }).await.unwrap();
}
