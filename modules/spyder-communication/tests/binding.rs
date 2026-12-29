#![cfg(feature = "server-fixtures")]
use ed25519_dalek::{SigningKey,Signer};
use spyder_communication::binding::{self,Binding,SignedBinding,SUITE};
use spider_chain::{
    bft_phase2::{Ballot, Phase2Quorum, Phase2VoteGuard},
    bft_proposal::SignedProposal,
    bft_rounds::proposer,
    consensus::{Validator, ValidatorSet, VoteGuard},
    crypto,
    finality_gate::FinalityEvidence,
    identity::{
        commitment::IDENTITY_CHAIN_ID,
        device::{pairing_payload, public_key, recover_all, PairingRequest},
        registry::IdentityRegistry,
        DeviceRole, Operation, Payload, SignedOperation, VERSION,
    },
    ledger::{Asset, Genesis, Ledger},
    light_node::{FreshnessPolicy, LightNode, TrustAnchor},
    SPD,
};
use std::{
    collections::BTreeMap,
    fs,
    path::PathBuf,
    sync::atomic::{AtomicU64, Ordering},
};
static COUNTER: AtomicU64 = AtomicU64::new(0);
struct Scratch(PathBuf);
impl Scratch {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!(
            "identity-305-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
fn sk(n: u8) -> SigningKey {
    SigningKey::from_bytes(&[n; 32])
}
fn genesis(chain: &str) -> Genesis {
    Genesis {
        chain_id: chain.into(),
        timestamp_ms: 10,
        assets: vec![Asset {
            id: SPD.into(),
            decimals: 9,
            initial_supply: 0,
        }],
        accounts: BTreeMap::new(),
    }
}
fn register(reg: &IdentityRegistry, root: &SigningKey, controller: &SigningKey) -> SignedOperation {
    let height = reg.height() + 1;
    let p = Payload {
        version: VERSION,
        chain_id: reg.chain_id().into(),
        genesis_hash: reg.genesis_hash().into(),
        identity_id: public_key(root),
        sequence: 0,
        valid_from: height,
        valid_until: height + 10,
        author_key: public_key(root),
        operation: Operation::IdentityRegister {
            controller_key: public_key(controller),
        },
    };
    SignedOperation {
        signature: hex::encode(crypto::sign(root, &p.signing_bytes().unwrap())),
        key_proof: Some(hex::encode(crypto::sign(
            controller,
            &p.key_proof_bytes().unwrap(),
        ))),
        payload: p,
    }
}
fn pair(
    reg: &IdentityRegistry,
    root: &SigningKey,
    controller: &SigningKey,
    device: &SigningKey,
) -> SignedOperation {
    let p = pairing_payload(
        reg,
        &public_key(root),
        &public_key(device),
        DeviceRole::Wallet,
        reg.height() + 10,
    )
    .unwrap();
    let request = PairingRequest::create(p, device).unwrap();
    let qr = serde_json::to_vec(&request).unwrap();
    PairingRequest::from_wire(&qr)
        .unwrap()
        .approve(controller, reg)
        .unwrap()
}
fn fixture() -> (Genesis, ValidatorSet, Vec<SigningKey>) {
    let g = genesis(IDENTITY_CHAIN_ID);
    let ledger = Ledger::from_genesis(g.clone()).unwrap();
    let keys: Vec<_> = (71..75).map(sk).collect();
    let set = ValidatorSet::new(
        ledger.chain_id,
        ledger.genesis_hash,
        keys.iter()
            .map(|k| Validator {
                public_key: public_key(k),
                power: 1,
            })
            .collect(),
    )
    .unwrap();
    (g, set, keys)
}
fn evidence(
    scratch: &Scratch,
    ledger: &Ledger,
    set: &ValidatorSet,
    keys: &[SigningKey],
    block: spider_chain::block::Block,
) -> FinalityEvidence {
    let height = block.height;
    let nominated = proposer(set, height, 0).unwrap();
    let key = keys.iter().find(|k| public_key(k) == nominated).unwrap();
    let proposal = SignedProposal::sign(
        set,
        key,
        &VoteGuard::open(scratch.0.join("proposals")).unwrap(),
        ledger,
        0,
        block,
    )
    .unwrap();
    let guard = Phase2VoteGuard::open(scratch.0.join("votes")).unwrap();
    let target = Ballot::Block(proposal.block.hash.clone());
    let prevotes = Phase2Quorum {
        votes: keys
            .iter()
            .take(3)
            .map(|k| guard.prevote(set, k, height, 0, target.clone()).unwrap())
            .collect(),
    };
    let precommits = Phase2Quorum {
        votes: keys
            .iter()
            .take(3)
            .map(|k| {
                guard
                    .precommit(set, k, height, 0, target.clone(), &prevotes)
                    .unwrap()
            })
            .collect(),
    };
    FinalityEvidence {
        proposal,
        prevotes,
        precommits,
        view_changes: vec![],
    }
}
fn anchor(set: &ValidatorSet) -> TrustAnchor {
    TrustAnchor {
        chain_id: set.chain_id.clone(),
        genesis_hash: set.genesis_hash.clone(),
        validator_set_hash: set.hash(),
    }
}
fn wire(proof: &FinalityEvidence) -> Vec<u8> {
    serde_json::to_vec(proof).unwrap()
}
fn freshness(now: u64) -> FreshnessPolicy {
    FreshnessPolicy { now_ms: now, max_age_ms: 5, max_future_ms: 1, min_height: 2 }
}

#[test]
fn certified_device_binding_rejects_substitution_and_stale_proofs() {
    let scratch=Scratch::new(); let (g,set,keys)=fixture();
    let mut ledger=Ledger::from_genesis(g).unwrap();
    let mut node=LightNode::new(anchor(&set),set.clone()).unwrap();
    let (root,controller,device,transport)=(sk(11),sk(12),sk(13),sk(14));
    let first=ledger.make_block_with_identity(vec![],vec![register(ledger.identity_registry().unwrap(),&root,&controller)],11).unwrap();
    let p1=evidence(&scratch,&ledger,&set,&keys,first); node.follow_wire(&wire(&p1)).unwrap();ledger.apply_block(p1.proposal.block).unwrap();
    let second=ledger.make_block_with_identity(vec![],vec![pair(ledger.identity_registry().unwrap(),&root,&controller,&device)],12).unwrap();
    let p2=evidence(&scratch,&ledger,&set,&keys,second);node.follow_wire(&wire(&p2)).unwrap();ledger.apply_block(p2.proposal.block).unwrap();
    let snap=ledger.identity_registry().unwrap().snapshot_bytes().unwrap();let id=public_key(&root);
    let b=Binding{chain_id:set.chain_id.clone(),genesis_hash:set.genesis_hash.clone(),identity_id:id.clone(),device_key:public_key(&device),transport_public_key:public_key(&transport),signal_identity:format!("05{}","12".repeat(32)),issued_ms:11,expires_ms:22,suite:SUITE.into()};
    let signed=SignedBinding{signature:hex::encode(device.sign(&b.signing_bytes().unwrap()).to_bytes()),binding:b};
    let verified=binding::verify(&node,&snap,&signed,&id,DeviceRole::Wallet,freshness(12)).unwrap();
    assert_eq!(verified.height(),2);assert_eq!(verified.usable_until_ms(),17);assert!(!verified.usable_at(17));
    let mut changed=signed.clone();changed.binding.transport_public_key=public_key(&sk(15));
    assert!(binding::verify(&node,&snap,&changed,&id,DeviceRole::Wallet,freshness(12)).is_err());
    assert!(binding::verify(&node,&snap,&signed,&id,DeviceRole::Os,freshness(12)).is_err());
    assert!(binding::verify(&node,&snap,&signed,&public_key(&sk(21)),DeviceRole::Wallet,freshness(12)).is_err());
    assert!(binding::verify(&node,&snap,&signed,&id,DeviceRole::Wallet,freshness(18)).is_err());
    let reset=recover_all(ledger.identity_registry().unwrap(),&root,&sk(22),10).unwrap();
    let third=ledger.make_block_with_identity(vec![],vec![reset],13).unwrap();
    let p3=evidence(&scratch,&ledger,&set,&keys,third);node.follow_wire(&wire(&p3)).unwrap();ledger.apply_block(p3.proposal.block).unwrap();
    let snap=ledger.identity_registry().unwrap().snapshot_bytes().unwrap();
    assert!(binding::verify(&node,&snap,&signed,&id,DeviceRole::Wallet,freshness(13)).is_err());
}
#[test]
fn independent_signature_vector() {
    let f:serde_json::Value=serde_json::from_str(include_str!("../test-vectors/binding-v1.json")).unwrap();
    let b:SignedBinding=serde_json::from_value(f["signed_binding"].clone()).unwrap();
    assert_eq!(hex::encode(b.binding.signing_bytes().unwrap()), f["signing_bytes_hex"].as_str().unwrap());
    let sig=ed25519_dalek::Signature::from_bytes(&hex::decode(&b.signature).unwrap().try_into().unwrap());
    sk(13).verifying_key().verify_strict(&b.binding.signing_bytes().unwrap(),&sig).unwrap();
}

#[cfg(all(feature="signal-lab",feature="transport"))]
#[tokio::test]
async fn pqxdh_ratchet_roundtrip_and_replay() {
    use spyder_communication::signal_lab::LabSession;
    use std::time::{SystemTime,UNIX_EPOCH};
    let now=SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis() as u64;
    let scratch=Scratch::new();let (g,set,keys)=fixture();let mut ledger=Ledger::from_genesis(g).unwrap();let mut node=LightNode::new(anchor(&set),set.clone()).unwrap();
    let (ar,ac,ad,at)=(sk(31),sk(32),sk(33),sk(34));let (br,bc,bd,bt)=(sk(41),sk(42),sk(43),sk(44));
    for (i,(r,c,d)) in [(&ar,&ac,&ad),(&br,&bc,&bd)].into_iter().enumerate(){
        let first=ledger.make_block_with_identity(vec![],vec![register(ledger.identity_registry().unwrap(),r,c)],now+i as u64*2).unwrap();
        let p=evidence(&scratch,&ledger,&set,&keys,first);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();
        let second=ledger.make_block_with_identity(vec![],vec![pair(ledger.identity_registry().unwrap(),r,c,d)],now+i as u64*2+1).unwrap();
        let p=evidence(&scratch,&ledger,&set,&keys,second);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();
    }
    let (mut alice,_,a_public)=LabSession::generate().await.unwrap();let (mut bob,bundle,b_public)=LabSession::generate().await.unwrap();
    let snap=ledger.identity_registry().unwrap().snapshot_bytes().unwrap();
    let make=|r:&SigningKey,d:&SigningKey,t:&SigningKey,s:String|{
        let id=public_key(r);let b=Binding{chain_id:set.chain_id.clone(),genesis_hash:set.genesis_hash.clone(),identity_id:id.clone(),device_key:public_key(d),transport_public_key:public_key(t),signal_identity:s,issued_ms:now,expires_ms:now+60000,suite:SUITE.into()};
        let signed=SignedBinding{signature:hex::encode(d.sign(&b.signing_bytes().unwrap()).to_bytes()),binding:b};
        binding::verify(&node,&snap,&signed,&id,DeviceRole::Wallet,FreshnessPolicy{now_ms:now+3,max_age_ms:60000,max_future_ms:1000,min_height:4}).unwrap()
    };
    let a=make(&ar,&ad,&at,a_public);let b=make(&br,&bd,&bt,b_public);
    assert!(alice.establish(&a,&bundle).await.is_err());alice.establish(&b,&bundle).await.unwrap();
    let f=alice.seal(&b,b"hello").await.unwrap();assert_eq!(f.kind,3);
    let mut bad=f.clone();let last=bad.ciphertext.len()-1;bad.ciphertext[last]^=1;assert!(bob.open(&a,&bad).await.is_err());
    assert_eq!(bob.open(&a,&f).await.unwrap(),b"hello");assert!(bob.open(&a,&f).await.is_err());
    let f=bob.seal(&a,b"reply").await.unwrap();assert_eq!(alice.open(&b,&f).await.unwrap(),b"reply");
    let f1=alice.seal(&b,b"one").await.unwrap();let f2=alice.seal(&b,b"two").await.unwrap();
    assert_eq!(bob.open(&a,&f2).await.unwrap(),b"two");assert_eq!(bob.open(&a,&f1).await.unwrap(),b"one");
}

// Block 05: deterministic journal/dispatch tests. The deliberately fake session
// is compiled ONLY into this integration test, never into a product binary.
// Tests validate state transitions and crash/commit behavior, not Signal security.
#[cfg(feature="transport")]
mod instant_messaging {
    use super::*;
    use spyder_communication::{binding::VerifiedBinding,messaging::{Action,Incoming,Messenger,Preferences,RatchetTxn,ReceiptLevel,Status,TransactionalSession},storage::Store,wire::CipherFrame};
    use zeroize::Zeroizing;
    use std::path::Path;
    struct TestOnlySession;
    impl TestOnlySession {
        fn advance(tx:&mut RatchetTxn<'_>,key:&str)->Result<(),String>{let n=match tx.get(key)?{None=>0,Some(v)=>u64::from_be_bytes(v.as_slice().try_into().map_err(|_|"invalid counter")?)};tx.put(key,Zeroizing::new((n+1).to_be_bytes().to_vec()))}
    }
    impl TransactionalSession for TestOnlySession {
        async fn seal(&self,tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,plain:&[u8])->Result<CipherFrame,String>{
            Self::advance(tx,"send")?;let mut v=local.binding().identity_id.as_bytes().to_vec();v.extend_from_slice(peer.binding().identity_id.as_bytes());v.extend_from_slice(plain);Ok(CipherFrame{version:1,kind:2,ciphertext:v})
        }
        async fn open(&self,tx:&mut RatchetTxn<'_>,local:&VerifiedBinding,peer:&VerifiedBinding,frame:&CipherFrame)->Result<Zeroizing<Vec<u8>>,String>{
            if frame.ciphertext.len()<128||&frame.ciphertext[..64]!=peer.binding().identity_id.as_bytes()||&frame.ciphertext[64..128]!=local.binding().identity_id.as_bytes(){return Err("fixture endpoint mismatch".into())}Self::advance(tx,"receive")?;Ok(Zeroizing::new(frame.ciphertext[128..].to_vec()))
        }
    }
    fn bindings(scratch:&Scratch)->(VerifiedBinding,VerifiedBinding){
        let(g,set,keys)=fixture();let mut ledger=Ledger::from_genesis(g).unwrap();let mut node=LightNode::new(anchor(&set),set.clone()).unwrap();let (ar,ac,ad,at)=(sk(31),sk(32),sk(33),sk(34));let(br,bc,bd,bt)=(sk(41),sk(42),sk(43),sk(44));
        for(i,(r,c,d))in[(&ar,&ac,&ad),(&br,&bc,&bd)].into_iter().enumerate(){let first=ledger.make_block_with_identity(vec![],vec![register(ledger.identity_registry().unwrap(),r,c)],11+i as u64*2).unwrap();let p=evidence(scratch,&ledger,&set,&keys,first);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();let second=ledger.make_block_with_identity(vec![],vec![pair(ledger.identity_registry().unwrap(),r,c,d)],12+i as u64*2).unwrap();let p=evidence(scratch,&ledger,&set,&keys,second);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();}
        let snap=ledger.identity_registry().unwrap().snapshot_bytes().unwrap();
        let make=|r:&SigningKey,d:&SigningKey,t:&SigningKey|{let id=public_key(r);let b=Binding{chain_id:set.chain_id.clone(),genesis_hash:set.genesis_hash.clone(),identity_id:id.clone(),device_key:public_key(d),transport_public_key:public_key(t),signal_identity:format!("05{}","12".repeat(32)),issued_ms:11,expires_ms:60000,suite:SUITE.into()};let signed=SignedBinding{signature:hex::encode(d.sign(&b.signing_bytes().unwrap()).to_bytes()),binding:b};binding::verify(&node,&snap,&signed,&id,DeviceRole::Wallet,FreshnessPolicy{now_ms:14,max_age_ms:60000,max_future_ms:1,min_height:4}).unwrap()};(make(&ar,&ad,&at),make(&br,&bd,&bt))
    }
    fn open(path:&Path,key:u8)->Messenger{Messenger::new(Store::open(path,Zeroizing::new([key;32])).unwrap())}
    fn text(t:&str)->Action{Action::Text{text:t.into(),reply_to:None}}
    #[tokio::test]
    async fn ui_revision_conflict_is_not_a_commit_and_retry_returns_original_event() {
        let scratch = Scratch::new();
        let (a, b) = bindings(&scratch);
        let db = scratch.0.join("revision.db");
        let mut app = open(&db, 7);
        let s = TestOnlySession;
        let target = app.send(&s, &a, &b, 15, text("one")).await.unwrap().id;
        let edit = Action::Edit { target: target.clone(), text: "two".into(), revision: 2 };
        let reaction = Action::Reaction { target: target.clone(), emoji: Some("👍".into()), revision: 3 };
        let edit_id = "a".repeat(32);
        let reaction_id = "b".repeat(32);
        let first = app.send_with_client_id(&s, &a, &b, 16, edit.clone(), &edit_id).await.unwrap();
        let second = app.send_with_client_id(&s, &a, &b, 17, reaction.clone(), &reaction_id).await.unwrap();
        drop(app);
        let mut app = open(&db, 7);
        let conflict = Action::Edit { target: target.clone(), text: "stale".into(), revision: 1 };
        let equal = Action::Reaction { target, emoji: None, revision: 3 };
        assert!(app.send_with_client_id(&s, &a, &b, 18, conflict, &"c".repeat(32)).await.is_err());
        assert!(app.send_with_client_id(&s, &a, &b, 19, equal, &"d".repeat(32)).await.is_err());
        assert_eq!(app.send_with_client_id(&s, &a, &b, 20, edit, &edit_id).await.unwrap(), first);
        assert_eq!(app.send_with_client_id(&s, &a, &b, 21, reaction, &reaction_id).await.unwrap(), second);
        assert_eq!(app.due(&a, &b, 22, 10).unwrap().len(), 3);
        let history = app.history(&a, &b, 23, None, 1).unwrap().0;
        assert_eq!(history[0].text, "two");
        assert_eq!(history[0].local_reaction.as_deref(), Some("👍"));
    }
    #[tokio::test]
    async fn durable_retry_receipt_order_and_reopen(){
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let ap=scratch.0.join("a.db");let bp=scratch.0.join("b.db");let mut alice=open(&ap,7);let mut bob=open(&bp,8);let s=TestOnlySession;let ah=Messenger::conversation_handle(&a,&b,14).unwrap();let bh=Messenger::conversation_handle(&b,&a,14).unwrap();
        let e=alice.send(&s,&a,&b,15,text("message survives restart")).await.unwrap();assert_eq!(alice.history_local(&ah,None,10).unwrap().0[0].status,Status::Queued);
        assert!(alice.direct_ack(&a,&b,15,&e.id).is_err());let first=alice.due(&a,&b,15,1).unwrap().remove(0);assert_eq!(first.attempt,1);assert!(!first.direct_accepted);drop(alice);let mut alice=open(&ap,7);
        assert!(alice.due(&a,&b,500,1).unwrap().is_empty());let retry=alice.due(&a,&b,1015,1).unwrap().remove(0);assert_eq!(retry.frame.ciphertext,first.frame.ciphertext);assert_eq!(retry.attempt,2);assert!(!retry.direct_accepted);
        assert!(matches!(bob.receive(&s,&b,&a,1015,&retry.frame).await.unwrap(),Incoming::Content{..}));drop(bob);let mut bob=open(&bp,8);assert!(matches!(bob.receive(&s,&b,&a,1016,&retry.frame).await.unwrap(),Incoming::Duplicate));assert_eq!(bob.history_local(&bh,None,10).unwrap().0.len(),1);
        alice.direct_ack(&a,&b,1016,&e.id).unwrap();assert_eq!(alice.history_local(&ah,None,10).unwrap().0[0].status,Status::Sent);
        drop(alice);let mut alice=open(&ap,7);
        // Direct acknowledgement survives restart; retries need not replicate to mailbox.
        let again=alice.due(&a,&b,3015,1).unwrap().remove(0);assert!(again.direct_accepted);assert_eq!(again.frame.ciphertext,first.frame.ciphertext);
        bob.mark_read_local(&bh,&e.id).unwrap();bob.mark_read(&s,&b,&a,3017,&e.id).await.unwrap();let receipts=bob.due(&b,&a,3017,10).unwrap();assert_eq!(receipts.len(),2);
        // Read arrives before Delivered; subsequent old receipt cannot regress.
        assert!(matches!(alice.receive(&s,&a,&b,3018,&receipts[1].frame).await.unwrap(),Incoming::Receipt{level:ReceiptLevel::Read,..}));
        assert!(matches!(alice.receive(&s,&a,&b,3019,&receipts[0].frame).await.unwrap(),Incoming::Receipt{level:ReceiptLevel::Delivered,..}));
        assert_eq!(alice.history_local(&ah,None,10).unwrap().0[0].status,Status::Read);assert!(alice.due(&a,&b,5000,10).unwrap().is_empty());
        // Recipient only drops receipt queue after authenticated direct ACK.
        for r in receipts{bob.direct_ack(&b,&a,3020,&r.event_id).unwrap();}assert!(bob.due(&b,&a,5000,10).unwrap().is_empty());
        // Local history remains available without a current chain proof.
        assert!(alice.history(&a,&b,60001,None,10).is_err());assert_eq!(alice.history_local(&ah,None,10).unwrap().0.len(),1);
    }
    #[tokio::test]
    async fn outstanding_frame_does_not_consume_retry_or_starve_later_message(){
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let mut alice=open(&scratch.0.join("a.db"),7);let session=TestOnlySession;
        let first=alice.send(&session,&a,&b,15,text("first")).await.unwrap();
        let initial=alice.due(&a,&b,15,1).unwrap().remove(0);
        let second=alice.send(&session,&a,&b,16,text("second")).await.unwrap();
        let excluded=std::collections::HashSet::from([first.id.clone()]);
        let next=alice.due_excluding(&a,&b,1015,1,&excluded).unwrap().remove(0);
        assert_eq!(next.event_id,second.id);assert_eq!(next.attempt,1);
        let both=std::collections::HashSet::from([first.id.clone(),second.id]);
        for now in [1016,2015,4015]{assert!(alice.due_excluding(&a,&b,now,4,&both).unwrap().is_empty());}
        let retry=alice.due_excluding(&a,&b,4016,1,&std::collections::HashSet::new()).unwrap().remove(0);
        assert_eq!(retry.event_id,first.id);assert_eq!(retry.attempt,2);assert_eq!(retry.frame.ciphertext,initial.frame.ciphertext);
    }
    #[tokio::test]
    async fn edits_reactions_activity_privacy_and_paging(){
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let mut alice=open(&scratch.0.join("a.db"),7);let mut bob=open(&scratch.0.join("b.db"),8);let s=TestOnlySession;let ah=Messenger::conversation_handle(&a,&b,14).unwrap();let bh=Messenger::conversation_handle(&b,&a,14).unwrap();
        let e=alice.send(&s,&a,&b,15,text("one")).await.unwrap();let r=alice.send(&s,&a,&b,16,Action::Text{text:"two".into(),reply_to:Some(e.id.clone())}).await.unwrap();
        alice.send(&s,&a,&b,17,Action::Edit{target:e.id.clone(),text:"new".into(),revision:2}).await.unwrap();alice.send(&s,&a,&b,18,Action::Edit{target:e.id.clone(),text:"stale".into(),revision:1}).await.unwrap();let packets=alice.due(&a,&b,18,10).unwrap();
        // Unknown mutation target is retriable; no ratchet/receipt committed.
        assert!(bob.receive(&s,&b,&a,19,&packets[2].frame).await.is_err());for p in &packets{bob.receive(&s,&b,&a,20,&p.frame).await.unwrap();}
        let page=bob.history_local(&bh,None,1).unwrap();assert_eq!(page.0[0].id,r.id);let page2=bob.history_local(&bh,page.1,1).unwrap();assert_eq!(page2.0[0].text,"new");assert!(page2.1.is_none());
        assert!(bob.send(&s,&b,&a,21,Action::Edit{target:e.id.clone(),text:"forged".into(),revision:10}).await.is_err());
        let reaction=bob.send(&s,&b,&a,22,Action::Reaction{target:e.id.clone(),emoji:Some("👍".into()),revision:1}).await.unwrap();for p in bob.due(&b,&a,22,16).unwrap(){if p.event_id==reaction.id{alice.receive(&s,&a,&b,23,&p.frame).await.unwrap();}}
        assert_eq!(alice.history_local(&ah,None,10).unwrap().0[1].remote_reaction.as_deref(),Some("👍"));
        let f=alice.activity(&s,&a,&b,24,Action::Typing{active:true}).await.unwrap();assert!(matches!(bob.receive(&s,&b,&a,25,&f).await.unwrap(),Incoming::Activity{..}));let f=alice.activity(&s,&a,&b,26,Action::Typing{active:true}).await.unwrap();assert!(matches!(bob.receive(&s,&b,&a,6000,&f).await.unwrap(),Incoming::Ignored));
        let mut p=Preferences::normal();p.share_read=false;p.muted=true;bob.set_preferences_local(&bh,p.clone()).unwrap();bob.mark_read(&s,&b,&a,6001,&e.id).await.unwrap();let m=&bob.history_local(&bh,None,10).unwrap().0[1];assert!(m.local_read&&!m.read_receipt_due);
        bob.hide(&b,&a,6002,&e.id).unwrap();assert_eq!(bob.history_local(&bh,None,10).unwrap().0.len(),1);
        p.blocked=true;bob.set_preferences_local(&bh,p).unwrap();assert!(bob.due(&b,&a,6003,16).unwrap().is_empty());assert!(bob.send(&s,&b,&a,6003,text("blocked")).await.is_err());assert!(bob.receive(&s,&b,&a,6003,&packets[0].frame).await.is_err());
    }
    #[tokio::test]
    async fn native_privacy_persists_and_cancels_pending_read_receipts(){
        use spyder_communication::messaging::LocalChatChange;
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let ap=scratch.0.join("a.db");let bp=scratch.0.join("b.db");
        let mut alice=open(&ap,7);let mut bob=open(&bp,8);let session=TestOnlySession;
        let bh=Messenger::conversation_handle(&b,&a,14).unwrap();
        let event=alice.send(&session,&a,&b,15,text("privacy")).await.unwrap();
        let frame=alice.due(&a,&b,15,1).unwrap().remove(0).frame;
        bob.receive(&session,&b,&a,16,&frame).await.unwrap();bob.mark_read(&session,&b,&a,17,&event.id).await.unwrap();
        bob.change_local_chat(&bh,LocalChatChange::ShareRead{value:false}).unwrap();
        bob.change_local_chat(&bh,LocalChatChange::ShareRead{value:true}).unwrap();
        bob.change_local_chat(&bh,LocalChatChange::ShareActivity{value:false}).unwrap();
        bob.change_local_chat(&bh,LocalChatChange::BlockContact{value:true}).unwrap();
        drop(bob);let mut bob=open(&bp,8);let p=bob.local_preferences(&bh).unwrap();assert!(p.blocked&&p.share_read&&!p.share_activity);
        assert!(bob.send(&session,&b,&a,18,text("blocked")).await.is_err());assert!(bob.due(&b,&a,18,16).unwrap().is_empty());
        assert!(bob.receive(&session,&b,&a,18,&frame).await.is_err());
        bob.change_local_chat(&bh,LocalChatChange::BlockContact{value:false}).unwrap();
        assert!(bob.activity(&session,&b,&a,19,Action::Typing{active:true}).await.is_err());
        let outgoing=bob.due(&b,&a,19,16).unwrap();assert_eq!(outgoing.len(),1); // delivery receipt only
        assert!(!alice.local_preferences(&Messenger::conversation_handle(&a,&b,14).unwrap()).unwrap().blocked);
    }
    #[tokio::test]
    async fn native_chat_state_survives_restart_and_scopes_message_actions(){
        use spyder_communication::messaging::LocalChatChange;
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let ap=scratch.0.join("a.db");let bp=scratch.0.join("b.db");
        let mut alice=open(&ap,7);let mut bob=open(&bp,8);let s=TestOnlySession;
        let ah=Messenger::conversation_handle(&a,&b,14).unwrap();let bh=Messenger::conversation_handle(&b,&a,14).unwrap();
        let e=alice.send(&s,&a,&b,15,text("original")).await.unwrap();
        assert!(!alice.local_chat_state(&ah).unwrap().pinned);
        alice.change_local_chat(&ah,LocalChatChange::FavoriteContact{value:true}).unwrap();
        assert!(!alice.local_chat_state(&ah).unwrap().pinned);
        alice.change_local_chat(&ah,LocalChatChange::HideContact{value:true}).unwrap();
        assert!(!alice.local_chat_state(&ah).unwrap().archived);
        alice.change_local_chat(&ah,LocalChatChange::Pin{value:true}).unwrap();
        alice.change_local_chat(&ah,LocalChatChange::Archive{value:true}).unwrap();
        alice.change_local_chat(&ah,LocalChatChange::PinMessage{id:Some(e.id.clone())}).unwrap();
        assert!(alice.change_local_chat(&ah,LocalChatChange::PinMessage{id:Some("a".repeat(32))}).is_err());
        alice.change_local_chat(&ah,LocalChatChange::Draft{text:" draft ".into(),reply:Some(e.id.clone())}).unwrap();
        assert!(alice.change_local_chat(&ah,LocalChatChange::Draft{text:"a".repeat(20_000),reply:None}).is_err());
        drop(alice);let mut alice=open(&ap,7);let local=alice.local_chat_state(&ah).unwrap();
        assert!(local.favorite_contact); assert!(!bob.local_chat_state(&bh).unwrap().favorite_contact);
        assert!(local.hidden_contact); assert!(!bob.local_chat_state(&bh).unwrap().hidden_contact);
        assert!(!alice.change_local_chat(&ah,LocalChatChange::HideContact{value:false}).unwrap().hidden_contact);
        assert!(local.pinned&&local.archived);assert_eq!(local.pinned_message.as_deref(),Some(e.id.as_str()));assert_eq!(local.draft," draft ");
        assert!(!bob.local_chat_state(&bh).unwrap().pinned);
        let reply=Action::Text{text:"draft".into(),reply_to:Some(e.id.clone())};
        let cid="1".repeat(32);let response=alice.send_with_client_id(&s,&a,&b,16,reply.clone(),&cid).await.unwrap();
        assert!(alice.local_chat_state(&ah).unwrap().draft.is_empty());assert!(alice.local_chat_state(&ah).unwrap().draft_reply.is_none());
        let retry=alice.send_with_client_id(&s,&a,&b,17,reply,&cid).await.unwrap();assert_eq!(retry.id,response.id);
        assert_eq!(alice.history_local(&ah,None,10).unwrap().0.len(),2);
        for p in alice.due(&a,&b,18,10).unwrap(){bob.receive(&s,&b,&a,19,&p.frame).await.unwrap();}
        assert_eq!(bob.history_local(&bh,None,10).unwrap().0[0].reply_to.as_deref(),Some(e.id.as_str()));
        alice.hide_local(&ah,&e.id).unwrap();assert!(alice.local_chat_state(&ah).unwrap().pinned_message.is_none());
        assert_eq!(alice.history_local(&ah,None,10).unwrap().0.len(),1);assert_eq!(bob.history_local(&bh,None,10).unwrap().0.len(),2);
        assert!(alice.send(&s,&a,&b,20,Action::Text{text:"bad".into(),reply_to:Some(e.id.clone())}).await.is_err());
        assert!(alice.change_local_chat(&ah,LocalChatChange::PinMessage{id:Some(e.id)}).is_err());
    }
    #[tokio::test]
    async fn call_signals_are_live_only_and_not_activity_or_history(){
        use spyder_communication::calls::{Signal,Body,EndReason,SIGNAL_TTL_MS};
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let mut alice=open(&scratch.0.join("a.db"),7);let mut bob=open(&scratch.0.join("b.db"),8);let engine=TestOnlySession;
        let ah=Messenger::conversation_handle(&a,&b,14).unwrap();let bh=Messenger::conversation_handle(&b,&a,14).unwrap();
        let mut prefs=Preferences::normal();prefs.share_activity=false;alice.set_preferences_local(&ah,prefs.clone()).unwrap();bob.set_preferences_local(&bh,prefs.clone()).unwrap();
        let signal=Signal{call_id:"a".repeat(32),generation:0,body:Body::End{reason:EndReason::Hangup}};
        assert!(alice.activity(&engine,&a,&b,15,Action::CallSignal{signal:signal.clone()}).await.is_err());
        let frame=alice.call_signal(&engine,&a,&b,15,signal.clone()).await.unwrap();
        assert!(matches!(bob.receive(&engine,&b,&a,16,&frame).await.unwrap(),Incoming::CallSignal{signal:s,..} if s==signal));
        assert!(matches!(bob.receive(&engine,&b,&a,15+SIGNAL_TTL_MS,&frame).await.unwrap(),Incoming::Ignored));
        assert!(alice.due(&a,&b,16,10).unwrap().is_empty());assert!(bob.due(&b,&a,16,10).unwrap().is_empty());
        assert!(alice.history_local(&ah,None,10).unwrap().0.is_empty());assert!(bob.history_local(&bh,None,10).unwrap().0.is_empty());
        prefs.blocked=true;bob.set_preferences_local(&bh,prefs).unwrap();assert!(bob.receive(&engine,&b,&a,17,&frame).await.is_err());
    }
    #[tokio::test]
    async fn read_commit_survives_failed_seal_restart_and_lost_ack() {
        let scratch = Scratch::new();
        let (a,b) = bindings(&scratch);
        let db = scratch.0.join("reads.db");
        let mut alice = open(&scratch.0.join("sender.db"), 7);
        let mut bob = open(&db, 8);
        let session = TestOnlySession;
        let message = alice.send(&session,&a,&b,15,text("once")).await.unwrap();
        let frame = alice.due(&a,&b,15,1).unwrap().remove(0).frame;
        bob.receive(&session,&b,&a,16,&frame).await.unwrap();
        let delivered = bob.due(&b,&a,16,1).unwrap().remove(0);
        bob.direct_ack(&b,&a,17,&delivered.event_id).unwrap();

        assert!(bob.mark_read(&FailSeal,&b,&a,18,&message.id).await.is_err());
        drop(bob);
        let mut bob = open(&db,8);
        let row = &bob.history(&b,&a,19,None,1).unwrap().0[0];
        assert!(!row.local_read && !row.read_receipt_due);
        assert!(bob.due(&b,&a,19,4).unwrap().is_empty());
        bob.mark_read(&session,&b,&a,20,&message.id).await.unwrap();
        let read = bob.due(&b,&a,20,4).unwrap().remove(0);
        assert!(matches!(alice.receive(&session,&a,&b,21,&read.frame).await.unwrap(),
                         Incoming::Receipt { level: ReceiptLevel::Read, .. }));
        // Simulate losing the direct ACK and restarting before any response.
        drop(bob);
        let mut bob = open(&db,8);
        bob.mark_read(&FailSeal,&b,&a,22,&message.id).await.unwrap();
        bob.network_reconnected(&b,&a,23).unwrap();
        let retries = bob.due(&b,&a,23,4).unwrap();
        assert_eq!(retries.len(),1);
        assert_eq!(retries[0].event_id,read.event_id);
        assert_eq!(retries[0].frame.ciphertext,read.frame.ciphertext);
        assert!(matches!(alice.receive(&session,&a,&b,24,&retries[0].frame).await.unwrap(),
                         Incoming::Duplicate));
        bob.direct_ack(&b,&a,25,&read.event_id).unwrap();
        assert!(bob.due(&b,&a,5025,4).unwrap().is_empty());
        assert_eq!(alice.history(&a,&b,26,None,10).unwrap().0[0].status,Status::Read);
    }

    #[tokio::test]
    async fn repeated_network_wakes_share_capacity_with_new_content() {
        let scratch = Scratch::new();
        let (a,b) = bindings(&scratch);
        let mut alice = open(&scratch.0.join("a.db"),7);
        let mut bob = open(&scratch.0.join("b.db"),8);
        let session = TestOnlySession;
        for i in 0..9 {
            alice.send(&session,&a,&b,15,text(&format!("offline-{i}"))).await.unwrap();
        }
        for packet in alice.due(&a,&b,16,12).unwrap() {
            bob.receive(&session,&b,&a,17,&packet.frame).await.unwrap();
        }
        let response = bob.send(&session,&b,&a,18,text("reply")).await.unwrap();
        let first = bob.due(&b,&a,18,4).unwrap();
        assert_eq!(first.len(),4);
        assert!(first.iter().any(|item| item.event_id == response.id));
        let mut seen = std::collections::HashSet::new();
        for packet in first { assert!(seen.insert(packet.event_id)); }
        // No ACKs, only reconnects and one available slot. Every unsent
        // receipt must be tried before an earlier packet gets a second turn.
        for t in 19..25 {
            bob.network_reconnected(&b,&a,t).unwrap();
            let packet = bob.due(&b,&a,t,1).unwrap().remove(0);
            assert_eq!(packet.attempt,1);
            assert!(seen.insert(packet.event_id));
        }
        assert_eq!(seen.len(),10);
        let mut retried = std::collections::HashSet::new();
        for t in 25..35 {
            bob.network_reconnected(&b,&a,t).unwrap();
            let packet = bob.due(&b,&a,t,1).unwrap().remove(0);
            assert_eq!(packet.attempt,2);
            assert!(retried.insert(packet.event_id));
        }
        assert_eq!(seen,retried);
    }

    #[tokio::test]
    async fn clock_rollback_resumes_backoff_without_bypassing_proof_checks() {
        let scratch = Scratch::new();
        let (a,b) = bindings(&scratch);
        let db = scratch.0.join("clock.db");
        let mut app = open(&db,7);
        let s = TestOnlySession;
        app.send(&s,&a,&b,50_000,text("retry")).await.unwrap();
        let original = app.due(&a,&b,50_000,1).unwrap().remove(0);
        app.network_reconnected(&a,&b,50_001).unwrap();
        let fresh = app.send(&s,&a,&b,50_002,text("fresh")).await.unwrap();
        drop(app);
        let mut app = open(&db,7);
        assert!(app.due(&a,&b,60_001,2).is_err());
        let packets = app.due(&a,&b,100,2).unwrap();
        assert_eq!(packets.len(),2);
        assert_eq!(packets[0].event_id,fresh.id);
        assert_eq!(packets[1].frame.ciphertext,original.frame.ciphertext);
        assert!(app.due(&a,&b,101,2).unwrap().is_empty());
        app.network_reconnected(&a,&b,102).unwrap();
        assert_eq!(app.due(&a,&b,102,2).unwrap().len(),2);
        assert!(app.due(&a,&b,103,2).unwrap().is_empty());
    }
    #[tokio::test]
    async fn interrupted_sqlite_commit_never_acknowledges_or_duplicates_the_packet() {
        let scratch = Scratch::new();
        let (a,b) = bindings(&scratch);
        let db = scratch.0.join("storage-fault.db");
        let mut alice = open(&scratch.0.join("a.db"),7);
        let mut bob = open(&db,8);
        let session = TestOnlySession;
        let event = alice.send(&session,&a,&b,15,text("storage fault")).await.unwrap();
        let wire = alice.due(&a,&b,15,1).unwrap().remove(0).frame;
        let handle = Messenger::conversation_handle(&b,&a,15).unwrap();
        // Abort after the journal and packet writes were staged in SQLite.
        // No outbox, dedup marker or received history may survive rollback.
        let fault = rusqlite::Connection::open(&db).unwrap();
        let interrupt = "CREATE TRIGGER fail_session_save BEFORE INSERT ON sealed_records
            WHEN NEW.namespace='im-ratchet-v1' BEGIN SELECT RAISE(ABORT,'injected'); END;";
        fault.execute_batch(interrupt).unwrap();
        assert!(bob.receive(&session,&b,&a,16,&wire).await.is_err());
        drop(bob);
        let mut bob = open(&db,8);
        assert!(bob.history_local(&handle,None,10).unwrap().0.is_empty());
        assert!(bob.due(&b,&a,17,10).unwrap().is_empty());
        fault.execute_batch("DROP TRIGGER fail_session_save").unwrap();
        assert!(matches!(bob.receive(&session,&b,&a,18,&wire).await.unwrap(),Incoming::Content{..}));

        fault.execute_batch(interrupt).unwrap();
        assert!(bob.mark_read(&session,&b,&a,19,&event.id).await.is_err());
        drop(bob);
        let mut bob = open(&db,8);
        let received = bob.history_local(&handle,None,10).unwrap().0;
        assert_eq!(received.len(),1);
        assert!(!received[0].local_read);
        fault.execute_batch("DROP TRIGGER fail_session_save").unwrap();
        assert!(matches!(bob.receive(&session,&b,&a,20,&wire).await.unwrap(),Incoming::Duplicate));
        bob.mark_read(&session,&b,&a,21,&event.id).await.unwrap();
        let replies = bob.due(&b,&a,22,10).unwrap();
        assert_eq!(replies.len(),2);
        for reply in replies {
            alice.receive(&session,&a,&b,23,&reply.frame).await.unwrap();
        }
        assert_eq!(alice.history(&a,&b,24,None,1).unwrap().0[0].status,Status::Read);
        assert_eq!(bob.history_local(&handle,None,10).unwrap().0.len(),1);
    }

    struct FailSeal;
    impl TransactionalSession for FailSeal {
        async fn seal(&self,tx:&mut RatchetTxn<'_>,_:&VerifiedBinding,_:&VerifiedBinding,_:&[u8])->Result<CipherFrame,String>{tx.put("failed-stage",Zeroizing::new(vec![42]))?;Err("fixture failure".into())}
        async fn open(&self,_:&mut RatchetTxn<'_>,_:&VerifiedBinding,_:&VerifiedBinding,_:&CipherFrame)->Result<Zeroizing<Vec<u8>>,String>{Err("fixture failure".into())}
    }
    #[tokio::test]
    async fn client_retry_is_atomic_across_restart(){
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let path=scratch.0.join("a.db");let mut alice=open(&path,7);
        let id="12345678-1234-1234-1234-123456789abc";
        assert!(alice.send_with_client_id(&FailSeal,&a,&b,15,text("one"),id).await.is_err());
        let e=alice.send_with_client_id(&TestOnlySession,&a,&b,16,text("one"),id).await.unwrap();
        drop(alice);let mut alice=open(&path,7);
        let retry=alice.send_with_client_id(&FailSeal,&a,&b,17,text("one"),id).await.unwrap();assert_eq!(e,retry);
        assert!(alice.send_with_client_id(&TestOnlySession,&a,&b,18,text("different"),id).await.is_err());
        assert!(alice.send_with_client_id(&TestOnlySession,&a,&b,19,text("one"),"invalid").await.is_err());
        assert_eq!(alice.history(&a,&b,20,None,10).unwrap().0.len(),1);
        assert_eq!(alice.due(&a,&b,20,10).unwrap().len(),1);
    }
    #[tokio::test]
    async fn composer_retry_survives_restart_and_distinguishes_a_new_identical_message() {
        use spyder_communication::messaging::{LocalChatChange, LocalChatState};
        let old: LocalChatState = serde_json::from_str(
            r#"{"pinned":false,"archived":false,"draft":"old","draft_reply":null}"#
        ).unwrap();
        assert_eq!(old.draft, "old");
        assert!(old.draft_client_id.is_none());

        let scratch = Scratch::new();
        let (a, b) = bindings(&scratch);
        let path = scratch.0.join("draft.db");
        let mut app = open(&path, 7);
        let handle = Messenger::conversation_handle(&a, &b, 14).unwrap();
        let first = "12345678-1234-1234-1234-123456789abc";
        let next = "ab".repeat(16);
        let content = "send exactly once 🧭";
        assert!(app.composer_draft(&b, &a, 15, &handle, text(content), first, false).is_err());
        assert!(app.composer_draft(&a, &b, 15, &handle, text(content), "short", false).is_err());
        let (empty, missing) = app.composer_draft(&a, &b, 15, &handle, text(content), first, true).unwrap();
        assert!(missing.is_none() && empty.draft.is_empty());
        let (draft, prior) = app.composer_draft(&a, &b, 15, &handle, text(content), first, false).unwrap();
        assert!(prior.is_none());
        assert_eq!(draft.draft_client_id.as_deref(), Some(first));
        assert!(app.send_with_client_id(&FailSeal, &a, &b, 16, text(content), first).await.is_err());
        drop(app);
        let bytes = std::fs::read(&path).unwrap();
        for needle in [content, first] {
            assert!(!bytes.windows(needle.len()).any(|w| w == needle.as_bytes()));
        }
        let mut app = open(&path, 7);
        let (draft, prior) = app.composer_draft(&a, &b, 17, &handle, text(content), &next, false).unwrap();
        assert!(prior.is_none());
        assert_eq!(draft.draft_client_id.as_deref(), Some(first));
        assert!(app.due(&a, &b, 17, 10).unwrap().is_empty()); // recovery alone never submits
        let event = app.send_with_client_id(&TestOnlySession, &a, &b, 18, text(content), first).await.unwrap();
        drop(app); // caller never observes the durable commit
        let mut app = open(&path, 7);
        for check in [true, false] {
            let (draft, prior) = app.composer_draft(&a, &b, 19, &handle, text(content), first, check).unwrap();
            assert_eq!(prior.as_deref(), Some(event.id.as_str()));
            assert!(draft.draft.is_empty() && draft.draft_client_id.is_none());
        }
        assert!(app.composer_draft(&a, &b, 19, &handle, text("other"), first, true).is_err());
        let reply = Action::Text { text: content.into(), reply_to: Some(event.id.clone()) };
        assert!(app.composer_draft(&a, &b, 19, &handle, reply.clone(), first, true).is_err());
        assert_eq!(app.history_local(&handle, None, 10).unwrap().0.len(), 1);
        let (draft, prior) = app.composer_draft(&a, &b, 20, &handle, text(content), &next, false).unwrap();
        assert!(prior.is_none());
        assert_eq!(draft.draft_client_id.as_deref(), Some(next.as_str()));
        // A different action with identical text must not consume this attempt.
        let forwarded = app.send_with_client_id(&TestOnlySession, &a, &b, 21, text(content), &"f".repeat(32)).await.unwrap();
        assert_eq!(app.local_chat_state(&handle).unwrap().draft_client_id.as_ref(), Some(&next));
        let second = app.send_with_client_id(&TestOnlySession, &a, &b, 22, text(content), &next).await.unwrap();
        assert_ne!(event.id, second.id);
        assert_ne!(forwarded.id, second.id);
        assert_eq!(app.history_local(&handle, None, 10).unwrap().0.len(), 3);
        assert_eq!(app.due(&a, &b, 23, 10).unwrap().len(), 3);
        let rid = "2".repeat(32);
        app.composer_draft(&a, &b, 24, &handle, reply.clone(), &rid, false).unwrap();
        let edited = app.change_local_chat(&handle, LocalChatChange::Draft { text: "edited".into(), reply: None }).unwrap();
        assert!(edited.draft_client_id.is_none());
        app.composer_draft(&a, &b, 25, &handle, reply.clone(), &rid, false).unwrap();
        app.hide_local(&handle, &event.id).unwrap();
        assert!(app.local_chat_state(&handle).unwrap().draft_client_id.is_none());
        assert!(app.composer_draft(&a, &b, 26, &handle, reply, &rid, false).is_err());
        app.change_local_chat(&handle, LocalChatChange::BlockContact { value: true }).unwrap();
        assert!(app.composer_draft(&a, &b, 27, &handle, text("cannot send"), &rid, false).is_err());
    }

    #[tokio::test]
    async fn failed_crypto_does_not_commit_history_and_reconnect_retries_once(){
        let scratch=Scratch::new();let(a,b)=bindings(&scratch);let ap=scratch.0.join("a.db");let mut alice=open(&ap,7);let ah=Messenger::conversation_handle(&a,&b,14).unwrap();
        assert!(alice.send(&FailSeal,&a,&b,15,text("must not persist")).await.is_err());drop(alice);let mut alice=open(&ap,7);assert!(alice.history_local(&ah,None,10).unwrap().0.is_empty());assert!(alice.due(&a,&b,16,10).unwrap().is_empty());
        let db=rusqlite::Connection::open(&ap).unwrap();let count:i64=db.query_row("SELECT count(*) FROM sealed_records WHERE namespace='im-ratchet-v1'",[],|r|r.get(0)).unwrap();assert_eq!(count,0);drop(db);
        let e=alice.send(&TestOnlySession,&a,&b,20,text("wake test")).await.unwrap();let f=alice.due(&a,&b,20,1).unwrap().remove(0);assert!(alice.due(&a,&b,21,1).unwrap().is_empty());alice.network_reconnected(&a,&b,22).unwrap();let retry=alice.due(&a,&b,22,1).unwrap().remove(0);assert_eq!(retry.event_id,e.id);assert_eq!(retry.frame.ciphertext,f.frame.ciphertext);assert!(alice.due(&a,&b,23,1).unwrap().is_empty());
    }

}

#[test]
fn same_identity_sync_and_group_key_authorization(){
    use spyder_communication::{device_sync::{self,HistoryPage,Import},groups::GroupCredential,messaging::{Message,Status},storage::Store};
    use zeroize::Zeroizing;
    let scratch=Scratch::new();let(g,set,keys)=fixture();let mut ledger=Ledger::from_genesis(g).unwrap();let mut node=LightNode::new(anchor(&set),set.clone()).unwrap();
    let (root,controller,d1,d2,t1,t2)=(sk(11),sk(12),sk(13),sk(14),sk(15),sk(16));
    let op=register(ledger.identity_registry().unwrap(),&root,&controller);let block=ledger.make_block_with_identity(vec![],vec![op],11).unwrap();let p=evidence(&scratch,&ledger,&set,&keys,block);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();
    for (i,d) in [&d1,&d2].into_iter().enumerate(){let op=pair(ledger.identity_registry().unwrap(),&root,&controller,d);let block=ledger.make_block_with_identity(vec![],vec![op],12+i as u64).unwrap();let p=evidence(&scratch,&ledger,&set,&keys,block);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();}
    let snap=ledger.identity_registry().unwrap().snapshot_bytes().unwrap();let id=public_key(&root);
    let make=|d:&SigningKey,t:&SigningKey,s:&str|{let b=Binding{chain_id:set.chain_id.clone(),genesis_hash:set.genesis_hash.clone(),identity_id:id.clone(),device_key:public_key(d),transport_public_key:public_key(t),signal_identity:format!("05{}",s.repeat(32)),issued_ms:11,expires_ms:22,suite:SUITE.into()};let signed=SignedBinding{signature:hex::encode(d.sign(&b.signing_bytes().unwrap()).to_bytes()),binding:b};binding::verify(&node,&snap,&signed,&id,DeviceRole::Wallet,FreshnessPolicy{now_ms:13,max_age_ms:5,max_future_ms:1,min_height:3}).unwrap()};
    let a=make(&d1,&t1,"12");let b=make(&d2,&t2,"13");let key=Zeroizing::new([44;32]);
    let mut sa=Store::open(&scratch.0.join("source.db"),Zeroizing::new([3;32])).unwrap();let mut sb=Store::open(&scratch.0.join("dest.db"),Zeroizing::new([4;32])).unwrap();
    let page=HistoryPage{conversation:"a1".repeat(32),messages:vec![Message{id:"ab".repeat(16),outgoing:true,text:"history".into(),attachment:None,reply_to:None,created_ms:13,edit_revision:0,local_reaction:None,remote_reaction:None,local_reaction_revision:0,remote_reaction_revision:0,status:Status::Read,local_read:false,read_receipt_due:false,hidden:false}]};
    assert!(device_sync::prepare(&mut sa,&a,&a,13,&key,&page).is_err());let packet=device_sync::prepare(&mut sa,&a,&b,13,&key,&page).unwrap();assert!(device_sync::prepare(&mut sa,&a,&b,13,&key,&page).is_err());assert_eq!(device_sync::pending(&sa,&a,&b,13).unwrap().unwrap().ciphertext,packet.ciphertext);
    let mut corrupt=packet.clone();corrupt.ciphertext[24]^=1;assert!(device_sync::receive(&mut sb,&a,&b,13,&key,&corrupt).is_err());assert!(device_sync::receive(&mut sb,&b,&a,13,&key,&packet).is_err());assert!(device_sync::receive(&mut sb,&a,&b,18,&key,&packet).is_err());assert_eq!(device_sync::receive(&mut sb,&a,&b,13,&key,&packet).unwrap(),Import::Stored);drop(sb);
    let mut sb=Store::open(&scratch.0.join("dest.db"),Zeroizing::new([4;32])).unwrap();assert_eq!(device_sync::receive(&mut sb,&a,&b,13,&key,&packet).unwrap(),Import::Duplicate);assert_eq!(device_sync::archived_page(&sb,&a,&b,13,1).unwrap().unwrap().messages[0].text,"history");assert!(device_sync::acknowledge(&mut sa,&a,&b,13,2).is_err());device_sync::acknowledge(&mut sa,&a,&b,13,1).unwrap();assert!(device_sync::pending(&sa,&a,&b,13).unwrap().is_none());
    let mut credential=GroupCredential{chain_id:set.chain_id.clone(),genesis_hash:set.genesis_hash.clone(),identity_id:id,device_key:public_key(&d1),mls_key:sk(17).verifying_key().to_bytes(),expires_ms:17,signature:vec![]};credential.signature=d1.sign(&credential.signing_bytes().unwrap()).to_bytes().to_vec();assert!(credential.verify(&a,13).is_ok());assert!(credential.verify(&b,13).is_err());assert!(credential.verify(&a,17).is_err());credential.mls_key=sk(18).verifying_key().to_bytes();assert!(credential.verify(&a,13).is_err());
}

#[cfg(all(feature="signal-lab",feature="transport"))]
#[tokio::test]
async fn durable_signal_restart_and_authenticated_receipt(){
    use spyder_communication::{signal_durable::DurableSignal,messaging::{Action,Incoming,Messenger,Status},storage::Store};
    use rand09::TryRngCore as _;
    use zeroize::Zeroizing;
    use std::time::{SystemTime,UNIX_EPOCH};
    let now=SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis() as u64;
    let scratch=Scratch::new();let (g,set,keys)=fixture();let mut ledger=Ledger::from_genesis(g).unwrap();let mut node=LightNode::new(anchor(&set),set.clone()).unwrap();
    let (ar,ac,ad,at)=(sk(31),sk(32),sk(33),sk(34));let (br,bc,bd,bt)=(sk(41),sk(42),sk(43),sk(44));
    let (cr,cc,cd,ct)=(sk(51),sk(52),sk(53),sk(54));
    for (i,(r,c,d)) in [(&ar,&ac,&ad),(&br,&bc,&bd),(&cr,&cc,&cd)].into_iter().enumerate(){
        let first=ledger.make_block_with_identity(vec![],vec![register(ledger.identity_registry().unwrap(),r,c)],now+i as u64*2).unwrap();
        let p=evidence(&scratch,&ledger,&set,&keys,first);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();
        let second=ledger.make_block_with_identity(vec![],vec![pair(ledger.identity_registry().unwrap(),r,c,d)],now+i as u64*2+1).unwrap();
        let p=evidence(&scratch,&ledger,&set,&keys,second);node.follow_wire(&wire(&p)).unwrap();ledger.apply_block(p.proposal.block).unwrap();
    }
    let mut rng=rand09::rngs::OsRng.unwrap_err();
    let ak=libsignal_protocol::IdentityKeyPair::generate(&mut rng);let bk=libsignal_protocol::IdentityKeyPair::generate(&mut rng);let ck=libsignal_protocol::IdentityKeyPair::generate(&mut rng);
    let a_public=hex::encode(ak.identity_key().serialize());let b_public=hex::encode(bk.identity_key().serialize());
    let snap=ledger.identity_registry().unwrap().snapshot_bytes().unwrap();
    let make=|r:&SigningKey,d:&SigningKey,t:&SigningKey,s:String|{
        let id=public_key(r);let b=Binding{chain_id:set.chain_id.clone(),genesis_hash:set.genesis_hash.clone(),identity_id:id.clone(),device_key:public_key(d),transport_public_key:public_key(t),signal_identity:s,issued_ms:now,expires_ms:now+60000,suite:SUITE.into()};
        let signed=SignedBinding{signature:hex::encode(d.sign(&b.signing_bytes().unwrap()).to_bytes()),binding:b};
        binding::verify(&node,&snap,&signed,&id,DeviceRole::Wallet,FreshnessPolicy{now_ms:now+5,max_age_ms:60000,max_future_ms:1000,min_height:6}).unwrap()
    };
    let a=make(&ar,&ad,&at,a_public);let b=make(&br,&bd,&bt,b_public);let c=make(&cr,&cd,&ct,hex::encode(ck.identity_key().serialize()));
    let engine=DurableSignal;
    let ap=scratch.0.join("durable-a.db");let bp=scratch.0.join("durable-b.db");
    let open_a=||Messenger::new(Store::open(&ap,Zeroizing::new([7;32])).unwrap());
    let open_b=||Messenger::new(Store::open(&bp,Zeroizing::new([8;32])).unwrap());
    let t=now+5;
    let mut alice=open_a();let mut bob=open_b();
    assert!(alice.provision_signal(&a,t,&bk).is_err());
    alice.prepare_signal(&a,t,&ak).unwrap();
    alice.prepare_signal(&a,t,&ak).unwrap(); // restart-safe; no unused prekeys
    assert!(alice.prepare_signal(&a,t,&bk).is_err());
    let _=alice.replenish_signal(&a,t).unwrap();
    let bundle=bob.provision_signal(&b,t,&bk).unwrap();
    let next=bob.replenish_signal(&b,t).unwrap();
    assert_ne!(bundle.signed_pre_key_id().unwrap(),next.signed_pre_key_id().unwrap());
    let mut direct=None;
    let bytes=bob.allocate_prekey(&b,&a,t,|bundle|{direct=Some(bundle);Ok(b"fixture-public-encoding".to_vec())}).unwrap();
    let direct=direct.unwrap();assert_ne!(next.signed_pre_key_id().unwrap(),direct.signed_pre_key_id().unwrap());
    drop(bob);let mut bob=open_b();
    assert_eq!(bob.allocate_prekey(&b,&a,t,|_|panic!("must reuse durable allocation")).unwrap(),bytes);
    assert!(!alice.signal_ready(&a,&b,t).unwrap());
    assert!(alice.establish_signal(&a,&b,t,&direct).await.is_ok());
    assert!(alice.signal_ready(&a,&b,t).unwrap());
    // A different enrolled device receiving a copied public bundle must not
    // consume the one-time keys allocated exclusively to Alice.
    let mut mallory=Messenger::new(Store::open(&scratch.0.join("durable-c.db"),Zeroizing::new([6;32])).unwrap());
    mallory.prepare_signal(&c,t,&ck).unwrap();
    mallory.establish_signal(&c,&b,t,&direct).await.unwrap();
    mallory.send(&engine,&c,&b,t,Action::Text{text:"copied prekey".into(),reply_to:None}).await.unwrap();
    let copied=mallory.due(&c,&b,t,1).unwrap().remove(0);
    assert!(bob.receive(&engine,&b,&c,t,&copied.frame).await.is_err());
    assert!(alice.establish_signal(&a,&b,t,&bundle).await.is_err());
    drop(alice);drop(bob);
    let mut alice=open_a();let mut bob=open_b();
    let e=alice.send_with_client_id(&engine,&a,&b,t,Action::Text{text:"persistent PQXDH".into(),reply_to:None},"00000000000000000000000000000001").await.unwrap();
    let packet=alice.due(&a,&b,t,1).unwrap().remove(0);
    drop(alice);let mut alice=open_a();
    let retry=alice.due(&a,&b,t+1000,1).unwrap().remove(0);
    assert_eq!(packet.frame.ciphertext,retry.frame.ciphertext);
    let mut bad=retry.frame.clone();let last=bad.ciphertext.len()-1;bad.ciphertext[last]^=1;
    assert!(bob.receive(&engine,&b,&a,t+1000,&bad).await.is_err());
    // Offline mailbox is an independent durable store. Bob is not online when
    // Alice deposits the frame; relay acknowledgement must not mark delivery.
    use spyder_communication::mailbox::{self,Capabilities,MailboxStore,Request,Response};
    let caps=Capabilities::generate().unwrap();let relay_path=scratch.0.join("durable-relay.db");
    let mut relay=MailboxStore::open(&relay_path,&[9;32]).unwrap();
    assert!(matches!(relay.handle(Request::Register{read:*caps.read,write_commitment:mailbox::write_hash(&caps.write),admission:[9;32]},t).unwrap(),Response::Registered));
    drop(bob);
    assert!(matches!(relay.handle(Request::Put{mailbox:caps.id(),write:*caps.write,frame:retry.frame.clone()},t+1000).unwrap(),Response::Stored{..}));
    let handle=Messenger::conversation_handle(&a,&b,t).unwrap();
    assert_eq!(alice.history_local(&handle,None,10).unwrap().0[0].status,Status::Queued);
    drop(relay);let mut relay=MailboxStore::open(&relay_path,&[9;32]).unwrap();let mut bob=open_b();
    let Response::Packets{items}=relay.handle(Request::Fetch{read:*caps.read,limit:4},t+1000).unwrap() else{panic!("mailbox fetch failed")};
    assert_eq!(items.len(),1);
    let relay_peer=libp2p::identity::Keypair::generate_ed25519().public().to_peer_id();
    let route=spyder_communication::mailbox_transport::ReadRoute{relay:relay_peer,read:Zeroizing::new(*caps.read),conversation:Messenger::conversation_handle(&b,&a,t).unwrap()};
    let (incoming,delete)=spyder_communication::mailbox_transport::accept(&mut bob,&engine,&b,&a,t+1000,&route,relay_peer,&items[0]).await.unwrap();
    assert!(matches!(incoming,Incoming::Content{..}));
    assert!(bob.signal_ready(&b,&a,t+1000).unwrap());
    assert!(bob.allocate_prekey(&b,&a,t+1000,|_|panic!("must not allocate after session")).is_err());
    assert!(matches!(relay.handle(delete,t+1000).unwrap(),Response::Deleted));
    drop(bob);let mut bob=open_b();
    assert!(matches!(bob.receive(&engine,&b,&a,t+1001,&retry.frame).await.unwrap(),Incoming::Duplicate));
    let receipt=bob.due(&b,&a,t+1001,1).unwrap().remove(0);
    assert!(matches!(alice.receive(&engine,&a,&b,t+1001,&receipt.frame).await.unwrap(),Incoming::Receipt{..}));
    let handle=Messenger::conversation_handle(&a,&b,t+1001).unwrap();
    let history=alice.history_local(&handle,None,10).unwrap().0;
    assert_eq!(history.len(),1);assert_eq!(history[0].id,e.id);assert_eq!(history[0].status,Status::Delivered);
    drop(alice);drop(bob);
    let mut alice=open_a();let mut bob=open_b();
    let r=bob.send(&engine,&b,&a,t+2000,Action::Text{text:"reply after restart".into(),reply_to:None}).await.unwrap();
    let packets=bob.due(&b,&a,t+2000,16).unwrap();
    let reply=packets.iter().find(|d|d.event_id==r.id).unwrap();
    assert!(matches!(alice.receive(&engine,&a,&b,t+2000,&reply.frame).await.unwrap(),Incoming::Content{..}));
}

#[cfg(all(feature="transport",feature="signal-lab"))]
#[test]
fn native_host_abi_open_command_close_and_reopen(){
    use spyder_communication::native_host::{spyder_comm_host_open_v1,spyder_comm_host_command_v1,spyder_comm_host_close_v1};
    use serde_json::json;
    unsafe extern "C" fn save(_: *mut std::ffi::c_void,_:*const u8,_:usize)->i32{0}
    let scratch=Scratch::new();let (_,set,_)=fixture();
    let cfg=serde_json::to_vec(&json!({"anchor":anchor(&set),"validators":set,"checkpoint":null,"database":scratch.0.join("native.db"),"max_age_ms":60000,"max_future_ms":1000,"min_height":0})).unwrap();
    let key=[7u8;32];let transport=libp2p::identity::Keypair::generate_ed25519().to_protobuf_encoding().unwrap();
    let open=||unsafe{spyder_comm_host_open_v1(cfg.as_ptr(),cfg.len(),key.as_ptr(),transport.as_ptr(),transport.len(),Some(save),std::ptr::null_mut())};
    let h=open();assert!(!h.is_null());assert!(open().is_null());
    let mut out=vec![0u8;4*1024*1024];
    let cmd=br#"{"op":"changes"}"#;
    let n=unsafe{spyder_comm_host_command_v1(h,cmd.as_ptr(),cmd.len(),out.as_mut_ptr(),out.len())};assert!(n>0);assert_eq!(serde_json::from_slice::<serde_json::Value>(&out[..n as usize]).unwrap()["ok"],true);
    let cmd=br#"{"op":"search","prefix":"as","limit":10}"#;
    let n=unsafe{spyder_comm_host_command_v1(h,cmd.as_ptr(),cmd.len(),out.as_mut_ptr(),out.len())};assert!(n>0);assert_eq!(serde_json::from_slice::<serde_json::Value>(&out[..n as usize]).unwrap()["ok"],false); // no verified snapshot
    unsafe{spyder_comm_host_close_v1(h)};let h=open();assert!(!h.is_null());unsafe{spyder_comm_host_close_v1(h)};
}

#[cfg(all(feature = "signal-lab", feature = "transport"))]
#[path = "fixtures/native_requests.rs"]
mod native_requests;
