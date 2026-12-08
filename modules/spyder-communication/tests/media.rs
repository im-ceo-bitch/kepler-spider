use spyder_communication::{media::{Manifest,MediaKind,CHUNK_SIZE},storage::Store};
use std::io::Cursor;
use zeroize::Zeroizing;
#[test]
fn resume_authenticate_and_assemble(){
 let mut src=Cursor::new(vec![0x53;CHUNK_SIZE*2+19]);let m=Manifest::from_reader(&mut src,MediaKind::Photo,"photo.jpg".into(),"image/jpeg".into()).unwrap();
 let path=std::env::temp_dir().join(format!("spyder-media-{}.db",hex::encode(m.id)));let mut s=Store::open(&path,Zeroizing::new([7;32])).unwrap();
 let a=m.seal_from(&mut src,0).unwrap();let b=m.seal_from(&mut src,1).unwrap();let c=m.seal_from(&mut src,2).unwrap();
 assert!(m.accept(&mut s,1,&a).is_err());let mut bad=b.clone();bad[25]^=1;assert!(m.accept(&mut s,1,&bad).is_err());
 m.accept(&mut s,2,&c).unwrap();m.accept(&mut s,0,&a).unwrap();m.accept(&mut s,0,&a).unwrap();assert!(m.fetch(&s,0,&[0;32]).is_err());assert!(m.fetch(&s,0,&m.read_cap).unwrap().is_some());
 assert_eq!(m.missing(&s,0,10).unwrap().0,vec![1]);let mut out=vec![];assert!(m.assemble(&s,&mut out).is_err());assert!(out.is_empty());drop(s);
 let mut s=Store::open(&path,Zeroizing::new([7;32])).unwrap();m.accept(&mut s,1,&b).unwrap();assert!(m.missing(&s,0,10).unwrap().0.is_empty());m.assemble(&s,&mut out).unwrap();assert_eq!(out,src.into_inner());
 let other=m.seal(1,&vec![0;CHUNK_SIZE]).unwrap();assert!(m.accept(&mut s,1,&other).is_err());drop(s);let _=std::fs::remove_file(path);
}
#[test]
fn full_digest_before_export(){let mut src=Cursor::new(vec![1;5]);let m=Manifest::from_reader(&mut src,MediaKind::Document,"test.bin".into(),"application/octet-stream".into()).unwrap();let mut s=Store::open(std::path::Path::new(":memory:"),Zeroizing::new([3;32])).unwrap();let bad=m.seal(0,&[2;5]).unwrap();m.accept(&mut s,0,&bad).unwrap();let mut out=vec![];assert!(m.assemble(&s,&mut out).is_err());assert!(out.is_empty());assert!(Manifest::from_reader(&mut src,MediaKind::Document,"../a".into(),"application/octet-stream".into()).is_err());}
#[test]
fn sodium_interop_vector(){let f:serde_json::Value=serde_json::from_str(include_str!("../test-vectors/media-v1.json")).unwrap();let m:Manifest=serde_json::from_value(f["manifest"].clone()).unwrap();let wire=hex::decode(f["wire_hex"].as_str().unwrap()).unwrap();assert_eq!(m.open(0,&wire).unwrap().as_slice(),hex::decode(f["plain_hex"].as_str().unwrap()).unwrap());}
