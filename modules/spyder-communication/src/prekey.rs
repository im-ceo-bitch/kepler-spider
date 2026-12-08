//! Authenticated direct prekey exchange. Public keys only; no directory secrets.
use crate::binding::SignedBinding;
use serde::{Deserialize,Serialize};
pub const PROTOCOL: &str = "/spyder/prekey/1.0.0";
#[derive(Debug,Serialize,Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request { pub name:String, pub signed:SignedBinding }
#[derive(Debug,Serialize,Deserialize)]
#[serde(tag="result",rename_all="snake_case",deny_unknown_fields)]
pub enum Response { Bundle { bytes:Vec<u8> }, Rejected }
#[cfg(feature="transport")]
pub type BehaviourType=libp2p::request_response::cbor::Behaviour<Request,Response>;
#[cfg(feature="transport")]
pub fn behaviour()->BehaviourType {
    use libp2p::{request_response,StreamProtocol};
    let codec=request_response::cbor::codec::Codec::default().set_request_size_maximum(8192).set_response_size_maximum(32768);
    BehaviourType::with_codec(codec,[(StreamProtocol::new(PROTOCOL),request_response::ProtocolSupport::Full)],request_response::Config::default().with_request_timeout(std::time::Duration::from_secs(15)).with_max_concurrent_streams(16))
}
