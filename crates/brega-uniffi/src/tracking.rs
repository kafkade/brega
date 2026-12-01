//! Time totals (R-04): tracked time per task, per area, and overall for a
//! window the platform resolves (a local day or ISO week).

use std::collections::HashMap;

use brega_core::domain::time_totals::{
    TimeWindow, TotalsInput, time_totals, total_tracked_seconds,
};

use crate::BregaError;
use crate::planning::parse_instant;

/// A half-open window `[start, end)`, resolved by the caller in the
/// device's time zone from one clock reading.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaTimeWindow {
    /// First instant of the window (RFC 3339), e.g. `Calendar.startOfDay`.
    pub start: String,
    /// First instant after the window (RFC 3339), resolved independently
    /// (DST makes days 23 or 25 hours long).
    pub end: String,
    /// Current instant (RFC 3339), for running timers.
    pub now: String,
}

/// Time on one task (or on no task) in the window.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaTaskTime {
    /// Task UUID; `None` for timers without a task.
    pub task_id: Option<String>,
    /// Task title; `None` for timers without a task.
    pub title: Option<String>,
    /// The task's area UUID, if it has a known one.
    pub area_id: Option<String>,
    /// Whole seconds.
    pub seconds: u64,
}

/// Time in one area (or in no area) in the window.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaAreaTime {
    /// Area UUID; `None` for the "No area" row.
    pub area_id: Option<String>,
    /// Area name; `None` for the "No area" row.
    pub name: Option<String>,
    /// Whole seconds.
    pub seconds: u64,
}

/// Totals for a window. Rows with no time are omitted; most time first.
#[derive(Clone, Debug, uniffi::Record)]
pub struct BregaTimeTotals {
    /// All tracked time in the window, whole seconds.
    pub total_seconds: u64,
    /// Per task.
    pub tasks: Vec<BregaTaskTime>,
    /// Per area.
    pub areas: Vec<BregaAreaTime>,
}

fn invalid(message: impl Into<String>) -> BregaError {
    BregaError::InvalidInput {
        message: message.into(),
    }
}

impl BregaTimeWindow {
    pub(crate) fn to_core(&self) -> Result<TimeWindow, BregaError> {
        TimeWindow::new(
            parse_instant("start", &self.start)?,
            parse_instant("end", &self.end)?,
            parse_instant("now", &self.now)?,
        )
        .map_err(|e| invalid(e.to_string()))
    }
}

/// Load the window's blocks, tasks, and areas and compute the totals.
pub fn compute_time_totals(
    conn: &rusqlite::Connection,
    window: &TimeWindow,
) -> Result<BregaTimeTotals, BregaError> {
    use brega_storage::repo::{area_repo, task_repo, time_block_repo};
    let areas = area_repo::list(conn, true)?;
    let tasks = task_repo::list(conn, true)?;
    let blocks = time_block_repo::list_overlapping(conn, window.start(), window.end())?;
    let totals = time_totals(
        window,
        &TotalsInput {
            areas: &areas,
            tasks: &tasks,
            blocks: &blocks,
        },
    );
    let titles: HashMap<_, _> = tasks.iter().map(|t| (t.id, t.title.as_str())).collect();
    let names: HashMap<_, _> = areas.iter().map(|a| (a.id, a.name.as_str())).collect();
    Ok(BregaTimeTotals {
        total_seconds: totals.total_seconds,
        tasks: totals
            .tasks
            .into_iter()
            .map(|t| BregaTaskTime {
                task_id: t.task_id.map(|id| id.to_string()),
                title: t
                    .task_id
                    .and_then(|id| titles.get(&id))
                    .map(|s| (*s).to_owned()),
                area_id: t.area_id.map(|id| id.to_string()),
                seconds: t.seconds,
            })
            .collect(),
        areas: totals
            .areas
            .into_iter()
            .map(|a| BregaAreaTime {
                area_id: a.area_id.map(|id| id.to_string()),
                name: a
                    .area_id
                    .and_then(|id| names.get(&id))
                    .map(|s| (*s).to_owned()),
                seconds: a.seconds,
            })
            .collect(),
    })
}

/// All time tracked on one task, running timers ending at `now`.
pub fn compute_task_tracked_seconds(
    conn: &rusqlite::Connection,
    task_sid: u32,
    now: &str,
) -> Result<u64, BregaError> {
    use brega_storage::repo::{task_repo, time_block_repo};
    let now = parse_instant("now", now)?;
    let task = task_repo::get_by_sid(conn, task_sid)?.ok_or(BregaError::NotFound)?;
    let blocks = time_block_repo::list_for_task(conn, task.id)?;
    Ok(total_tracked_seconds(&blocks, now))
}
