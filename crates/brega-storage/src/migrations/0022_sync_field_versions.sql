-- Automatic merge of concurrent edits (R-07, issue #241; D-14 amends
-- ADR-003): each synced field is a last-edit-wins register.
--
-- Local sync bookkeeping, like sync_journal: not synced itself, derived
-- from the events every device applies.

-- Which write each field of a synced row holds.
CREATE TABLE sync_field_versions (
    entity_kind TEXT NOT NULL,
    entity_id   BLOB NOT NULL,          -- 16-byte sync id
    field       TEXT NOT NULL,
    event_id    BLOB NOT NULL,          -- 16-byte id of the event that wrote it
    device_id   BLOB NOT NULL,          -- 16-byte id of the device that made it
    edit_time   TEXT NOT NULL,          -- when the edit was made (fixed-width UTC)
    PRIMARY KEY (entity_kind, entity_id, field)
) WITHOUT ROWID;

-- Values that lost to a concurrent edit (or delete), kept so they can be
-- recovered. Every device records the same entries.
CREATE TABLE sync_field_history (
    id            INTEGER PRIMARY KEY,
    entity_kind   TEXT NOT NULL,
    entity_id     BLOB NOT NULL,
    field         TEXT NOT NULL,
    value,                              -- the losing value, as stored
    lost_event_id BLOB NOT NULL,
    won_event_id  BLOB NOT NULL,
    recorded_at   TEXT NOT NULL,
    UNIQUE (entity_kind, entity_id, field, lost_event_id)
);
CREATE INDEX sync_field_history_entity_idx ON sync_field_history (entity_kind, entity_id);
