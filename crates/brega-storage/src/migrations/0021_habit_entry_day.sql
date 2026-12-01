-- The local calendar day a habit entry counts for (R-06, issue #239), fixed
-- when it is logged so streaks don't shift when the device changes time
-- zone and every device agrees on saved days. `YYYY-MM-DD`.
--
-- Nullable with no default so older devices keep syncing (R-13). NULL rows
-- (logged before this) count for their UTC date; see `entry_day`.
ALTER TABLE habit_entries ADD COLUMN local_date TEXT
    CHECK (local_date IS NULL OR length(local_date) = 10);
