//! The app's sync transport boundary (#242, ADR-023).
//!
//! The platform (e.g. `CloudKit`) moves opaque **blobs**; this module decides
//! what to send and what to apply. A blob is one envelope-version byte
//! followed by a sealed batch of signed events
//! ([`brega_sync::wire::seal_batch`]): the transport sees no entity kind,
//! device, Lamport, vault id, or payload.
//!
//! The transport keeps an append-only **feed** in first-push order and hands
//! back an opaque **cursor** (a position in that feed). A round is:
//!
//! 1. Pull every page after the stored cursor and [`apply_pulled`] each.
//!    Local edits are collected before remote events are ingested, in the
//!    same savepoint, so an edit made since the last sync can't be lost.
//! 2. [`outbound`] the pending events and push each blob in order, calling
//!    [`mark_pushed`] after each one is stored.
//!
//! Pending events are this device's own events above the pushed Lamport mark
//! (an outbox, so a failed push is offered again). A clone restore
//! (ADR-018 §3B) first relays the events it inherited, in log order, since
//! its source may never have pushed them; and it pushes nothing until it has
//! pulled the whole feed.

use brega_core::event::SignedEvent;
use brega_sync::wire::{self, DecodedBatch};

use super::{IngestSummary, collect_local_changes, ingest_batch, state};
use crate::Error;
use crate::event_log::{self, EventLog};
use crate::vault::OpenVault;

/// Envelope version byte that starts every blob.
const ENVELOPE_V1: u8 = 1;

/// `sync_state` key: the transport's cursor after the last applied page.
const KEY_CURSOR: &str = "transport_cursor";
/// `sync_state` key prefix: highest own Lamport stored by the transport, per
/// device id (a clone's new id starts at zero).
const KEY_PUSHED_PREFIX: &str = "transport_pushed:";
/// `sync_state` key: a clone's inherited events end at this rowid.
const KEY_RELAY_UNTIL: &str = "transport_relay_until";
/// `sync_state` key: inherited events relayed so far (by rowid).
const KEY_RELAY_PUSHED: &str = "transport_relay_pushed";

/// Events per blob, at most.
const MAX_BLOB_EVENTS: usize = wire::MAX_BATCH_EVENTS as usize;
/// A blob takes more events while its batch stays under this size.
const SOFT_BLOB_BYTES: usize = 512 * 1024;
/// Bytes of a batch header (magic, version, count).
const BATCH_HEADER_BYTES: usize = 17;
/// Events read from the log at a time while building blobs.
const READ_PAGE: usize = 64;

/// HKDF info prefix for blob ids.
const BLOB_ID_INFO: &[u8] = b"brega/v1/sync-blob-id";

/// How far the transport has stored this device's outbox. Pass a blob's
/// mark to [`mark_pushed`] once the transport has stored it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct PushMark {
    /// Inherited events relayed through this rowid (clones only).
    pub relay_rowid: u64,
    /// Own events stored through this Lamport.
    pub lamport: u64,
}

/// One blob to hand to the transport.
#[derive(Clone, Debug)]
pub struct OutboundBlob {
    /// Opaque id: a keyed hash of the events it carries, so pushing the same
    /// events again gives the same id.
    pub id: String,
    /// Envelope byte + sealed batch.
    pub data: Vec<u8>,
    /// The outbox position once this blob is stored.
    pub mark: PushMark,
}

/// Blobs to push, in order.
#[derive(Clone, Debug, Default)]
pub struct Outbound {
    /// Blobs in push order.
    pub blobs: Vec<OutboundBlob>,
    /// More events are pending after these (call again once they're pushed).
    pub more: bool,
}

/// The transport cursor stored by the last [`apply_pulled`], if any.
///
/// # Errors
/// [`Error::Sqlite`] on query failure.
pub fn cursor(vault: &OpenVault) -> Result<Option<Vec<u8>>, Error> {
    state::get_state(vault.connection(), KEY_CURSOR)
}

