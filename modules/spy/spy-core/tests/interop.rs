use spy_core::*;
use serde_json::Value;
fn fixture()->Value { serde_json::from_str(include_str!("../../fixtures/password-v1.json")).unwrap() }
fn hex(s:&str)->Vec<u8>{s.as_bytes().chunks_exact(2).map(|c|u8::from_str_radix(std::str::from_utf8(c).unwrap(),16).unwrap()).collect()}
#[test] fn foundation_vector(){
    let f=fixture(); let file=include_bytes!("../../fixtures/password-v1.spy");
    let clear=open_password(file,f["password"].as_str().unwrap().as_bytes()).unwrap(); let entries=decode_entries(&clear).unwrap();
    for (entry,v) in entries.iter().zip(f["entries"].as_array().unwrap()) { assert_eq!(entry.name,v["name"].as_str().unwrap()); assert_eq!(entry.media_type,v["media_type"].as_str().unwrap()); assert_eq!(entry.data,hex(v["data_hex"].as_str().unwrap()).as_slice()); }
    assert_eq!(entries.len(),3); assert_eq!(&*encode_entries(&entries).unwrap(),&*clear);
    let fresh=seal_password(&clear,f["password"].as_str().unwrap().as_bytes()).unwrap(); assert_ne!(fresh.as_slice(),&file[..]); assert_eq!(&*open_password(&fresh,f["password"].as_str().unwrap().as_bytes()).unwrap(),&*clear);
}
#[test] fn identity_roundtrip_and_wrong_key(){
    let clear=encode_entries(&[Entry{name:"private.txt",media_type:"text/plain",data:b"private content"}]).unwrap();
    let (sk,pk)=generate_identity(); let (wrong,_)=generate_identity(); let blob=seal_identity(&clear,&pk).unwrap();
    assert_eq!(inspect(&blob),Ok(2)); assert_eq!(&*open_identity(&blob,&sk).unwrap(),&*clear);
    assert_eq!(open_identity(&blob,&wrong).unwrap_err(),Error::Authentication); assert_eq!(open_password(&blob,b"pass").unwrap_err(),Error::Unsupported);
    for offset in [20,44,76,123,124,blob.len()-1] { let mut bad=blob.clone(); bad[offset]^=1; assert!(open_identity(&bad,&sk).is_err()); }
    assert!(!blob.windows(b"private content".len()).any(|w|w==b"private content"));
}
#[test] fn malformed_preflight(){
    let f=include_bytes!("../../fixtures/password-v1.spy");
    for i in 0..f.len(){ assert!(inspect(&f[..i]).is_err()); }
    let mut b=f.to_vec(); b.push(0); assert!(inspect(&b).is_err());
    let mut b=f.to_vec(); b[8]=1; assert_eq!(inspect(&b),Err(Error::Unsupported));
    assert!(encode_entries(&[Entry{name:"../bad",media_type:"text/plain",data:b""}]).is_err());
    assert!(encode_entries(&[Entry{name:"x",media_type:"text/html\n",data:b""}]).is_err());
}
#[test] fn password_auth(){let f=include_bytes!("../../fixtures/password-v1.spy"); assert_eq!(open_password(f,b"wrong").unwrap_err(),Error::Authentication); let mut bad=f.to_vec(); let n=bad.len()-1; bad[n]^=1; let v=fixture(); assert_eq!(open_password(&bad,v["password"].as_str().unwrap().as_bytes()).unwrap_err(),Error::Authentication);}
#[test] fn ffi_contract(){
    use spy_core::ffi::*;
    let f=include_bytes!("../../fixtures/password-v1.spy"); let pw=fixture(); let pw=pw["password"].as_str().unwrap().as_bytes();
    let mut b=SpyBuffer{ptr:std::ptr::null_mut(),len:0};
    unsafe {
        assert_eq!(spy_open_password(f.as_ptr(),f.len(),pw.as_ptr(),pw.len(),&mut b),0);
        assert!(!b.ptr.is_null()); let clear=std::slice::from_raw_parts(b.ptr,b.len);
        assert_eq!(decode_entries(clear).unwrap().len(),3);
        let old=b.ptr; let old_len=b.len;
        assert_eq!(spy_open_password(f.as_ptr(),f.len(),pw.as_ptr(),pw.len(),&mut b),1);
        assert_eq!(b.ptr,old); assert_eq!(b.len,old_len);
        spy_buffer_free(&mut b); assert!(b.ptr.is_null()); assert_eq!(b.len,0);
        spy_buffer_free(&mut b);
        assert_eq!(spy_open_password(f.as_ptr(),f.len(),b"bad".as_ptr(),3,&mut b),2);
        assert!(b.ptr.is_null()); assert_eq!(b.len,0);
        assert_eq!(spy_open_password(std::ptr::null(),1,pw.as_ptr(),pw.len(),&mut b),1);
    }
}

#[test] fn independent_hpke_vector() {
    let f:Value=serde_json::from_str(include_str!("../../fixtures/identity-v1.json")).unwrap();
    let blob=include_bytes!("../../fixtures/identity-v1.spy");
    let sk=hex(f["private_hex"].as_str().unwrap());
    let expected=hex(f["clear_hex"].as_str().unwrap());
    assert_eq!(&*open_identity(blob,&sk).unwrap(),&expected);
    let pk=hex(f["public_hex"].as_str().unwrap());
    let new=seal_identity(&expected,&pk).unwrap();
    assert_eq!(&*open_identity(&new,&sk).unwrap(),&expected);
}
#[test] fn parser_seeded_fuzz() {
    let mut state=0x12345678u32;
    for len in 0..4096usize {
        let mut b=vec![0;len%512];
        for v in &mut b { state ^= state << 13; state ^= state >> 17; state ^= state << 5; *v=state as u8; }
        let _=inspect(&b); let _=decode_entries(&b);
    }
}
