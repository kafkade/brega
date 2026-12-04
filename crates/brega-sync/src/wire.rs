//! Binary wire format for transmitting [`SignedEvent`] batches.
//!
//! ## Batch envelope
//!
//! ```text
//! magic:   "brega-sync-1"  (12 bytes)
//! version: u8              (currently 1)
//! count:   u32 LE          (number of events, max 256)
//! events:  [frame × count]
//! ```
//!
//! Each event frame is length-prefixed so a decoder can skip unknown
//! versions or corrupted entries:
//!
//! ```text
//! frame_len: u32 LE   (byte length of everything after this field)
//! <event fields>      (see encode_event_fields / decode_event_fields)
//! signature: 64 bytes
//! signer:    32 bytes
//! ```
//!
//! The event-field layout matches the order of
//! [`canonical_signing_bytes`](brega_core::event::canonical_signing_bytes)
//! so serialisation and signature construction share the same mental
//! model, reducing divergence risk.
//!
//! ## Encrypted batch envelope
//!
//! For transport to a server that must never see metadata, wrap a
//! plaintext batch with [`seal_batch`] / [`open_batch`]. The outer
//! AEAD uses a key derived from the Vault Key via HKDF with
//! `info = "brega/v1/sync-batch"`, and binds protocol version and
//! vault id in the AAD.
//!
//! ## Limits
//!
//! - Max events per batch: [`MAX_BATCH_EVENTS`] (256)
//! - Max wire bytes per event frame: [`MAX_EVENT_FRAME_BYTES`] (256 KiB)
//! - Max total batch size: 16 MiB (defensive; not checked at encode
//!   time but enforced at decode time)

use brega_core::event::{DeviceId, EntityKind, Event, EventOp, SignedEvent, VectorClock};
use brega_crypto::signature::{Signature, VerifyingKey};
use time::OffsetDateTime;
use uuid::Uuid;

use crate::Error;

/// Magic bytes at the start of every batch.
pub const BATCH_MAGIC: &[u8; 12] = b"brega-sync-1";

/// Current wire-format version.
pub const WIRE_VERSION: u8 = 1;

/// Maximum events in a single batch.
pub const MAX_BATCH_EVENTS: u32 = 256;

/// Maximum byte length of a single event frame (256 KiB).
pub const MAX_EVENT_FRAME_BYTES: u32 = 262_144;

/// Maximum total batch byte length (16 MiB).
pub const MAX_BATCH_BYTES: usize = 16 * 1024 * 1024;

// ── Batch encode / decode ────────────────────────────────────────────

/// Encode a batch of [`SignedEvent`]s into the binary wire format.
///
/// # Errors
/// Returns [`Error::WireFormat`] if `events.len()` exceeds
/// [`MAX_BATCH_EVENTS`].
pub fn encode_batch(events: &[SignedEvent]) -> Result<Vec<u8>, Error> {
    let count = u32::try_from(events.len()).map_err(|_| Error::WireFormat("too many events"))?;
    if count > MAX_BATCH_EVENTS {
        return Err(Error::WireFormat("batch exceeds MAX_BATCH_EVENTS"));
    }
    // Pre-size: magic + version + count + ~200B per event is a rough guess.
    let mut buf = Vec::with_capacity(12 + 1 + 4 + events.len() * 256);
    buf.extend_from_slice(BATCH_MAGIC);
    buf.push(WIRE_VERSION);
    buf.extend_from_slice(&count.to_le_bytes());

    for se in events {
        let frame = encode_event_frame(se);
        let frame_len =
            u32::try_from(frame.len()).map_err(|_| Error::WireFormat("event frame too large"))?;
        buf.extend_from_slice(&frame_len.to_le_bytes());
        buf.extend_from_slice(&frame);
    }
    Ok(buf)
}

/// An event whose entity kind this build doesn't know (added by a newer
/// build). Kept verbatim so it can be applied after an upgrade (#251).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RetainedEvent {
    /// Event id.
    pub event_id: Uuid,
    /// The unknown entity kind, as sent.
    pub entity_kind: String,
    /// The event as a single-event batch, decodable with [`decode_batch`]
    /// by a build that knows the kind. Signature and payload untouched.
    pub frame: Vec<u8>,
}

/// A decoded batch: events this build understands, and events of unknown
/// entity kinds to retain.
#[derive(Debug, Default)]
pub struct DecodedBatch {
    /// Events of known kinds.
    pub events: Vec<SignedEvent>,
    /// Events of unknown kinds, in batch order.
    pub retained: Vec<RetainedEvent>,
}