/// Apply a page of blobs pulled from the transport, then store `cursor`.
///
/// Local edits are collected first (in the same savepoint), so ingesting
/// can't overwrite an edit that wasn't collected yet (ADR-003 amendment).
/// When the page is the last (`more == false`), a clone's pending reconcile
/// is complete and it may push.
///
/// Fails closed: a blob that doesn't authenticate or decode fails the whole
/// page and the cursor stays put, so nothing is skipped.
///
/// # Errors
/// - [`Error::SyncFormatTooNew`] for a blob from a newer build.
/// - [`Error::SyncDataInvalid`] for a blob that doesn't open or decode.
/// - As [`ingest_batch`].
pub fn apply_pulled(
    vault: &OpenVault,
    blobs: &[Vec<u8>],
    cursor: &[u8],
    more: bool,
) -> Result<IngestSummary, Error> {
    let mut batch = DecodedBatch::default();
    for blob in blobs {
        let mut decoded = open_blob(vault, blob)?;
        batch.events.append(&mut decoded.events);
        batch.retained.append(&mut decoded.retained);
    }
    let conn = vault.connection();
    crate::repo::in_savepoint(conn, || {
        let summary = if has_new_events(vault, &batch)? {
            collect_local_changes(vault)?;
            ingest_batch(vault, &batch)?
        } else {
            IngestSummary::default()
        };
        state::set_state(conn, KEY_CURSOR, cursor)?;
        if !more && super::pending_reconcile(vault)? {
            super::clear_pending_reconcile(vault)?;
        }
        Ok(summary)
    })
}

/// Collect local changes (when `collect`) and return up to `max_blobs` blobs
/// of pending events, in the order they must be pushed.
///
/// Empty while a clone's reconcile is pending: it must pull the whole feed
/// first (ADR-018 §3B).
///
/// # Errors
/// - [`Error::SyncChangeTooLarge`] if one event can't fit in a blob.
/// - [`Error::Sqlite`] / [`Error::Crypto`] on the usual failure modes.
pub fn outbound(vault: &OpenVault, collect: bool, max_blobs: usize) -> Result<Outbound, Error> {
    if max_blobs == 0 || super::pending_reconcile(vault)? {
        return Ok(Outbound::default());
    }
    if collect {
        collect_local_changes(vault)?;
    }
    let conn = vault.connection();
    let base = pushed_mark(vault)?;
    let relay_until = state::get_cursor(conn, KEY_RELAY_UNTIL)?;
    let mut chunker = Chunker::new(vault, max_blobs);

    // Inherited events first (clones), then own events; read a page at a
    // time so a backlog of large events isn't loaded all at once.
    let mut relay_rowid = base.relay_rowid;
    while relay_rowid < relay_until {
        let rows = event_log::load_rowid_range(conn, relay_rowid, relay_until, READ_PAGE)?;
        let Some(&(last, _)) = rows.last() else {
            relay_rowid = relay_until;
            break;
        };
        for (rowid, e) in rows {
            let mark = PushMark {
                relay_rowid: rowid,
                lamport: base.lamport,
            };
            if !chunker.add(e, mark)? {
                return chunker.finish(true);
            }
        }
        relay_rowid = last;
    }
    let device = vault.local_device().device_id;
    let mut lamport = base.lamport;
    loop {
        let own = event_log::load_device_after(conn, &device, lamport, READ_PAGE)?;
        let Some(last) = own.last().map(|e| e.event.lamport) else {
            break;
        };
        for e in own {
            let mark = PushMark {
                relay_rowid,
                lamport: e.event.lamport,
            };
            if !chunker.add(e, mark)? {
                return chunker.finish(true);
            }
        }
        lamport = last;
    }
    chunker.finish(false)
}

