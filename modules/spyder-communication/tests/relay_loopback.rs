#![cfg(feature="transport")]
use futures::StreamExt;
use libp2p::{identity, multiaddr::Protocol, relay, request_response::{Event, Message}, swarm::SwarmEvent};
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
    let mut a_routes: Option<DirectNetwork>=None;
    let mut b_routes: Option<DirectNetwork>=None;
    let mut direct=false;
    let mut reserved=false;
    let mut server_reserved=false;
    let mut listening=false;
    let mut sent=false;
    let mut circuit=false;
    let mut relayed_connection=false;
    let mut received=false;
    let mut ack=false;
    let mut tick=tokio::time::interval(Duration::from_millis(100));
    let result=tokio::time::timeout(Duration::from_secs(30),async {
        loop {
            if reserved && listening && server_reserved && !sent {
                a_routes.as_ref().unwrap().add_peer_routes(&mut a,bp);
                a.behaviour_mut().messages.send_request(&bp,CipherFrame{version:1,kind:3,ciphertext:vec![7,8,9]});
                sent=true; eprintln!("relay stage: frame queued");
            }
            if ack && received && circuit && relayed_connection { break; }
            tokio::select! {
                _=tick.tick()=>if let Some(routes)=b_routes.as_mut(){routes.maintain(&mut b);},
                ev=relay.select_next_some()=>match ev {
                    SwarmEvent::NewListenAddr{address,..} if b_routes.is_none()=>{
                        relay.add_external_address(address.clone());
                        let pins=[address.with(Protocol::P2p(rp)).to_string()];
                        let mut routes=DirectNetwork::new(&pins,bp).unwrap();routes.maintain(&mut b);b_routes=Some(routes);
                        a_routes=Some(DirectNetwork::new(&pins,ap).unwrap());
                        eprintln!("relay stage: TCP listener and pinned dial");
                    },
                    SwarmEvent::Behaviour(relay_node::BehaviourEvent::Relay(relay::Event::ReservationReqAccepted{src_peer_id,..}))=>{
                        assert_eq!(src_peer_id,bp);server_reserved=true;eprintln!("relay stage: server reserved");
                    },
                    SwarmEvent::Behaviour(relay_node::BehaviourEvent::Relay(relay::Event::CircuitReqAccepted{src_peer_id,dst_peer_id,..}))=>{
                        assert_eq!(src_peer_id,ap);assert_eq!(dst_peer_id,bp);circuit=true;eprintln!("relay stage: circuit accepted");
                    },
                    SwarmEvent::Behaviour(relay_node::BehaviourEvent::Relay(relay::Event::ReservationReqDenied{status,..}))=>panic!("relay reservation denied: {status:?}"),
                    SwarmEvent::Behaviour(relay_node::BehaviourEvent::Relay(relay::Event::CircuitReqDenied{status,..}))=>panic!("relay circuit denied: {status:?}"),
                    _=>{}
                },
                ev=b.select_next_some()=>match ev {
                    SwarmEvent::ConnectionEstablished{peer_id,connection_id,endpoint,..} if !endpoint.is_relayed()=>{
                        if peer_id==rp {direct=true;eprintln!("relay stage: authenticated direct connection");}
                        b_routes.as_mut().unwrap().connected(&mut b,peer_id,connection_id);
                    },
                    SwarmEvent::ConnectionClosed{peer_id,connection_id,..}=>if let Some(routes)=b_routes.as_mut(){routes.disconnected(&mut b,peer_id,connection_id);},
                    SwarmEvent::Behaviour(transport::BehaviourEvent::Relay(relay::client::Event::ReservationReqAccepted{relay_peer_id,renewal:false,..}))=>{
                        assert_eq!(relay_peer_id,rp);assert!(direct);reserved=true;
                        b_routes.as_mut().unwrap().reservation_ready(&mut b,rp);eprintln!("relay stage: client reserved");
                    },
                    SwarmEvent::NewListenAddr{address,..} if address.iter().any(|p|matches!(p,Protocol::P2pCircuit))=>{
                        listening=true;eprintln!("relay stage: circuit listener ready");
                    },
                    SwarmEvent::ListenerClosed{listener_id,reason,..}=>{
                        b_routes.as_mut().unwrap().closed(listener_id);panic!("relay listener closed: {reason:?}");
                    },
                    SwarmEvent::ListenerError{error,..}=>panic!("relay listener error: {error:?}"),
                    SwarmEvent::OutgoingConnectionError{peer_id,error,..} if peer_id==Some(rp)=>eprintln!("relay recipient dial: {error:?}"),
                    SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::Message{peer,message:Message::Request{request,channel,..},..}))=>{
                        assert_eq!(peer,ap);assert_eq!(request.ciphertext,vec![7,8,9]);received=true;
                        b.behaviour_mut().messages.send_response(channel,TransportAck{accepted_for_processing:true}).unwrap();
                    },_=>{}
                },
                ev=a.select_next_some()=>match ev {
                    SwarmEvent::ConnectionEstablished{peer_id,endpoint,..} if peer_id==bp=>{
                        assert!(endpoint.is_relayed(),"fixture must use relay");relayed_connection=true;
                    },
                    SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::Message{peer,message:Message::Response{response,..},..}))=>{
                        assert_eq!(peer,bp);assert!(response.accepted_for_processing);ack=true;
                    },
                    SwarmEvent::Behaviour(transport::BehaviourEvent::Messages(Event::OutboundFailure{error,..}))=>panic!("relay delivery failed: {error:?}"),_=>{}
                }
            }
        }
    }).await;
    assert!(result.is_ok(),"relay timeout: direct={direct}, client_reserved={reserved}, server_reserved={server_reserved}, listening={listening}, sent={sent}, circuit={circuit}, relayed={relayed_connection}, received={received}, ack={ack}");
}
