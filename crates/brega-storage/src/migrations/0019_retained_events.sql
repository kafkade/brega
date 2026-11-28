-- Events of entity kinds this build doesn't know yet, kept verbatim until an
-- upgrade can apply them (issue #251, N-03).
--
-- `frame` is the signed event as a one-event wire batch; it is verified,
-- decrypted, and merged only when replayed by a build that knows the kind.
-- Replayed in arrival order (rowid). Device-local: not in the sync registry.
CREATE TABLE sync_retained_events (
    event_id     BLOB PRIMARY KEY,
    entity_kind  TEXT NOT NULL,
    frame        BLOB NOT NULL,
    received_at  TEXT NOT NULL
);

CREATE INDEX sync_retained_events_kind_idx ON sync_retained_events(entity_kind);
