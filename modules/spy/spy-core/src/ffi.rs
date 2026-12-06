//! Small synchronous C ABI. Caller owns input; output must be freed by spy_buffer_free.
use super::*;
use std::{panic::{catch_unwind, AssertUnwindSafe}, ptr, slice, sync::Mutex};
static OPERATION: Mutex<()> = Mutex::new(());
#[repr(C)]
pub struct SpyBuffer { pub ptr: *mut u8, pub len: usize }
impl SpyBuffer { fn empty() -> Self { Self {ptr:ptr::null_mut(),len:0} } }
unsafe fn bytes<'a>(p:*const u8,n:usize,max:usize)->Result<&'a [u8]> {
    if n>max || (p.is_null() && n!=0) {return Err(Error::Format)}
    if n==0 {return Ok(&[])} Ok(slice::from_raw_parts(p,n))
}
unsafe fn run(out:*mut SpyBuffer, f:impl FnOnce()->Result<Zeroizing<Vec<u8>>>)->i32 {
    if out.is_null(){return Error::Format as i32}
    // Do not leak or overwrite an output that the caller has not freed.
    if !(*out).ptr.is_null() || (*out).len != 0 { return Error::Format as i32; }
    let _guard = match OPERATION.try_lock() { Ok(g)=>g, Err(_)=>return Error::Busy as i32 };
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(mut v)) => { let raw=std::mem::take(&mut *v).into_boxed_slice(); let len=raw.len(); let ptr=Box::into_raw(raw) as *mut u8; ptr::write(out,SpyBuffer{ptr,len}); 0 },
        Ok(Err(e))=>e as i32, Err(_)=>Error::Internal as i32
    }
}
/// # Safety: Valid nonoverlapping pointers; output initialized to {NULL,0}; caller must not share output concurrently.
#[no_mangle] pub unsafe extern "C" fn spy_seal_password(p:*const u8,n:usize,k:*const u8,m:usize,out:*mut SpyBuffer)->i32 {
    run(out,||seal_password(bytes(p,n,MAX_PLAIN)?,bytes(k,m,1024)?).map(Zeroizing::new))
}
#[no_mangle] pub unsafe extern "C" fn spy_open_password(p:*const u8,n:usize,k:*const u8,m:usize,out:*mut SpyBuffer)->i32 {
    run(out,||open_password(bytes(p,n,MAX_FILE)?,bytes(k,m,1024)?))
}
#[no_mangle] pub unsafe extern "C" fn spy_seal_identity(p:*const u8,n:usize,k:*const u8,m:usize,out:*mut SpyBuffer)->i32 {
    run(out,||seal_identity(bytes(p,n,MAX_PLAIN)?,bytes(k,m,32)?).map(Zeroizing::new))
}
#[no_mangle] pub unsafe extern "C" fn spy_open_identity(p:*const u8,n:usize,k:*const u8,m:usize,out:*mut SpyBuffer)->i32 {
    run(out,||open_identity(bytes(p,n,MAX_FILE)?,bytes(k,m,32)?))
}
#[no_mangle] pub unsafe extern "C" fn spy_buffer_free(out:*mut SpyBuffer) {
    if out.is_null(){return} let b=ptr::replace(out,SpyBuffer::empty()); if !b.ptr.is_null(){ let mut data=Box::from_raw(ptr::slice_from_raw_parts_mut(b.ptr,b.len)); use zeroize::Zeroize; data.as_mut().zeroize(); }
}
