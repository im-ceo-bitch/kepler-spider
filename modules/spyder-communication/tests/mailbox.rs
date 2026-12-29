use spyder_communication::{mailbox::{*,Request::*,Response::*},wire::CipherFrame};
fn frame(n:u8)->CipherFrame{CipherFrame{version:1,kind:3,ciphertext:vec![n;32]}}
fn register(s:&mut MailboxStore,c:&Capabilities,now:u64){assert!(matches!(s.handle(Register{read:*c.read,write_commitment:write_hash(&c.write),admission:[9;32]},now).unwrap(),Registered));}
fn put(s:&mut MailboxStore,c:&Capabilities,now:u64,n:u8)->Response{s.handle(Put{mailbox:c.id(),write:*c.write,frame:frame(n)},now).unwrap()}
fn fetch(s:&mut MailboxStore,c:&Capabilities,now:u64)->Vec<Packet>{match s.handle(Fetch{read:*c.read,limit:4},now).unwrap(){Packets{items}=>items,_=>panic!("fetch failed")}}
#[test]fn capabilities_restart_dedup_and_ttl(){
 let dir=std::env::temp_dir().join(format!("spyder-mailbox-test-{}",hex::encode(Capabilities::generate().unwrap().id())));std::fs::create_dir(&dir).unwrap();let db=dir.join("relay.db");let c=Capabilities::generate().unwrap();let other=Capabilities::generate().unwrap();let t=10_000;
 let mut s=MailboxStore::open(&db,&[9;32]).unwrap();register(&mut s,&c,t);register(&mut s,&other,t);
 assert!(matches!(s.handle(Put{mailbox:c.id(),write:*other.write,frame:frame(1)},t).unwrap(),Rejected));
 assert!(matches!(s.handle(Register{read:*c.read,write_commitment:write_hash(&other.write),admission:[9;32]},t).unwrap(),Rejected));
 let Stored{packet}=put(&mut s,&c,t,1)else{panic!()};assert!(matches!(put(&mut s,&c,t+1,1),Stored{packet:p} if p==packet));assert!(fetch(&mut s,&other,t+1).is_empty());drop(s);
 let mut s=MailboxStore::open(&db,&[9;32]).unwrap();assert_eq!(fetch(&mut s,&c,t+2).len(),1);
 assert!(matches!(s.handle(Delete{read:*other.read,packet},t+2).unwrap(),Deleted));assert_eq!(fetch(&mut s,&c,t+2).len(),1);
 assert!(matches!(s.handle(Delete{read:*c.read,packet},t+3).unwrap(),Deleted));put(&mut s,&c,t+4,1);assert!(fetch(&mut s,&c,t+4).is_empty());
 put(&mut s,&c,t+5,2);assert!(fetch(&mut s,&c,t+5+TTL_MS).is_empty());drop(s);std::fs::remove_dir_all(dir).unwrap();
}
#[test]fn independent_relay_survives_other_failure(){let c=Capabilities::generate().unwrap();let b=Capabilities::generate().unwrap();let mut a=MailboxStore::open(std::path::Path::new(":memory:"),&[9;32]).unwrap();let mut second=MailboxStore::open(std::path::Path::new(":memory:"),&[9;32]).unwrap();register(&mut a,&c,1);register(&mut second,&b,1);put(&mut a,&c,1,7);put(&mut second,&b,1,7);drop(a);assert_eq!(fetch(&mut second,&b,2)[0].frame.ciphertext,frame(7).ciphertext);}
#[test]fn rejects_invalid_admission_and_limits(){let c=Capabilities::generate().unwrap();let mut s=MailboxStore::open(std::path::Path::new(":memory:"),&[9;32]).unwrap();assert!(matches!(s.handle(Register{read:*c.read,write_commitment:write_hash(&c.write),admission:[8;32]},1).unwrap(),Rejected));register(&mut s,&c,1);assert!(matches!(s.handle(Fetch{read:*c.read,limit:5},1).unwrap(),Rejected));assert!(matches!(s.handle(Put{mailbox:c.id(),write:*c.write,frame:CipherFrame{version:1,kind:3,ciphertext:vec![]}},1).unwrap(),Rejected));}