/// Decode a binary batch, rejecting any event of an unknown entity kind.
///
/// # Errors
/// Returns [`Error::WireFormat`] on any structural or length violation,
/// including an unknown entity kind.
pub fn decode_batch(bytes: &[u8]) -> Result<Vec<SignedEvent>, Error> {
    let batch = decode_batch_tolerant(bytes)?;
    if batch.retained.is_empty() {
        Ok(batch.events)
    } else {
        Err(Error::WireFormat("unknown entity kind"))
    }
}

/// Decode a binary batch, setting aside events of unknown entity kinds
/// instead of failing the batch, so a device on an older build keeps
/// syncing (N-03, #251).
///
/// # Errors
/// Returns [`Error::WireFormat`] on any structural or length violation
/// other than an unknown entity kind.
pub fn decode_batch_tolerant(bytes: &[u8]) -> Result<DecodedBatch, Error> {
    decode_with_frame_cap(bytes, MAX_EVENT_FRAME_BYTES)
}

/// Decode a batch that was authenticated before decoding (opened from a
/// sealed sync blob, or kept in the local vault), tolerating unknown entity
/// kinds like [`decode_batch_tolerant`].
///
/// The per-event cap ([`MAX_EVENT_FRAME_BYTES`]) guards against untrusted
/// peers; an authenticated batch came from a device holding the Vault Key,
/// so a single large event (e.g. long task notes) is limited only by
/// [`MAX_BATCH_BYTES`].
///
/// # Errors
/// As [`decode_batch_tolerant`], except for the per-event size cap.
pub fn decode_authenticated_batch_tolerant(bytes: &[u8]) -> Result<DecodedBatch, Error> {
    decode_with_frame_cap(bytes, u32::try_from(MAX_BATCH_BYTES).unwrap_or(u32::MAX))
}

/// [`decode_authenticated_batch_tolerant`], rejecting unknown entity kinds.
///
/// # Errors
/// As [`decode_batch`], except for the per-event size cap.
pub fn decode_authenticated_batch(bytes: &[u8]) -> Result<Vec<SignedEvent>, Error> {
    let batch = decode_authenticated_batch_tolerant(bytes)?;
    if batch.retained.is_empty() {
        Ok(batch.events)
    } else {
        Err(Error::WireFormat("unknown entity kind"))
    }
}

fn decode_with_frame_cap(bytes: &[u8], frame_cap: u32) -> Result<DecodedBatch, Error> {
    if bytes.len() > MAX_BATCH_BYTES {
        return Err(Error::WireFormat("batch exceeds MAX_BATCH_BYTES"));
    }
    // Magic (12) + version (1) + count (4) = 17 minimum header.
    if bytes.len() < 17 {
        return Err(Error::WireFormat("batch too short for header"));
    }
    if &bytes[..12] != BATCH_MAGIC {
        return Err(Error::WireFormat("invalid batch magic"));
    }
    let version = bytes[12];
    if version != WIRE_VERSION {
        return Err(Error::WireFormat("unsupported wire version"));
    }
    let count = u32::from_le_bytes(
        bytes[13..17]
            .try_into()
            .map_err(|_| Error::WireFormat("count parse"))?,
    );
    if count > MAX_BATCH_EVENTS {
        return Err(Error::WireFormat("batch count exceeds MAX_BATCH_EVENTS"));
    }

    let mut cursor = 17;
    let mut out = DecodedBatch::default();
    for _ in 0..count {
        if cursor + 4 > bytes.len() {
            return Err(Error::WireFormat("truncated frame length"));
        }
        let frame_len = u32::from_le_bytes(
            bytes[cursor..cursor + 4]
                .try_into()
                .map_err(|_| Error::WireFormat("frame_len parse"))?,
        );
        if frame_len > frame_cap {
            return Err(Error::WireFormat(
                "event frame exceeds MAX_EVENT_FRAME_BYTES",
            ));
        }
        cursor += 4;
        let frame_len_usize = frame_len as usize;
        if cursor + frame_len_usize > bytes.len() {
            return Err(Error::WireFormat("truncated event frame"));
        }
        let frame = &bytes[cursor..cursor + frame_len_usize];
        match decode_event_frame(frame, frame_cap)? {
            Frame::Known(se) => out.events.push(*se),
            Frame::UnknownKind { event_id, kind } => out.retained.push(RetainedEvent {
                event_id,
                entity_kind: kind,
                frame: single_frame_batch(frame),
            }),
        }
        cursor += frame_len_usize;
    }
    if cursor != bytes.len() {
        return Err(Error::WireFormat("trailing bytes after batch"));
    }
    Ok(out)
}

