-- Focus phase clock (R-03) and habit focus credit (R-05), issue #237.
--
-- Nullable with no defaults so devices on an older schema keep syncing
-- (R-13): a new NULL column reads as unchanged, and upgrading fills it from
-- the sync journal. The app treats NULL as "no clock" / "not opted in".
--
-- phase_started_at: start of the running stretch of the current phase
--   (fixed-width UTC timestamp), NULL while paused or finished.
-- phase_elapsed_ms: phase time elapsed before that stretch.
-- paused_phase:     the phase a paused session resumes into.
-- clock_at:         the modified_at the clock was written with; when they
--   differ, an older build changed the session and the clock is ignored.
ALTER TABLE focus_sessions ADD COLUMN phase_started_at TEXT;
ALTER TABLE focus_sessions ADD COLUMN phase_elapsed_ms INTEGER
    CHECK (phase_elapsed_ms IS NULL OR phase_elapsed_ms >= 0);
ALTER TABLE focus_sessions ADD COLUMN paused_phase TEXT;
ALTER TABLE focus_sessions ADD COLUMN clock_at TEXT;

-- 1 = focus time logs this habit (at most once a day).
ALTER TABLE habits ADD COLUMN focus_credit INTEGER
    CHECK (focus_credit IS NULL OR focus_credit IN (0, 1));
