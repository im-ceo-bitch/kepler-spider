use spyder_communication::{storage::Store,wire::{CipherFrame,MAX_CIPHERTEXT},ffi::verify_json};
use zeroize::Zeroizing;
use rusqlite::{Connection,params};
#[test]
fn encrypted_records_atomic_rollback_and_tamper() {
    let dir=std::env::temp_dir().join(format!("spyder-store-test-{}",std::process::id()));
    std::fs::create_dir(&dir).unwrap();let path=dir.join("records.sqlite");
    let mut store=Store::open(&path,Zeroizing::new([9;32])).unwrap();
    store.put_batch(&[("session","a",b"secret ratchet record"),("outbox","a",b"encrypted message")]).unwrap();
    assert_eq!(&store.get("session","a").unwrap().unwrap()[..],b"secret ratchet record");
    assert!(store.put_batch(&[("session","a",b"new"),("","bad",b"x")]).is_err());
    assert_eq!(&store.get("session","a").unwrap().unwrap()[..],b"secret ratchet record");
    let db=Connection::open(&path).unwrap();
    let row:Vec<u8>=db.query_row("SELECT ciphertext FROM sealed_records WHERE namespace='session'",[],|r|r.get(0)).unwrap();
    assert!(!row.windows(b"secret ratchet record".len()).any(|w|w==b"secret ratchet record"));
    db.execute("UPDATE sealed_records SET ciphertext=?1 WHERE namespace='outbox'",params![row]).unwrap();
    assert!(store.get("outbox","a").is_err());
    drop(db);drop(store);
    let wrong=Store::open(&path,Zeroizing::new([8;32])).unwrap();assert!(wrong.get("session","a").is_err());drop(wrong);std::fs::remove_dir_all(dir).unwrap();
}
#[test]
fn bounds_and_fail_closed_ffi(){
    for (v,k,n) in [(0,2,1),(1,8,1),(1,3,0),(1,2,MAX_CIPHERTEXT+1)]{assert!(CipherFrame{version:v,kind:k,ciphertext:vec![42;n]}.validate().is_err());}
    let r:serde_json::Value=serde_json::from_slice(&verify_json(b"{}",b"{}")).unwrap();assert_eq!(r["ok"],false);assert!(r.get("checkpoint").is_none());
}
