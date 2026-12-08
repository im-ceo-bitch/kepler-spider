#![cfg(feature="transport")]
use futures::StreamExt;
use libp2p::{identity,request_response::{Event,Message},swarm::SwarmEvent};
use spyder_communication::{transport,wire::{CipherFrame,TransportAck}};
use std::time::Duration;
/// Transport-only fixture, NOT a Signal or delivery-receipt test.
#[tokio::test]
async fn two_nodes_exchange_opaque_frames_over_quic(){
    let mut a=transport::build(identity::Keypair::generate_ed25519()).unwrap();
    let mut b=transport::build(identity::Keypair::generate_ed25519()).unwrap();
    let bp=*b.local_peer_id();b.listen_on("/ip4/127.0.0.1/udp/0/quic-v1".parse().unwrap()).unwrap();
    tokio::time::timeout(Duration::from_secs(20),async{
        let mut sent=false;
        loop{tokio::select!{
            ev=b.select_next_some()=>match ev{
                SwarmEvent::NewListenAddr{address,..} if !sent=>{transport::add_address(&mut a,bp,address);a.behaviour_mut().messages.send_request(&bp,CipherFrame{version:1,kind:3,ciphertext:vec![0x44,0x11,0x22]});sent=true;},
                SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::Message{message:Message::Request{request,channel,..},..}))=>{assert_eq!(request.ciphertext,vec![0x44,0x11,0x22]);b.behaviour_mut().messages.send_response(channel,TransportAck{accepted_for_processing:true}).unwrap();},_=>{}
            },
            ev=a.select_next_some()=>match ev{
                SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::Message{message:Message::Response{response,..},..}))=>{assert!(response.accepted_for_processing);break;},
                SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::OutboundFailure{error,..}))=>panic!("{error:?}"),_=>{}
            }
        }}
    }).await.unwrap();
}
