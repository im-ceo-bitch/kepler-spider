//! Transport framing; never encodes plaintext message content or delivery status.
use serde::{Deserialize, Serialize};
pub const PROTOCOL: &str = "/spyder/communication/1.0.0";
pub const MAX_CIPHERTEXT: usize = 64 * 1024;
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CipherFrame { pub version: u8, pub kind: u8, pub ciphertext: Vec<u8> }
impl CipherFrame {
    pub fn validate(&self) -> Result<(), &'static str> {
        if self.version != 1 || !matches!(self.kind, 2 | 3) || self.ciphertext.is_empty() || self.ciphertext.len() > MAX_CIPHERTEXT { return Err("invalid encrypted frame"); }
        Ok(())
    }
}
/// Wire acknowledgement is not an authenticated delivery/read receipt.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TransportAck { pub accepted_for_processing: bool }