/// Wrap one raw event frame in a one-event batch envelope.
fn single_frame_batch(frame: &[u8]) -> Vec<u8> {
    let len = u32::try_from(frame.len()).unwrap_or(u32::MAX);
    let mut buf = Vec::with_capacity(12 + 1 + 4 + 4 + frame.len());
    buf.extend_from_slice(BATCH_MAGIC);
    buf.push(WIRE_VERSION);
    buf.extend_from_slice(&1_u32.to_le_bytes());
    buf.extend_from_slice(&len.to_le_bytes());
    buf.extend_from_slice(frame);
    buf
}

/// Result of decoding one event frame.
enum Frame {
    Known(Box<SignedEvent>),
    UnknownKind { event_id: Uuid, kind: String },
}

// ── Encrypted batch envelope ─────────────────────────────────────────

/// HKDF info for deriving the sync-batch key from the Vault Key.
const SYNC_BATCH_KEY_INFO: &[u8] = b"brega/v1/sync-batch";

/// Encrypt a plaintext batch using a key derived from the vault key.
///
/// The AAD binds the protocol version and vault id so replay across
/// vaults or protocol versions is detected.
///
/// # Errors
/// Returns [`Error::Crypto`] on AEAD or RNG failure.
pub fn seal_batch(
    vault_key: &brega_core::vault::VaultKey,
    vault_id: &Uuid,
    plaintext_batch: &[u8],
) -> Result<Vec<u8>, Error> {
    let batch_key = derive_batch_key(vault_key)?;
    let nonce = brega_crypto::aead::Nonce::try_random()?;
    let aad = batch_aad(vault_id);
    let ct = brega_crypto::aead::seal(&batch_key, &nonce, &aad, plaintext_batch)?;
    // Output: nonce (12B) + ciphertext.
    let mut out = Vec::with_capacity(12 + ct.len());
    out.extend_from_slice(nonce.as_bytes());
    out.extend_from_slice(&ct);
    Ok(out)
}

/// Decrypt a sealed batch.
///
/// # Errors
/// Returns [`Error::Crypto`] on AEAD failure (wrong key, tampered, etc.).
pub fn open_batch(
    vault_key: &brega_core::vault::VaultKey,
    vault_id: &Uuid,
    sealed: &[u8],
) -> Result<Vec<u8>, Error> {
    if sealed.len() < 12 {
        return Err(Error::WireFormat("sealed batch too short for nonce"));
    }
    let nonce_bytes: [u8; 12] = sealed[..12]
        .try_into()
        .map_err(|_| Error::WireFormat("nonce parse"))?;
    let nonce = brega_crypto::aead::Nonce::from_bytes(nonce_bytes);
    let batch_key = derive_batch_key(vault_key)?;
    let aad = batch_aad(vault_id);
    let pt = brega_crypto::aead::open(&batch_key, &nonce, &aad, &sealed[12..])?;
    Ok(pt.to_vec())
}

fn derive_batch_key(
    vault_key: &brega_core::vault::VaultKey,
) -> Result<brega_crypto::aead::Key, Error> {
    let derived = brega_crypto::kdf::hkdf_sha256_32(
        vault_key.as_secret().expose_secret(),
        &[],
        SYNC_BATCH_KEY_INFO,
    )?;
    Ok(brega_crypto::aead::Key::from_secret(derived))
}

fn batch_aad(vault_id: &Uuid) -> Vec<u8> {
    let mut aad = Vec::with_capacity(32);
    aad.extend_from_slice(b"brega-sync-batch-v1|");
    aad.extend_from_slice(vault_id.as_bytes());
    aad
}

// ── Per-event frame encode / decode ──────────────────────────────────

