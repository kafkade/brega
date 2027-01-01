//! brega's migrations as a shared-store migration set (spec 003, research R5).
//!
//! The steps are the same numbered SQL files as [`crate::migrations::ALL`],
//! one step each, in order, so a library's `user_version` is brega's last
//! migration number. The shared runner keeps its progress in the database
//! header, so `schema_migrations` stays empty in a library.

use kafkade_store::{Migration, MigrationSet, Standing};
use rusqlite::Connection;

use crate::Error;

/// The set's name marks every library it has touched; it never changes.
const SET_NAME: &str = "brega";

static STEPS: &[Migration] = &[
    Migration {
        step: 1,
        name: "initial",
        sql: include_str!("../migrations/0001_initial.sql"),
    },
    Migration {
        step: 2,
        name: "event_log",
        sql: include_str!("../migrations/0002_event_log.sql"),
    },
    Migration {
        step: 3,
        name: "domain_tables",
        sql: include_str!("../migrations/0003_domain_tables.sql"),
    },
    Migration {
        step: 4,
        name: "time_blocks",
        sql: include_str!("../migrations/0004_time_blocks.sql"),
    },
    Migration {
        step: 5,
        name: "focus_sessions",
        sql: include_str!("../migrations/0005_focus_sessions.sql"),
    },
    Migration {
        step: 6,
        name: "habits",
        sql: include_str!("../migrations/0006_habits.sql"),
    },
    Migration {
        step: 7,
        name: "uda_definitions",
        sql: include_str!("../migrations/0007_uda_definitions.sql"),
    },
    Migration {
        step: 8,
        name: "saved_reports",
        sql: include_str!("../migrations/0008_saved_reports.sql"),
    },
    Migration {
        step: 9,
        name: "contexts",
        sql: include_str!("../migrations/0009_contexts.sql"),
    },
    Migration {
        step: 10,
        name: "caldav_links",
        sql: include_str!("../migrations/0010_caldav_links.sql"),
    },
    Migration {
        step: 11,
        name: "sync_state",
        sql: include_str!("../migrations/0011_sync_state.sql"),
    },
    Migration {
        step: 12,
        name: "device_revocation",
        sql: include_str!("../migrations/0012_device_revocation.sql"),
    },
    Migration {
        step: 13,
        name: "undo_log",
        sql: include_str!("../migrations/0013_undo_log.sql"),
    },
    Migration {
        step: 14,
        name: "checklist_items",
        sql: include_str!("../migrations/0014_checklist_items.sql"),
    },
    Migration {
        step: 15,
        name: "app_state",
        sql: include_str!("../migrations/0015_app_state.sql"),
    },
    Migration {
        step: 16,
        name: "task_estimate",
        sql: include_str!("../migrations/0016_task_estimate.sql"),
    },
    Migration {
        step: 17,
        name: "area_budget",
        sql: include_str!("../migrations/0017_area_budget.sql"),
    },
    Migration {
        step: 18,
        name: "task_reschedules",
        sql: include_str!("../migrations/0018_task_reschedules.sql"),
    },
    Migration {
        step: 19,
        name: "retained_events",
        sql: include_str!("../migrations/0019_retained_events.sql"),
    },
    Migration {
        step: 20,
        name: "focus_clock",
        sql: include_str!("../migrations/0020_focus_clock.sql"),
    },
    Migration {
        step: 21,
        name: "habit_entry_day",
        sql: include_str!("../migrations/0021_habit_entry_day.sql"),
    },
    Migration {
        step: 22,
        name: "sync_field_versions",
        sql: include_str!("../migrations/0022_sync_field_versions.sql"),
    },
];

/// brega's migration set for a library.
pub static SET: MigrationSet = MigrationSet::new(SET_NAME, STEPS);

/// Brings an open library up to [`SET`]'s last step.
///
/// Before upgrading a library that already has sync bookkeeping (step 11
/// on), it snapshots the synced tables' columns, as
/// [`crate::migrations::migrate`] does, so the next sync can fill columns
/// this upgrade adds (R-13).
///
/// # Errors
/// [`Error::Sqlite`] or [`Error::Store`] if a step fails.
pub(crate) fn migrate(conn: &mut Connection, standing: Standing) -> Result<(), Error> {
    if let Standing::PartWay { step, .. } = standing
        && step >= 11
    {
        crate::sync::record_column_baseline(conn)?;
    }
    SET.migrate(conn)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]

    use super::*;

    #[test]
    fn the_set_is_the_v3_migrations_one_step_each() {
        SET.check().expect("a valid set");
        assert_eq!(STEPS.len(), crate::migrations::ALL.len());
        for (step, v3) in STEPS.iter().zip(crate::migrations::ALL) {
            assert_eq!(step.step, v3.version);
            assert_eq!(step.name, v3.name);
            assert_eq!(step.sql, v3.sql, "step {} differs", step.step);
        }
        assert_eq!(SET.last_step(), 22);
    }
}
