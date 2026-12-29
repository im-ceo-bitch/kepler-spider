//! Durable device continuity for the single-device journal. These records
//! constrain new, independently verified bindings. They cannot authorize a
//! connection or refresh a proof on their own.
use super::{hash, load, Messenger, Scope, VerifiedBinding, R};
use crate::{binding::Binding, storage::Store};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

const TRUST: &str = "im-continuity-v1";
const OWNER: &str = "owner";

#[derive(Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct Owner {
    binding: String,
    transport: String,
}

// Validity times and signatures change on renewal. Key material, enrollment,
// suite and network must remain identical until a separate recovery is approved.
fn fingerprint(b: &Binding) -> String {
    hash(&[
        b"spyder-verified-endpoint-v1",
        b.chain_id.as_bytes(),
        b.genesis_hash.as_bytes(),
        b.identity_id.as_bytes(),
        b.device_key.as_bytes(),
        b.signal_identity.as_bytes(),
        b.transport_public_key.as_bytes(),
        b.suite.as_bytes(),
    ])
}

fn owner(b: &Binding) -> Owner {
    Owner {
        binding: fingerprint(b),
        transport: b.transport_public_key.clone(),
    }
}

fn verify_or_record_peer(
    store: &mut Store,
    subject: &Binding,
    check_legacy: impl FnOnce(&Store) -> R<()>,
) -> R<()> {
    // Separate hashed indexes keep public identities out of plaintext row IDs.
    let forward = hash(&[b"peer-identity", subject.identity_id.as_bytes()]);
    let reverse = hash(&[b"peer-transport", subject.transport_public_key.as_bytes()]);
    let expected = fingerprint(subject);
    match (store.get(TRUST, &forward)?, store.get(TRUST, &reverse)?) {
        (Some(a), Some(b))
            if a.as_slice() == expected.as_bytes() && b.as_slice() == expected.as_bytes() =>
        {
            Ok(())
        }
        (None, None) => {
            // Upgrades may have Signal pins, allocations or a pending return
            // route from before this index existed. Never replace that history.
            check_legacy(store)?;
            store.put_batch(&[
                (TRUST, &forward, expected.as_bytes()),
                (TRUST, &reverse, expected.as_bytes()),
            ])
        }
        _ => Err("device continuity mismatch; explicit recovery required".into()),
    }
}

impl Messenger {
    /// Called before a native host accepts even a local-only command. An
    /// existing journal cannot be silently reopened with a different key.
    pub(crate) fn check_journal(&self, transport: &str) -> R<()> {
        match load::<Owner>(&self.store, TRUST, OWNER)? {
            Some(pin) if pin.transport == transport => Ok(()),
            Some(_) => Err("journal transport changed".into()),
            None => self.store.check_legacy_journal(TRUST),
        }
    }

    pub(crate) fn verify_owner(&mut self, local: &VerifiedBinding) -> R<()> {
        let expected = owner(local.binding());
        match load::<Owner>(&self.store, TRUST, OWNER)? {
            Some(old) if old == expected => Ok(()),
            Some(_) => Err("journal owner changed".into()),
            None => {
                self.store.check_legacy_journal(TRUST)?;
                let value = Zeroizing::new(super::encode(&expected)?);
                self.store.put_batch(&[(TRUST, OWNER, &value)])
            }
        }
    }

    pub(crate) fn verify_contact(
        &mut self,
        local: &VerifiedBinding,
        peer: &VerifiedBinding,
        now: u64,
    ) -> R<()> {
        let scope = Scope::verified(local, peer, now)?;
        let (a, b) = (local.binding(), peer.binding());
        if a.device_key == b.device_key
            || a.signal_identity == b.signal_identity
            || a.transport_public_key == b.transport_public_key
        {
            return Err("contact shares local device keys".into());
        }
        verify_or_record_peer(&mut self.store, b, |store| {
            #[cfg(feature = "signal-lab")]
            {
                super::requests::check_previous_route(store, &scope.local, b)?;
                let tx = super::RatchetTxn::new(store, scope.local);
                crate::signal_durable::DurableSignal::check_previous_pin(&tx, peer)?;
            }
            #[cfg(not(feature = "signal-lab"))]
            let _ = (scope, store);
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn subject(id: &str, transport: &str) -> Binding {
        // Synthetic record fields for the storage boundary only. No proof
        // verification or authorization bypass in Runtime.
        Binding {
            chain_id: "fixture".into(),
            genesis_hash: "root".into(),
            identity_id: id.into(),
            device_key: "device".into(),
            transport_public_key: transport.into(),
            signal_identity: "signal".into(),
            issued_ms: 1,
            expires_ms: 5,
            suite: "suite".into(),
        }
    }

    #[test]
    fn continuity_index_rejects_aliases_and_incomplete_records() {
        let mut s = Store::open(Path::new(":memory:"), Zeroizing::new([8; 32])).unwrap();
        let mut b = subject("a", "t");
        assert!(verify_or_record_peer(&mut s, &b, |_| Err("legacy mismatch".into())).is_err());
        verify_or_record_peer(&mut s, &b, |_| Ok(())).unwrap();
        b.issued_ms += 1;
        b.expires_ms += 1;
        verify_or_record_peer(&mut s, &b, |_| panic!("renewal cannot reset trust")).unwrap();
        for changed in [
            subject("other", "t"),
            subject("a", "changed"),
            Binding {
                device_key: "other".into(),
                ..b.clone()
            },
            Binding {
                signal_identity: "other".into(),
                ..b.clone()
            },
            Binding {
                genesis_hash: "other".into(),
                ..b.clone()
            },
        ] {
            assert!(verify_or_record_peer(&mut s, &changed, |_| Ok(())).is_err());
        }
        let partial = hash(&[b"peer-identity", b"incomplete"]);
        s.put_batch(&[(TRUST, &partial, b"partial")]).unwrap();
        assert!(verify_or_record_peer(&mut s, &subject("incomplete", "new"), |_| Ok(())).is_err());
        verify_or_record_peer(&mut s, &b, |_| unreachable!()).unwrap();
        assert!(
            Messenger::new(s).check_journal("t").is_err(),
            "orphaned trust rows"
        );
    }

    #[test]
    fn legacy_journal_requires_original_storage_key_before_first_pin() {
        let path =
            std::env::temp_dir().join(format!("spyder-legacy-{}.db", super::super::id().unwrap()));
        let mut s = Store::open(&path, Zeroizing::new([1; 32])).unwrap();
        s.put_batch(&[("im-v1", "old-message", b"existing record")])
            .unwrap();
        drop(s);
        let wrong = Messenger::new(Store::open(&path, Zeroizing::new([2; 32])).unwrap());
        assert!(wrong.check_journal("local").is_err());
        drop(wrong);
        let old = Messenger::new(Store::open(&path, Zeroizing::new([1; 32])).unwrap());
        old.check_journal("local").unwrap();
        assert_eq!(
            old.store
                .get("im-v1", "old-message")
                .unwrap()
                .unwrap()
                .as_slice(),
            b"existing record"
        );
        drop(old);
        std::fs::remove_file(path).unwrap();
    }
}
