#![cfg(feature="transport")]
use futures::StreamExt;
use libp2p::{identity, multiaddr::Protocol, request_response::{Event, Message}, swarm::SwarmEvent};
use spyder_communication::{direct_network::DirectNetwork, relay_node, transport, wire::{CipherFrame, TransportAck}};
use std::time::Duration;

/// Three real libp2p swarms; recipient has no direct listener. Transport-only
/// fixture, not an iPhone/NAT, Signal or delivery receipt verification.
#[tokio::test]
async fn opaque_frame_via_independent_relay() {
    let mut relay=relay_node::build(identity::Keypair::generate_ed25519()).unwrap();
    let mut a=transport::build(identity::Keypair::generate_ed25519()).unwrap();
    let mut b=transport::build(identity::Keypair::generate_ed25519()).unwrap();
    let rp=*relay.local_peer_id();let ap=*a.local_peer_id();let bp=*b.local_peer_id();
    relay.listen_on("/ip4/127.0.0.1/tcp/0".parse().unwrap()).unwrap();
    tokio::time::timeout(Duration::from_secs(30),async {
        let mut a_routes=None; let mut b_routes=None; let mut sent=false;
        loop { tokio::select! {
            ev=relay.select_next_some()=>if let SwarmEvent::NewListenAddr{address,..}=ev {
                if b_routes.is_none(){
                    relay.add_external_address(address.clone());
                    let pins=[address.with(Protocol::P2p(rp)).to_string()];
                    let mut routes=DirectNetwork::new(&pins,bp).unwrap();routes.maintain(&mut b);b_routes=Some(routes);
                    a_routes=Some(DirectNetwork::new(&pins,ap).unwrap());
                }
            },
            ev=b.select_next_some()=>match ev {
                SwarmEvent::NewListenAddr{address,..} if !sent && address.iter().any(|p|matches!(p,Protocol::P2pCircuit))=>{
                    a_routes.as_ref().unwrap().add_peer_routes(&mut a,bp);
                    a.behaviour_mut().messages.send_request(&bp,CipherFrame{version:1,kind:3,ciphertext:vec![7,8,9]});sent=true;
                },
                SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::Message{peer,message:Message::Request{request,channel,..},..}))=>{
                    assert_eq!(peer,ap);assert_eq!(request.ciphertext,vec![7,8,9]);
                    b.behaviour_mut().messages.send_response(channel,TransportAck{accepted_for_processing:true}).unwrap();
                },_=>{}
            },
            ev=a.select_next_some()=>match ev {
                SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::Message{peer,message:Message::Response{response,..},..}))=>{assert_eq!(peer,bp);assert!(response.accepted_for_processing);break},
                SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::OutboundFailure{error,..}))=>panic!("relay delivery failed: {error:?}"),_=>{}
            }
        }}
    }).await.unwrap();
}