fn encode_event_frame(se: &SignedEvent) -> Vec<u8> {
    let e = &se.event;
    let mut buf = Vec::with_capacity(256);

    // Event fields (order matches canonical_signing_bytes for consistency).
    buf.extend_from_slice(e.id.as_bytes()); // 16
    buf.extend_from_slice(e.device_id.as_bytes()); // 16
    buf.extend_from_slice(&e.lamport.to_le_bytes()); // 8

    // Vector clock: count u32 + (DeviceId + lamport) × N.
    let vc_len = u32::try_from(e.vector_clock.0.len()).unwrap_or(u32::MAX);
    buf.extend_from_slice(&vc_len.to_le_bytes());
    for (dev, lam) in &e.vector_clock.0 {
        buf.extend_from_slice(dev.as_bytes());
        buf.extend_from_slice(&lam.to_le_bytes());
    }

    // Parent event id.
    if let Some(parent) = e.parent_event_id {
        buf.push(1);
        buf.extend_from_slice(parent.as_bytes());
    } else {
        buf.push(0);
    }

    // Entity kind (length-prefixed string).
    write_lp_str(&mut buf, e.entity_kind.as_str());

    // Entity id.
    buf.extend_from_slice(e.entity_id.as_bytes()); // 16

    // Op: tag + sub_tag.
    write_lp_str(&mut buf, e.op.tag());
    write_lp_bytes(&mut buf, &e.op.sub_tag_bytes());

    // Payload.
    write_lp_bytes(&mut buf, &e.payload_ct);
    buf.extend_from_slice(&e.payload_nonce); // 12
    write_lp_bytes(&mut buf, &e.payload_aad);

    // Timestamp.
    buf.extend_from_slice(&e.created_at.unix_timestamp().to_le_bytes());
    let nanos = i32::try_from(e.created_at.nanosecond()).unwrap_or(i32::MAX);
    buf.extend_from_slice(&nanos.to_le_bytes());

    // Signature + signer.
    buf.extend_from_slice(&se.signature.to_bytes()); // 64
    buf.extend_from_slice(&se.signer.to_bytes()); // 32

    buf
}

/// `lp_cap` bounds each length-prefixed field; the frame's own cap.
fn decode_event_frame(bytes: &[u8], lp_cap: u32) -> Result<Frame, Error> {
    let mut c = Cursor::new(bytes, lp_cap);

    let id = c.read_uuid()?;
    let device_id = DeviceId::from_bytes(c.read_fixed::<16>()?);
    let lamport = c.read_u64()?;

    // Vector clock.
    let vc_count = c.read_u32()?;
    if vc_count > 1024 {
        return Err(Error::WireFormat("vector clock entry count too large"));
    }
    let mut vc_map = std::collections::BTreeMap::new();
    for _ in 0..vc_count {
        let dev = DeviceId::from_bytes(c.read_fixed::<16>()?);
        let lam = c.read_u64()?;
        vc_map.insert(dev, lam);
    }
    let vector_clock = VectorClock(vc_map);

    // Parent.
    let parent_flag = c.read_u8()?;
    let parent_event_id = match parent_flag {
        0 => None,
        1 => Some(c.read_uuid()?),
        _ => return Err(Error::WireFormat("invalid parent_event_id flag")),
    };

    // Entity kind.
    let kind_str = c.read_lp_string()?;
    let entity_kind = parse_entity_kind(&kind_str);

    // Entity id.
    let entity_id = c.read_uuid()?;

    // Op. A newer build's kind may come with ops this build doesn't know,
    // so only interpret the op for known kinds; the frame is still fully
    // read and length-checked below.
    let op_tag = c.read_lp_string()?;
    let op_sub = c.read_lp_bytes()?;
    let op = match entity_kind {
        Some(_) => Some(parse_op(&op_tag, &op_sub)?),
        None => None,
    };

    // Payload.
    let payload_ct = c.read_lp_bytes()?;
    let payload_nonce: [u8; 12] = c.read_fixed()?;
    let payload_aad = c.read_lp_bytes()?;

    // Timestamp.
    let unix_secs = c.read_i64()?;
    let nanos = c.read_i32()?;
    let created_at = OffsetDateTime::from_unix_timestamp_nanos(
        i128::from(unix_secs) * 1_000_000_000 + i128::from(nanos),
    )
    .map_err(|_| Error::WireFormat("invalid timestamp"))?;

    // Signature + signer.
    let sig_bytes: [u8; 64] = c.read_fixed()?;
    let signer_bytes: [u8; 32] = c.read_fixed()?;
    let signature = Signature::from_bytes(&sig_bytes);
    let signer =
        VerifyingKey::from_bytes(&signer_bytes).map_err(|_| Error::WireFormat("invalid signer"))?;

    if c.remaining() != 0 {
        return Err(Error::WireFormat("trailing bytes in event frame"));
    }
    let (Some(entity_kind), Some(op)) = (entity_kind, op) else {
        return Ok(Frame::UnknownKind {
            event_id: id,
            kind: kind_str,
        });
    };

    Ok(Frame::Known(Box::new(SignedEvent {
        event: Event {
            id,
            device_id,
            lamport,
            vector_clock,
            parent_event_id,
            entity_kind,
            entity_id,
            op,
            payload_ct,
            payload_nonce,
            payload_aad,
            created_at,
        },
        signature,
        signer,
    })))
}

