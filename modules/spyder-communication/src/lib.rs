//! Communication foundation, not yet an enabled Wallet backend.
pub mod binding;
pub mod storage;
pub mod wire;
pub mod ffi;
#[cfg(feature = "transport")]
pub mod transport;
#[cfg(feature = "transport")]
pub mod direct_network;
#[cfg(feature = "transport")]
pub mod relay_node;
#[cfg(feature = "signal-lab")]
pub mod signal_lab;

pub mod messaging;

#[cfg(feature = "transport")]
pub mod messaging_transport;

pub mod mailbox;
#[cfg(feature = "transport")]
pub mod mailbox_transport;

pub mod media;

pub mod device_sync;

pub mod groups;

#[cfg(feature="transport")]
pub mod media_transport;

pub mod calls;

#[cfg(feature="transport")]
pub mod runtime;

#[cfg(feature="signal-lab")]
pub mod signal_durable;

#[cfg(all(feature="transport",feature="signal-lab"))]
pub mod native_host;

pub mod prekey;

#[cfg(all(feature="transport",feature="signal-lab"))]
mod call_host;

// Compile the same stateless Light Node verifier into the Apple communication archive.
#[path = "../../spyder-light-node/ffi/src/lib.rs"]
pub mod account_light_ffi;
