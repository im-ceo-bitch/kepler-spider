//! Bounded stateless proof bridge. No network or signing operations in C ABI yet.
use crate::binding::{self, SignedBinding};
use serde::Deserialize;
use serde_json::{json,Value};
use spider_chain::{consensus::ValidatorSet,identity::DeviceRole,light_node::{Checkpoint,FreshnessPolicy,LightNode,TrustAnchor}};
const MAX_HOST:usize=128*1024; const MAX_PROOF:usize=48*1024*1024; const MAX_OUT:usize=128*1024;
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct Host { anchor:TrustAnchor,validators:ValidatorSet,local_checkpoint:Option<Checkpoint>, now_ms:u64,max_age_ms:u64,max_future_ms:u64,min_height:u64,expected_identity:String,role:DeviceRole }
#[derive(Deserialize)] #[serde(deny_unknown_fields)]
struct Proof { evidence:Vec<String>,snapshot:String,signed_binding:SignedBinding }
fn run(host:&[u8],proof:&[u8])->Result<Value,String>{
    if host.is_empty()||host.len()>MAX_HOST||proof.is_empty()||proof.len()>MAX_PROOF{return Err("input size rejected".into());}
    let h:Host=serde_json::from_slice(host).map_err(|_|"bad trusted input")?;
    let p:Proof=serde_json::from_slice(proof).map_err(|_|"bad proof input")?;
    let policy=FreshnessPolicy{now_ms:h.now_ms,max_age_ms:h.max_age_ms,max_future_ms:h.max_future_ms,min_height:h.min_height};
    let mut node=match h.local_checkpoint{Some(c)=>LightNode::resume_trusted(h.anchor,h.validators,c)?,None=>LightNode::new(h.anchor,h.validators)?};
    if !p.evidence.is_empty(){node.follow_batch(&p.evidence.into_iter().map(String::into_bytes).collect::<Vec<_>>())?;}
    let v=binding::verify(&node,p.snapshot.as_bytes(),&p.signed_binding,&h.expected_identity,h.role,policy)?;
    Ok(json!({"ok":true,"binding":v.binding(),"verified_height":v.height(),"usable_until_ms":v.usable_until_ms(),"checkpoint":node.checkpoint(),"live_tip_proven":false}))
}
pub fn verify_json(host:&[u8],proof:&[u8])->Vec<u8>{
    let val=run(host,proof).unwrap_or_else(|_|json!({"ok":false,"error":"peer proof rejected"}));serde_json::to_vec(&val).unwrap_or_else(|_|b"{\"ok\":false}".to_vec())
}
/// # Safety
/// Valid non-overlapping buffers for stated lengths; input memory must not mutate.
/// Returns required/output size, -1 boundary error, -2 panic. No partial writes.
#[no_mangle]
pub unsafe extern "C" fn spyder_comm_verify_peer_v1(h:*const u8,hl:usize,p:*const u8,pl:usize,o:*mut u8,cap:usize)->isize{
    if h.is_null()||p.is_null()||hl==0||hl>MAX_HOST||pl==0||pl>MAX_PROOF||cap>MAX_OUT||(o.is_null()&&cap!=0){return -1;}
    std::panic::catch_unwind(||{
        let h=unsafe{std::slice::from_raw_parts(h,hl)};let p=unsafe{std::slice::from_raw_parts(p,pl)};
        let v=verify_json(h,p);if v.len()>MAX_OUT{return -1;}
        if !o.is_null()&&cap>=v.len(){unsafe{std::ptr::copy_nonoverlapping(v.as_ptr(),o,v.len())};}v.len() as isize
    }).unwrap_or(-2)
}