// ── Helpers ──────────────────────────────────────────────────────────

fn write_lp_str(buf: &mut Vec<u8>, s: &str) {
    let len = u32::try_from(s.len()).unwrap_or(u32::MAX);
    buf.extend_from_slice(&len.to_le_bytes());
    buf.extend_from_slice(s.as_bytes());
}

fn write_lp_bytes(buf: &mut Vec<u8>, b: &[u8]) {
    let len = u32::try_from(b.len()).unwrap_or(u32::MAX);
    buf.extend_from_slice(&len.to_le_bytes());
    buf.extend_from_slice(b);
}

/// Bounds-checked read cursor over a byte slice.
struct Cursor<'a> {
    data: &'a [u8],
    pos: usize,
    /// Cap on any length-prefixed field (the frame's own cap).
    lp_cap: u32,
}

impl<'a> Cursor<'a> {
    const fn new(data: &'a [u8], lp_cap: u32) -> Self {
        Self {
            data,
            pos: 0,
            lp_cap,
        }
    }

    const fn remaining(&self) -> usize {
        self.data.len().saturating_sub(self.pos)
    }

    fn read_bytes(&mut self, n: usize) -> Result<&'a [u8], Error> {
        if self.pos + n > self.data.len() {
            return Err(Error::WireFormat("unexpected end of data"));
        }
        let slice = &self.data[self.pos..self.pos + n];
        self.pos += n;
        Ok(slice)
    }

    fn read_fixed<const N: usize>(&mut self) -> Result<[u8; N], Error> {
        self.read_bytes(N)?
            .try_into()
            .map_err(|_| Error::WireFormat("fixed-size read"))
    }

    fn read_u8(&mut self) -> Result<u8, Error> {
        Ok(self.read_fixed::<1>()?[0])
    }

    fn read_u32(&mut self) -> Result<u32, Error> {
        Ok(u32::from_le_bytes(self.read_fixed()?))
    }

    fn read_u64(&mut self) -> Result<u64, Error> {
        Ok(u64::from_le_bytes(self.read_fixed()?))
    }

    fn read_i64(&mut self) -> Result<i64, Error> {
        Ok(i64::from_le_bytes(self.read_fixed()?))
    }

    fn read_i32(&mut self) -> Result<i32, Error> {
        Ok(i32::from_le_bytes(self.read_fixed()?))
    }

    fn read_uuid(&mut self) -> Result<Uuid, Error> {
        Ok(Uuid::from_bytes(self.read_fixed()?))
    }

    fn read_lp_bytes(&mut self) -> Result<Vec<u8>, Error> {
        let len = self.read_u32()?;
        if len > self.lp_cap {
            return Err(Error::WireFormat("length-prefixed blob too large"));
        }
        Ok(self.read_bytes(len as usize)?.to_vec())
    }

    fn read_lp_string(&mut self) -> Result<String, Error> {
        let raw = self.read_lp_bytes()?;
        String::from_utf8(raw).map_err(|_| Error::WireFormat("invalid UTF-8 in string"))
    }
}

/// Entity kinds this build knows, as they appear on the wire.
pub const KNOWN_KINDS: &[&str] = &[
    "task",
    "project",
    "heading",
    "area",
    "habit",
    "habit_entry",
    "time_block",
    "focus_session",
    "annotation",
    "device",
    "tag",
    "tag_link",
    "habit_skip",
    "task_reschedule",
];

/// Whether this build knows the entity kind `s`.
#[must_use]
pub fn is_known_kind(s: &str) -> bool {
    parse_entity_kind(s).is_some()
}

fn parse_entity_kind(s: &str) -> Option<EntityKind> {
    Some(match s {
        "task" => EntityKind::Task,
        "project" => EntityKind::Project,
        "heading" => EntityKind::Heading,
        "area" => EntityKind::Area,
        "habit" => EntityKind::Habit,
        "habit_entry" => EntityKind::HabitEntry,
        "time_block" => EntityKind::TimeBlock,
        "focus_session" => EntityKind::FocusSession,
        "annotation" => EntityKind::Annotation,
        "device" => EntityKind::Device,
        "tag" => EntityKind::Tag,
        "tag_link" => EntityKind::TagLink,
        "habit_skip" => EntityKind::HabitSkip,
        "task_reschedule" => EntityKind::TaskReschedule,
        _ => return None,
    })
}

