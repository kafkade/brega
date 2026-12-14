//! The app's sync transport boundary (#242, ADR-023): the app's transport
//! (`CloudKit` later, a fake in tests) moves opaque blobs; the core decides
//! what to push and what to apply.
//!
//! A round: pull every page after [`Workspace::sync_cursor`] and apply each
//! with [`Workspace::sync_apply_pulled`]; then push each blob from
//! [`Workspace::sync_outbound`] in order, calling
//! [`Workspace::sync_mark_pushed`] after the transport stores it.

use brega_storage::sync::transport::{self, PushMark};

use crate::BregaError;
use crate::types::BregaSyncIngestSummary;
use crate::workspace::Workspace;

/// How far the transport has stored this device's outbox.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BregaSyncPushMark {
    /// Inherited events relayed through this position (restored copies).
    pub relay_rowid: u64,
    /// Own events stored through this Lamport.
    pub lamport: u64,
}

/// One opaque blob to push. `id` and `data` go to the transport; `mark`
/// goes back to [`Workspace::sync_mark_pushed`] once it's stored.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaSyncBlob {
    /// Opaque, stable id (the same events give the same id).
    pub id: String,
    /// Encrypted bytes: no plaintext or metadata.
    pub data: Vec<u8>,
    /// Outbox position once this blob is stored.
    pub mark: BregaSyncPushMark,
}

/// Blobs to push, in order.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaSyncOutbound {
    /// Push these in order, one at a time.
    pub blobs: Vec<BregaSyncBlob>,
    /// More are pending: call again (with `collect: false`) after pushing.
    pub more: bool,
}

impl From<PushMark> for BregaSyncPushMark {
    fn from(m: PushMark) -> Self {
        Self {
            relay_rowid: m.relay_rowid,
            lamport: m.lamport,
        }
    }
}

fn summary(s: brega_storage::sync::IngestSummary) -> BregaSyncIngestSummary {
    BregaSyncIngestSummary {
        applied: u32::try_from(s.applied).unwrap_or(u32::MAX),
        conflicts: u32::try_from(s.conflicts).unwrap_or(u32::MAX),
        retained: u32::try_from(s.retained).unwrap_or(u32::MAX),
    }
}

#[allow(clippy::needless_pass_by_value, clippy::missing_errors_doc)]
#[uniffi::export]
impl Workspace {
    /// The transport cursor after the last applied page (`None` before the
    /// first pull).
    pub fn sync_cursor(&self) -> Result<Option<Vec<u8>>, BregaError> {
        self.with_open_vault(|v| transport::cursor(v).map_err(Into::into))
    }

    /// Apply a pulled page and store `cursor`. Local edits are captured
    /// first, so applying can't overwrite them. Fails without moving the
    /// cursor if any blob doesn't verify (nothing is skipped).
    pub fn sync_apply_pulled(
        &self,
        blobs: Vec<Vec<u8>>,
        cursor: Vec<u8>,
        more: bool,
    ) -> Result<BregaSyncIngestSummary, BregaError> {
        self.with_open_vault(|v| {
            transport::apply_pulled(v, &blobs, &cursor, more)
                .map(summary)
                .map_err(Into::into)
        })
    }

    /// Up to `max_blobs` blobs of pending changes, collecting local edits
    /// first when `collect`. Empty until a restored copy has pulled the
    /// whole feed once.
    pub fn sync_outbound(
        &self,
        collect: bool,
        max_blobs: u32,
    ) -> Result<BregaSyncOutbound, BregaError> {
        self.with_open_vault(|v| {
            let out = transport::outbound(v, collect, max_blobs as usize)?;
            Ok(BregaSyncOutbound {
                more: out.more,
                blobs: out
                    .blobs
                    .into_iter()
                    .map(|b| BregaSyncBlob {
                        id: b.id,
                        data: b.data,
                        mark: b.mark.into(),
                    })
                    .collect(),
            })
        })
    }

    /// Start over against a feed that doesn't hold this vault's history (it
    /// was deleted or recreated, or this device just claimed an empty one):
    /// forget the cursor, relay every event, and push nothing until the
    /// whole feed has been pulled once (ADR-024).
    pub fn sync_feed_reset(&self) -> Result<(), BregaError> {
        self.with_open_vault(|v| transport::feed_reset(v).map_err(Into::into))
    }

    /// Record that the transport stored a blob (pass its `mark`).
    pub fn sync_mark_pushed(&self, mark: BregaSyncPushMark) -> Result<(), BregaError> {
        self.with_open_vault(|v| {
            transport::mark_pushed(
                v,
                PushMark {
                    relay_rowid: mark.relay_rowid,
                    lamport: mark.lamport,
                },
            )
            .map_err(Into::into)
        })
    }
}
