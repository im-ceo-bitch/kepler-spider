//! Spider Protocol v0.5.2 research implementation.
//! NOT production ready: deterministic BFT round research only; no live finality, VM or real USDT.
#![forbid(unsafe_code)]

#[cfg(feature = "full-node")]
pub mod address;
pub mod bft_phase2;
pub mod bft_proposal;
#[cfg(feature = "full-node")]
pub mod bft_reactor;
#[cfg(feature = "full-node")]
pub mod bft_roundbook;
pub mod bft_rounds;
#[cfg(feature = "full-node")]
pub mod bft_safe_signer;
#[cfg(feature = "full-node")]
pub mod bft_session;
#[cfg(feature = "full-node")]
pub mod bft_wire;
pub mod block;
pub mod codec;
pub mod consensus;
pub mod crypto;
pub mod finality_gate;
#[cfg(feature = "full-node")]
pub mod ledger;
#[cfg(feature = "full-node")]
pub mod node;
#[cfg(feature = "full-node")]
pub mod p2p;
#[cfg(feature = "full-node")]
pub mod rpc;
#[cfg(feature = "full-node")]
pub mod storage;
// Wire commitment only in the identity verifier; signing is server-only.
pub mod tx;

#[cfg(feature = "full-node")]
pub const SPD: &str = "SPD";
#[cfg(feature = "full-node")]
pub const TEST_DOLLAR: &str = "tUSD";
#[cfg(feature = "full-node")]
pub const SPD_DECIMALS: u8 = 9;
#[cfg(feature = "full-node")]
pub const TEST_DOLLAR_DECIMALS: u8 = 6;
#[cfg(feature = "full-node")]
pub const BASE_TRANSFER_GAS: u64 = 21_000;
pub const DEVNET_CHAIN_ID: &str = "spider-devnet-1";

#[cfg(feature = "full-node")]
pub mod bft_runtime;

// Block 3: certified-only devnet synchronization; no public peer discovery.
#[cfg(feature = "full-node")]
#[path = "block3/certified_sync.rs"]
pub mod certified_sync;

// Block 3: loopback-only read RPC for authenticated certified-devnet state.
#[cfg(feature = "full-node")]
#[path = "block3/certified_rpc.rs"]
pub mod certified_rpc;

// Block 3: local, explicitly unfinalized transaction intake for the BFT reactor.
#[cfg(feature = "full-node")]
#[path = "block3/tx_ingress.rs"]
pub mod tx_ingress;

// Identity Protocol 01–05: opt-in experimental network, no financial fees.
pub mod identity;

// Messenger Block 02: portable, pinned SpiderBFT light verifier.
pub mod light_node;
