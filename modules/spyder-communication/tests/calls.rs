use spyder_communication::calls::{self, Body, Call, Effect, EndReason, InviteWindow, Kind, Phase, Signal};
fn sdp()->String {format!("v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=fingerprint:sha-256 {}\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=rtpmap:111 opus/48000/2\r\n",vec!["AB";32].join(":"))}
#[test]fn reject_insecure_sdp_and_invalid_signals(){
    assert!(calls::validate_sdp(&sdp()).is_ok());
    assert!(calls::validate_sdp(&sdp().replace("UDP/TLS/RTP/SAVPF","RTP/AVP")).is_err());
    assert!(calls::validate_sdp(&sdp().replace("sha-256","sha-1")).is_err());
    assert!(calls::validate_sdp(&(sdp()+"a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:bad\r\n")).is_err());
    let mut signal=Signal{call_id:"a".repeat(32),generation:0,body:Body::Ice{candidate:"candidate:1 1 udp 1 192.0.2.1 5000 typ host".into(),mid:"0".into(),mline:0}};
    assert!(signal.validate().is_ok());signal.generation=4;assert!(signal.validate().is_err());
}
#[test]fn consent_identity_and_connected_lifecycle(){
    let (mut a,offer)=Call::outgoing([1;32],Kind::Voice,sdp(),100).unwrap();
    let mut b=Call::incoming([2;32],&offer,100).unwrap();
    assert_eq!(b.phase(),Phase::Ringing);
    assert!(b.answer([2;32],sdp(),101).is_err());
    assert!(b.accept([9;32],101).is_err());
    assert_eq!(b.accept([2;32],101).unwrap(),Effect::ApplyOffer(sdp()));
    assert!(b.connected([2;32],0,101).is_err());
    b.remote_applied([2;32],0,102).unwrap();let answer=b.answer([2;32],sdp(),103).unwrap();
    assert_eq!(a.receive([1;32],&answer,104).unwrap(),Effect::ApplyAnswer(sdp()));
    a.remote_applied([1;32],0,105).unwrap();a.connected([1;32],0,106).unwrap();b.connected([2;32],0,106).unwrap();
    assert_eq!(a.phase(),Phase::Active);
    let restart=b.disconnected([2;32],107).unwrap().unwrap();assert_eq!(a.receive([1;32],&restart,108).unwrap(),Effect::MakeRestartOffer);
    let offer=a.restart_offer([1;32],sdp(),109).unwrap();assert_eq!(offer.generation,1);
    assert_eq!(b.receive([2;32],&offer,110).unwrap(),Effect::ApplyOffer(sdp()));
    assert!(b.remote_applied([2;32],0,111).is_err());b.remote_applied([2;32],1,111).unwrap();
    let answer=b.answer([2;32],sdp(),112).unwrap();a.receive([1;32],&answer,113).unwrap();a.remote_applied([1;32],1,114).unwrap();a.connected([1;32],1,115).unwrap();
    let end=b.end(EndReason::Hangup).unwrap();assert_eq!(a.receive([1;32],&end,116).unwrap(),Effect::Close);assert_eq!(a.phase(),Phase::Ended(EndReason::Hangup));
}
#[test]fn missed_and_replayed_invite(){
    let (_,offer)=Call::outgoing([1;32],Kind::Video,sdp(),0).unwrap();let mut window=InviteWindow::default();let mut b=window.accept([2;32],&offer,0).unwrap();
    assert!(window.accept([2;32],&offer,1).is_err());assert_eq!(b.tick(calls::RING_MS),Some(EndReason::Missed));assert!(b.accept([2;32],calls::RING_MS+1).is_err());
}
#[test]fn candidate_budget_and_wrong_call(){let (_,offer)=Call::outgoing([1;32],Kind::Voice,sdp(),0).unwrap();let mut b=Call::incoming([2;32],&offer,0).unwrap();let mut s=Signal{call_id:"f".repeat(32),generation:0,body:Body::Ice{candidate:"candidate:1 1 udp 1 192.0.2.1 5000 typ host".into(),mid:"0".into(),mline:0}};assert!(b.receive([2;32],&s,1).is_err());s.call_id=offer.call_id;for _ in 0..128 {assert!(b.receive([2;32],&s,1).is_ok())}assert!(b.receive([2;32],&s,1).is_err());}