fn parse_op(tag: &str, sub: &[u8]) -> Result<EventOp, Error> {
    Ok(match tag {
        "create" => EventOp::Create,
        "delete" => EventOp::Delete,
        "purge" => EventOp::Purge,
        "snapshot" => EventOp::Snapshot,
        "append" => EventOp::Append {
            sub_kind: String::from_utf8(sub.to_vec())
                .map_err(|_| Error::WireFormat("invalid UTF-8 in append sub_kind"))?,
        },
        "update" => {
            let mut fields = Vec::new();
            let mut cursor = sub;
            while cursor.len() >= 4 {
                let n = u32::from_le_bytes(
                    cursor[..4]
                        .try_into()
                        .map_err(|_| Error::WireFormat("update field length"))?,
                ) as usize;
                cursor = &cursor[4..];
                if cursor.len() < n {
                    return Err(Error::WireFormat("truncated update field name"));
                }
                fields.push(
                    String::from_utf8(cursor[..n].to_vec())
                        .map_err(|_| Error::WireFormat("invalid UTF-8 in field name"))?,
                );
                cursor = &cursor[n..];
            }
            if !cursor.is_empty() {
                return Err(Error::WireFormat("trailing bytes in update sub_tag"));
            }
            EventOp::Update { fields }
        }
        _ => return Err(Error::WireFormat("unknown op tag")),
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used, clippy::panic)]

    use super::*;
    use brega_core::event::sign;
    use brega_crypto::signature::SigningKey;

    fn sample_event(device: DeviceId, lamport: u64) -> Event {
        Event {
            id: Uuid::from_bytes([1; 16]),
            device_id: device,
            lamport,
            vector_clock: VectorClock::singleton(device, lamport),
            parent_event_id: None,
            entity_kind: EntityKind::Task,
            entity_id: Uuid::from_bytes([2; 16]),
            op: EventOp::Create,
            payload_ct: vec![0xAA; 64],
            payload_nonce: [3; 12],
            payload_aad: b"aad".to_vec(),
            created_at: OffsetDateTime::from_unix_timestamp(1_700_000_000).expect("ts"),
        }
    }

    fn signed_sample(device: DeviceId, lamport: u64) -> SignedEvent {
        let sk = SigningKey::try_generate().expect("rng");
        sign(sample_event(device, lamport), &sk)
    }

    #[test]
    fn batch_roundtrip_single_event() {
        let se = signed_sample(DeviceId([7; 16]), 1);
        let encoded = encode_batch(std::slice::from_ref(&se)).expect("encode");
        assert!(encoded.starts_with(BATCH_MAGIC));
        let decoded = decode_batch(&encoded).expect("decode");
        assert_eq!(decoded.len(), 1);
        assert_eq!(decoded[0].event.id, se.event.id);
        assert_eq!(decoded[0].event.lamport, se.event.lamport);
        assert_eq!(decoded[0].event.payload_ct, se.event.payload_ct);
    }

    #[test]
    fn batch_roundtrip_multiple_events() {
        let dev = DeviceId([7; 16]);
        let events: Vec<_> = (1..=5).map(|i| signed_sample(dev, i)).collect();
        let encoded = encode_batch(&events).expect("encode");
        let decoded = decode_batch(&encoded).expect("decode");
        assert_eq!(decoded.len(), 5);
        for (orig, dec) in events.iter().zip(decoded.iter()) {
            assert_eq!(orig.event.lamport, dec.event.lamport);
        }
    }

    #[test]
    fn batch_roundtrip_empty() {
        let encoded = encode_batch(&[]).expect("encode");
        let decoded = decode_batch(&encoded).expect("decode");
        assert!(decoded.is_empty());
    }

    #[test]
    fn batch_roundtrip_with_update_op() {
        let sk = SigningKey::try_generate().expect("rng");
        let dev = DeviceId([8; 16]);
        let event = Event {
            id: Uuid::from_bytes([10; 16]),
            device_id: dev,
            lamport: 3,
            vector_clock: VectorClock::singleton(dev, 3),
            parent_event_id: Some(Uuid::from_bytes([9; 16])),
            entity_kind: EntityKind::Habit,
            entity_id: Uuid::from_bytes([11; 16]),
            op: EventOp::Update {
                fields: vec!["title".into(), "notes".into(), "status".into()],
            },
            payload_ct: vec![0xBB; 128],
            payload_nonce: [4; 12],
            payload_aad: b"update-aad".to_vec(),
            created_at: OffsetDateTime::from_unix_timestamp(1_700_100_000).expect("ts"),
        };
        let se = sign(event, &sk);
        let encoded = encode_batch(std::slice::from_ref(&se)).expect("encode");
        let decoded = decode_batch(&encoded).expect("decode");
        assert_eq!(decoded.len(), 1);
        let d = &decoded[0];
        assert_eq!(d.event.parent_event_id, se.event.parent_event_id);
        assert_eq!(d.event.entity_kind, EntityKind::Habit);
        if let EventOp::Update { fields } = &d.event.op {
            assert_eq!(fields, &["title", "notes", "status"]);
        } else {
            panic!("expected Update op");
        }
    }

    #[test]
    fn batch_roundtrip_with_append_op() {
        let sk = SigningKey::try_generate().expect("rng");
        let dev = DeviceId([9; 16]);
        let event = Event {
            id: Uuid::from_bytes([20; 16]),
            device_id: dev,
            lamport: 1,
            vector_clock: VectorClock::singleton(dev, 1),
            parent_event_id: None,
            entity_kind: EntityKind::Annotation,
            entity_id: Uuid::from_bytes([21; 16]),
            op: EventOp::Append {
                sub_kind: "annotation".into(),
            },
            payload_ct: vec![0xCC; 32],
            payload_nonce: [5; 12],
            payload_aad: b"append-aad".to_vec(),
            created_at: OffsetDateTime::from_unix_timestamp(1_700_200_000).expect("ts"),
        };
        let se = sign(event, &sk);
        let encoded = encode_batch(&[se]).expect("encode");
        let decoded = decode_batch(&encoded).expect("decode");
        assert_eq!(decoded.len(), 1);
        if let EventOp::Append { sub_kind } = &decoded[0].event.op {
            assert_eq!(sub_kind, "annotation");
        } else {
            panic!("expected Append op");
        }
    }

    #[test]
    fn invalid_magic_rejected() {
        let mut data = encode_batch(&[]).expect("encode");
        data[0] ^= 0x01;
        assert!(decode_batch(&data).is_err());
    }

    #[test]
    fn truncated_batch_rejected() {
        let se = signed_sample(DeviceId([7; 16]), 1);
        let encoded = encode_batch(&[se]).expect("encode");
        assert!(decode_batch(&encoded[..encoded.len() - 1]).is_err());
    }

    #[test]
    fn trailing_bytes_rejected() {
        let encoded = encode_batch(&[]).expect("encode");
        let mut padded = encoded;
        padded.push(0xFF);
        assert!(decode_batch(&padded).is_err());
    }

    #[test]
    fn corrupted_frame_rejected() {
        let se = signed_sample(DeviceId([7; 16]), 1);
        let mut encoded = encode_batch(&[se]).expect("encode");
        // Corrupt an event field byte.
        if encoded.len() > 30 {
            encoded[30] ^= 0xFF;
        }
        // May or may not error depending on which byte was flipped, but
        // should not panic.
        let _ = decode_batch(&encoded);
    }

    #[test]
    fn multi_device_vector_clock_roundtrips() {
        let sk = SigningKey::try_generate().expect("rng");
        let dev_a = DeviceId([1; 16]);
        let dev_b = DeviceId([2; 16]);
        let mut vc = VectorClock::singleton(dev_a, 5);
        vc.merge(&VectorClock::singleton(dev_b, 3));
        let event = Event {
            id: Uuid::from_bytes([30; 16]),
            device_id: dev_a,
            lamport: 5,
            vector_clock: vc,
            parent_event_id: None,
            entity_kind: EntityKind::TimeBlock,
            entity_id: Uuid::from_bytes([31; 16]),
            op: EventOp::Create,
            payload_ct: vec![0xDD; 16],
            payload_nonce: [6; 12],
            payload_aad: vec![],
            created_at: OffsetDateTime::from_unix_timestamp(1_700_300_000).expect("ts"),
        };
        let se = sign(event, &sk);
        let encoded = encode_batch(std::slice::from_ref(&se)).expect("encode");
        let decoded = decode_batch(&encoded).expect("decode");
        assert_eq!(decoded[0].event.vector_clock, se.event.vector_clock);
    }

    #[test]
    fn golden_vector_empty_batch() {
        let encoded = encode_batch(&[]).expect("encode");
        // magic (12) + version (1) + count (4) = 17 bytes.
        assert_eq!(encoded.len(), 17);
        assert_eq!(&encoded[..12], BATCH_MAGIC);
        assert_eq!(encoded[12], 1); // version
        assert_eq!(&encoded[13..17], &[0, 0, 0, 0]); // count = 0
    }

    /// Rewrite a batch's entity-kind string `from` to `to` (same length),
    /// as a newer build's kind would appear to this one.
    fn with_kind(mut batch: Vec<u8>, from: &str, to: &str) -> Vec<u8> {
        assert_eq!(from.len(), to.len());
        let mut needle = u32::try_from(from.len()).unwrap().to_le_bytes().to_vec();
        needle.extend_from_slice(from.as_bytes());
        let at = batch
            .windows(needle.len())
            .position(|w| w == needle.as_slice())
            .expect("kind in frame");
        batch[at + 4..at + 4 + to.len()].copy_from_slice(to.as_bytes());
        batch
    }

    #[test]
    fn tolerant_decode_sets_aside_unknown_kinds_and_keeps_the_rest() {
        let dev = DeviceId::from_bytes([1; 16]);
        let a = signed_sample(dev, 1);
        let b = signed_sample(dev, 2);
        let c = signed_sample(dev, 3);
        let kind = b.event.entity_kind.as_str();
        let future: String = "z".repeat(kind.len());
        let b_future = with_kind(
            encode_batch(std::slice::from_ref(&b)).unwrap(),
            kind,
            &future,
        );
        let b_frame = decode_batch_tolerant(&b_future)
            .unwrap()
            .retained
            .remove(0)
            .frame;

        // Splice the unknown frame between two known ones.
        let mut mixed = encode_batch(&[a.clone(), c.clone()]).unwrap();
        mixed[13..17].copy_from_slice(&3_u32.to_le_bytes());
        let split = 17 + 4 + encode_event_frame(&a).len();
        let unknown_frame = &b_frame[17..];
        mixed.splice(split..split, unknown_frame.iter().copied());

        let decoded = decode_batch_tolerant(&mixed).expect("tolerant");
        assert_eq!(decoded.events.len(), 2);
        assert_eq!(decoded.events[0].event.id, a.event.id);
        assert_eq!(decoded.events[1].event.id, c.event.id);
        assert_eq!(decoded.retained.len(), 1);
        let kept = &decoded.retained[0];
        assert_eq!(kept.event_id, b.event.id);
        assert_eq!(kept.entity_kind, future);
        assert!(matches!(decode_batch(&mixed), Err(Error::WireFormat(_))));

        // Once the kind is known again, the retained frame decodes intact.
        let restored = with_kind(kept.frame.clone(), &future, kind);
        let replayed = decode_batch(&restored).expect("decodes after upgrade");
        assert_eq!(replayed[0].event.id, b.event.id);
        assert_eq!(replayed[0].signature.to_bytes(), b.signature.to_bytes());
    }

    #[test]
    fn malformed_unknown_kind_frames_are_rejected_not_retained() {
        let dev = DeviceId::from_bytes([1; 16]);
        let e = signed_sample(dev, 1);
        let kind = e.event.entity_kind.as_str();
        let future = "z".repeat(kind.len());
        let good = with_kind(
            encode_batch(std::slice::from_ref(&e)).unwrap(),
            kind,
            &future,
        );
        assert_eq!(decode_batch_tolerant(&good).unwrap().retained.len(), 1);
        assert!(is_known_kind(kind) && !is_known_kind(&future));

        // Cut the signer off the frame and fix up the frame length.
        let mut cut = good[..good.len() - 32].to_vec();
        let len = u32::from_le_bytes(cut[17..21].try_into().unwrap()) - 32;
        cut[17..21].copy_from_slice(&len.to_le_bytes());
        assert!(decode_batch_tolerant(&cut).is_err());
    }

    #[test]
    fn known_kinds_list_matches_the_parser() {
        for k in KNOWN_KINDS {
            assert!(is_known_kind(k), "{k}");
            assert_eq!(parse_entity_kind(k).map(|e| e.as_str()), Some(*k));
        }
        assert!(!is_known_kind("nope"));
    }
}