/// Record that the transport stored a blob (pass its [`OutboundBlob::mark`]).
/// Marks only move forward.
///
/// # Errors
/// [`Error::InvalidState`] for a mark beyond anything offered;
/// [`Error::Sqlite`] on persistence failure.
pub fn mark_pushed(vault: &OpenVault, mark: PushMark) -> Result<(), Error> {
    let conn = vault.connection();
    let relay_until = state::get_cursor(conn, KEY_RELAY_UNTIL)?;
    let high = EventLog::new(vault).local_lamport_high()?;
    if mark.relay_rowid > relay_until || mark.lamport > high {
        return Err(Error::InvalidState("push mark beyond the outbox"));
    }
    let current = pushed_mark(vault)?;
    if mark.relay_rowid > current.relay_rowid {
        state::set_cursor(conn, KEY_RELAY_PUSHED, mark.relay_rowid)?;
    }
    if mark.lamport > current.lamport {
        state::set_cursor(conn, &pushed_key(vault), mark.lamport)?;
    }
    Ok(())
}

/// Forget the transport position and relay every event in the log before
/// this device's newer ones.
fn reset_for_clone(vault: &OpenVault) -> Result<(), Error> {
    let conn = vault.connection();
    state::delete_state(conn, KEY_CURSOR)?;
    state::set_cursor(conn, KEY_RELAY_UNTIL, event_log::max_rowid(conn)?)?;
    state::set_cursor(conn, KEY_RELAY_PUSHED, 0)
}

/// Start over against a feed that doesn't hold this vault's history.
///
/// Used after a clone restore (ADR-023 §5), or when the feed was lost or
/// replaced (its zone deleted or recreated, ADR-024). Forgets the cursor,
/// relays every event in the log in log order, and pulls the whole feed
/// before pushing again.
///
/// The device's own events are part of the relay, so its pushed mark moves
/// to its newest event and nothing is offered twice. Events other devices
/// also relay arrive twice; ingest ignores the copies.
///
/// # Errors
/// [`Error::Sqlite`] on persistence failure.
pub fn feed_reset(vault: &OpenVault) -> Result<(), Error> {
    let conn = vault.connection();
    crate::repo::in_savepoint(conn, || {
        reset_for_clone(vault)?;
        let high = EventLog::new(vault).local_lamport_high()?;
        state::set_cursor(conn, &pushed_key(vault), high)?;
        super::set_pending_reconcile(vault)
    })
}

fn pushed_key(vault: &OpenVault) -> String {
    format!(
        "{KEY_PUSHED_PREFIX}{}",
        hex(&vault.local_device().device_id)
    )
}

fn pushed_mark(vault: &OpenVault) -> Result<PushMark, Error> {
    let conn = vault.connection();
    Ok(PushMark {
        relay_rowid: state::get_cursor(conn, KEY_RELAY_PUSHED)?,
        lamport: state::get_cursor(conn, &pushed_key(vault))?,
    })
}

