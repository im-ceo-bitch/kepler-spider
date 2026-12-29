//! Disposable integration fixture for a private, throwaway names-devnet only.
//! Creates no files, submits nothing and never prints private key material.
//! Submit the returned operations in order, waiting for each confirmation.
#![forbid(unsafe_code)]

use ed25519_dalek::{Signer, SigningKey};
use rand_core::{OsRng, RngCore};
use serde::Deserialize;
use serde_json::json;
use spider_chain::{
    consensus::ValidatorSet,
    identity::{
        commitment::NAME_CHAIN_ID,
        device::{pairing_payload, public_key, register_identity, revoke_device, PairingRequest},
        registry::IdentityRegistry,
        DeviceRole, Operation, Payload, SignedOperation, VERSION,
    },
    light_node::{LightNode, TrustAnchor},
};
use spyder_communication::binding::{Binding, SignedBinding, SUITE};
use std::{
    error::Error,
    fs::File,
    io::Read,
    time::{SystemTime, UNIX_EPOCH},
};
use zeroize::Zeroizing;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Public {
    anchor: TrustAnchor,
    validators: ValidatorSet,
}

fn fresh() -> SigningKey {
    let mut seed = Zeroizing::new([0u8; 32]);
    OsRng.fill_bytes(&mut *seed);
    SigningKey::from_bytes(&seed)
}

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let [path, height] = args.as_slice() else {
        return Err("usage: pilot-fixture PUBLIC_JSON HEIGHT".into());
    };
    let height: u64 = height.parse()?;
    let until = height.checked_add(128).ok_or("height overflow")?;
    let mut bytes = Vec::new();
    File::open(path)?.take(131073).read_to_end(&mut bytes)?;
    if bytes.len() > 131072 {
        return Err("oversized public configuration".into());
    }
    let Public { anchor, validators } = serde_json::from_slice(&bytes)?;
    if anchor.chain_id != NAME_CHAIN_ID {
        return Err("private names devnet required".into());
    }
    LightNode::new(anchor.clone(), validators)?;
    let (root, controller, device) = (fresh(), fresh(), fresh());
    let identity = public_key(&root);
    let mut registry = IdentityRegistry::new(&anchor.chain_id, &anchor.genesis_hash, height)?;
    let register = register_identity(&registry, &root, &controller, until)?;
    registry.apply_height(height + 1, std::slice::from_ref(&register))?;
    let payload = pairing_payload(
        &registry,
        &identity,
        &public_key(&device),
        DeviceRole::Wallet,
        until,
    )?;
    let pair = PairingRequest::create(payload, &device)
        .map_err(|_| "pair proof failed")?
        .approve(&controller, &registry)?;
    registry.apply_height(height + 2, std::slice::from_ref(&pair))?;
    let name = format!("pilot-{}", &identity[..12]);
    let payload = Payload {
        version: VERSION,
        chain_id: registry.chain_id().into(),
        genesis_hash: registry.genesis_hash().into(),
        identity_id: identity.clone(),
        sequence: 2,
        valid_from: height + 3,
        valid_until: until,
        author_key: public_key(&controller),
        operation: Operation::NameClaim { name: name.clone() },
    };
    let claim = SignedOperation {
        signature: hex::encode(
            controller
                .sign(&payload.signing_bytes().map_err(|_| "invalid name claim")?)
                .to_bytes(),
        ),
        payload,
        key_proof: None,
    };
    registry.apply_height(height + 3, std::slice::from_ref(&claim))?;
    let revoke = revoke_device(&registry, &identity, &public_key(&device), &root, until)?;
    let transport = libp2p::identity::Keypair::generate_ed25519()
        .public()
        .try_into_ed25519()?;
    // A separate ephemeral Curve25519 public key in the binding wire format.
    // This fixture exercises identity publication only, with no Signal session.
    let signal = fresh().verifying_key().to_montgomery().to_bytes();
    let issued_ms: u64 = SystemTime::now()
        .duration_since(UNIX_EPOCH)?
        .as_millis()
        .try_into()?;
    let binding = Binding {
        chain_id: anchor.chain_id,
        genesis_hash: anchor.genesis_hash,
        identity_id: identity.clone(),
        device_key: public_key(&device),
        transport_public_key: hex::encode(transport.to_bytes()),
        signal_identity: format!("05{}", hex::encode(signal)),
        suite: SUITE.into(),
        issued_ms,
        expires_ms: issued_ms.checked_add(900_000).ok_or("time overflow")?,
    };
    let signed = SignedBinding {
        signature: hex::encode(device.sign(&binding.signing_bytes()?).to_bytes()),
        binding,
    };
    println!(
        "{}",
        json!({"register":register, "pair":pair, "signed":signed, "identity":identity, "revoke":revoke,"claim":claim,"name":name})
    );
    Ok(())
}
