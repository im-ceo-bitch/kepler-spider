//! Offline check of the exact v1 Keychain record before the wallet signs a
//! public device binding. Only the established provider APIs decode keypairs.
//! The caller retains ownership of the bytes. No key or error is returned.
use super::{identity, sig, unhex};
use serde::Deserialize;
use zeroize::Zeroizing;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Record<'a> {
    storage_key: &'a str,
    transport_key: &'a str,
    signal_key: &'a str,
    transport_public_key: &'a str,
    signal_identity: &'a str,
}

fn check(input: &[u8]) -> Option<()> {
    let keys: Record<'_> = serde_json::from_slice(input).ok()?;
    for text in [
        keys.storage_key,
        keys.transport_key,
        keys.signal_key,
        keys.transport_public_key,
        keys.signal_identity,
    ] {
        if text.is_empty()
            || text.len() > 1024
            || text.len() % 2 != 0
            || !text
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
            || text.bytes().all(|b| b == b'0')
        {
            return None;
        }
    }
    if keys.storage_key.len() != 64
        || keys.transport_public_key.len() != 64
        || keys.signal_identity.len() != 66
        || !keys.signal_identity.starts_with("05")
    {
        return None;
    }

    let raw = Zeroizing::new(unhex(keys.transport_key, 512).ok()?);
    let transport = identity::Keypair::from_protobuf_encoding(&raw).ok()?;
    let public = transport.public().try_into_ed25519().ok()?;
    if hex::encode(public.to_bytes()) != keys.transport_public_key
        || Zeroizing::new(transport.to_protobuf_encoding().ok()?).as_slice() != raw.as_slice()
    {
        return None;
    }

    let raw = Zeroizing::new(unhex(keys.signal_key, 512).ok()?);
    let pair = sig::IdentityKeyPair::try_from(raw.as_slice()).ok()?;
    let derived = sig::IdentityKeyPair::try_from(pair.private_key().clone()).ok()?;
    if pair.identity_key() != derived.identity_key()
        || hex::encode(pair.identity_key().serialize()) != keys.signal_identity
        || Zeroizing::new(pair.serialize().into_vec()).as_slice() != raw.as_slice()
    {
        return None;
    }
    Some(())
}

/// # Safety
/// `input` points to a readable, immutable, local record for this call.
#[no_mangle]
pub unsafe extern "C" fn spyder_comm_validate_keys_v1(input: *const u8, len: usize) -> i32 {
    if input.is_null() || len == 0 || len > 4096 {
        return 0;
    }
    std::panic::catch_unwind(|| {
        let bytes = unsafe { std::slice::from_raw_parts(input, len) };
        i32::from(check(bytes).is_some())
    })
    .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_credential_boundary_accepts_generated_pairs_only() {
        let mut bytes = Zeroizing::new([0u8; 4096]);
        let n =
            unsafe { super::super::spyder_comm_generate_keys_v1(bytes.as_mut_ptr(), bytes.len()) };
        assert!(n > 0);
        unsafe {
            assert_eq!(spyder_comm_validate_keys_v1(bytes.as_ptr(), n as usize), 1);
            assert_eq!(
                spyder_comm_validate_keys_v1(bytes.as_ptr(), n as usize - 1),
                0
            );
            assert_eq!(spyder_comm_validate_keys_v1(std::ptr::null(), 1), 0);
            assert_eq!(spyder_comm_validate_keys_v1(bytes.as_ptr(), 0), 0);
            assert_eq!(spyder_comm_validate_keys_v1(bytes.as_ptr(), 4097), 0);
        }
    }
}