/// Whether `batch` holds anything not already in the log.
fn has_new_events(vault: &OpenVault, batch: &DecodedBatch) -> Result<bool, Error> {
    if !batch.retained.is_empty() {
        return Ok(true);
    }
    for e in &batch.events {
        if !event_log::event_exists(vault.connection(), e.event.id)? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Groups events into blobs (≤ [`MAX_BLOB_EVENTS`], ≤ [`SOFT_BLOB_BYTES`]
/// unless one event alone is larger), up to `max_blobs`.
struct Chunker<'a> {
    vault: &'a OpenVault,
    max_blobs: usize,
    blobs: Vec<OutboundBlob>,
    events: Vec<SignedEvent>,
    bytes: usize,
    mark: PushMark,
}

impl<'a> Chunker<'a> {
    const fn new(vault: &'a OpenVault, max_blobs: usize) -> Self {
        Self {
            vault,
            max_blobs,
            blobs: Vec::new(),
            events: Vec::new(),
            bytes: BATCH_HEADER_BYTES,
            mark: PushMark {
                relay_rowid: 0,
                lamport: 0,
            },
        }
    }

    /// Add the next event; `false` once `max_blobs` are full (the event is
    /// left for the next call).
    fn add(&mut self, event: SignedEvent, mark: PushMark) -> Result<bool, Error> {
        let size = encoded_size(&event)?;
        let full = self.events.len() == MAX_BLOB_EVENTS || self.bytes + size > SOFT_BLOB_BYTES;
        if !self.events.is_empty() && full {
            self.seal_current()?;
            if self.blobs.len() == self.max_blobs {
                return Ok(false);
            }
        }
        self.bytes += size;
        self.events.push(event);
        self.mark = mark;
        Ok(true)
    }

    fn seal_current(&mut self) -> Result<(), Error> {
        let events = std::mem::take(&mut self.events);
        self.blobs.push(seal(self.vault, &events, self.mark)?);
        self.bytes = BATCH_HEADER_BYTES;
        Ok(())
    }

    /// The sealed blobs; `more` when events were left over.
    fn finish(mut self, more: bool) -> Result<Outbound, Error> {
        if !self.events.is_empty() {
            self.seal_current()?;
        }
        Ok(Outbound {
            blobs: self.blobs,
            more,
        })
    }
}

/// Bytes one event adds to a batch (length prefix + frame).
fn encoded_size(event: &SignedEvent) -> Result<usize, Error> {
    let single =
        wire::encode_batch(std::slice::from_ref(event)).map_err(|_| Error::SyncChangeTooLarge)?;
    Ok(single.len() - BATCH_HEADER_BYTES)
}

fn seal(vault: &OpenVault, events: &[SignedEvent], mark: PushMark) -> Result<OutboundBlob, Error> {
    let batch = wire::encode_batch(events).map_err(|_| Error::SyncChangeTooLarge)?;
    if batch.len() > wire::MAX_BATCH_BYTES {
        return Err(Error::SyncChangeTooLarge);
    }
    let sealed = wire::seal_batch(vault.vault_key(), &vault.header().vault_id, &batch).map_err(
        |e| match e {
            brega_sync::Error::Crypto(c) => Error::Crypto(c),
            _ => Error::SyncChangeTooLarge,
        },
    )?;
    let mut data = Vec::with_capacity(1 + sealed.len());
    data.push(ENVELOPE_V1);
    data.extend_from_slice(&sealed);
    Ok(OutboundBlob {
        id: blob_id(vault, events)?,
        data,
        mark,
    })
}

/// A keyed hash of the blob's event ids: stable for the same events,
/// meaningless without the Vault Key.
fn blob_id(vault: &OpenVault, events: &[SignedEvent]) -> Result<String, Error> {
    let mut info = Vec::with_capacity(BLOB_ID_INFO.len() + events.len() * 16);
    info.extend_from_slice(BLOB_ID_INFO);
    for e in events {
        info.extend_from_slice(e.event.id.as_bytes());
    }
    let key = brega_crypto::kdf::hkdf_sha256_32(
        vault.vault_key().as_secret().expose_secret(),
        &[],
        &info,
    )?;
    Ok(hex(&key.expose_secret()[..16]))
}

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    bytes.iter().fold(String::new(), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    })
}

/// Open and decode one pulled blob.
fn open_blob(vault: &OpenVault, blob: &[u8]) -> Result<DecodedBatch, Error> {
    let (&version, sealed) = blob.split_first().ok_or(Error::SyncDataInvalid)?;
    if version > ENVELOPE_V1 {
        return Err(Error::SyncFormatTooNew);
    }
    if version != ENVELOPE_V1 {
        return Err(Error::SyncDataInvalid);
    }
    let batch = wire::open_batch(vault.vault_key(), &vault.header().vault_id, sealed)
        .map_err(|_| Error::SyncDataInvalid)?;
    if batch.len() > BATCH_HEADER_BYTES
        && batch.starts_with(wire::BATCH_MAGIC)
        && batch[wire::BATCH_MAGIC.len()] > wire::WIRE_VERSION
    {
        return Err(Error::SyncFormatTooNew);
    }
    wire::decode_authenticated_batch_tolerant(&batch).map_err(|_| Error::SyncDataInvalid)
}