#[test]fn network_registration_and_revocation(){
 let c=Capabilities::generate().unwrap();let mut s=MailboxStore::open(std::path::Path::new(":memory:"),&[9;32]).unwrap();
 assert!(matches!(s.handle_network(Register{read:*c.read,write_commitment:write_hash(&c.write),admission:[9;32]},1).unwrap(),Rejected));
 register(&mut s,&c,1);assert!(matches!(put(&mut s,&c,2,1),Stored{..}));assert!(s.revoke_local(&c.read).unwrap());
 assert!(!s.revoke_local(&c.read).unwrap());assert!(matches!(put(&mut s,&c,3,2),Rejected));
 assert!(matches!(s.handle_network(Fetch{read:*c.read,limit:4},3).unwrap(),Rejected));
}
#[test]fn byte_quota_limits_before_packet_count(){
 let c=Capabilities::generate().unwrap();let mut s=MailboxStore::open(std::path::Path::new(":memory:"),&[9;32]).unwrap();register(&mut s,&c,1);
 for n in 0u16..=256 {let mut payload=vec![0;64*1024];payload[..2].copy_from_slice(&n.to_be_bytes());let response=s.handle(Put{mailbox:c.id(),write:*c.write,frame:CipherFrame{version:1,kind:3,ciphertext:payload}},2).unwrap();if n<256{assert!(matches!(response,Stored{..}));}else{assert!(matches!(response,Rejected));}}
}

fn order(packets: Vec<Packet>) -> Vec<u8> {
    packets.into_iter().map(|packet| packet.frame.ciphertext[0]).collect()
}

#[test]
fn lost_page_and_restart_do_not_hide_later_packets_or_extend_ttl() {
    let caps = Capabilities::generate().unwrap();
    let dir = std::env::temp_dir().join(format!("spyder-mailbox-scan-{}", hex::encode(caps.id())));
    std::fs::create_dir(&dir).unwrap();
    let path = dir.join("relay.db");
    let t = 10_000;
    let mut s = MailboxStore::open(&path, &[9;32]).unwrap();
    register(&mut s, &caps, t);
    for n in 1..=9 { assert!(matches!(put(&mut s, &caps, t, n), Stored{..})); }
    // Lose the entire response before any Delete is sent, then restart.
    assert_eq!(order(fetch(&mut s, &caps, t)), [1,2,3,4]);
    drop(s);
    let mut s = MailboxStore::open(&path, &[9;32]).unwrap();
    assert_eq!(order(fetch(&mut s, &caps, t+1)), [5,6,7,8]);
    // New inserts must not push the end of this pass out indefinitely.
    for n in 10..=13 { assert!(matches!(put(&mut s, &caps, t+2, n), Stored{..})); }
    assert_eq!(order(fetch(&mut s, &caps, t+2)), [9]);
    assert_eq!(order(fetch(&mut s, &caps, t+2)), [1,2,3,4]);
    for n in 1..=4 {
        let packet = packet_id(&caps.id(), &frame(n));
        assert!(matches!(s.handle(Delete{read:*caps.read,packet}, t+3).unwrap(), Deleted));
    }
    assert_eq!(order(fetch(&mut s, &caps, t+3)), [5,6,7,8]);
    assert_eq!(order(fetch(&mut s, &caps, t+TTL_MS)), [10,11,12,13]);
    assert!(fetch(&mut s, &caps, t+2+TTL_MS).is_empty());
    drop(s);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn abandoned_scan_wraps_on_deleted_tail_and_isolated_mailboxes() {
    let a = Capabilities::generate().unwrap();
    let b = Capabilities::generate().unwrap();
    let mut s = MailboxStore::open(std::path::Path::new(":memory:"), &[9;32]).unwrap();
    for c in [&a,&b] {
        register(&mut s, c, 1);
        for n in 1..=6 { assert!(matches!(put(&mut s, c, 1, n), Stored{..})); }
    }
    assert_eq!(order(fetch(&mut s, &a, 2)), [1,2,3,4]);
    assert_eq!(order(fetch(&mut s, &b, 2)), [1,2,3,4]);
    for n in [5,6] {
        let packet = packet_id(&a.id(), &frame(n));
        assert!(matches!(s.handle(Delete{read:*a.read,packet}, 3).unwrap(), Deleted));
    }
    assert_eq!(order(fetch(&mut s, &a, 4)), [1,2,3,4]);
    assert_eq!(order(fetch(&mut s, &b, 4)), [5,6]);
    let Packets{items} = s.handle(Fetch{read:*a.read,limit:1}, 5).unwrap() else { panic!() };
    assert_eq!(order(items), [1]);
    assert!(s.revoke_local(&a.read).unwrap());
    register(&mut s, &a, 6);
    assert!(matches!(put(&mut s, &a, 6, 7), Stored{..}));
    assert_eq!(order(fetch(&mut s, &a, 7)), [7]);
}
