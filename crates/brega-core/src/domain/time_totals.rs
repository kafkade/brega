//! Time totals (R-04): tracked time per task, per area, and overall for a
//! window such as a local day or ISO week, plus all-time per-task totals.
//!
//! Pure computation, no I/O. The caller resolves the window as two instants
//! with the platform's time-zone database (first instant of the local day or
//! week, and first instant of the next one), so midnight and DST are handled
//! there: a DST day is 23 or 25 hours long and consecutive windows abut.
//!
//! Rules:
//! - A block counts for its overlap with the window; a block across midnight
//!   is split between the two days.
//! - A running block ends at `now` (never before its start).
//! - Time is credited to the block's task and to that task's area; blocks
//!   without a task, and tasks without a known area, go to `None` rows.
//!   Blocks of closed, deleted, or archived-area tasks still count.

use std::collections::{HashMap, HashSet};

use time::{Duration, OffsetDateTime};
use uuid::Uuid;

use crate::domain::area::Area;
use crate::domain::task::Task;
use crate::domain::time_block::TimeBlock;

/// Why a totals window was rejected.
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum TimeWindowError {
    /// The window's end instant is not after its start.
    #[error("window end must be after its start")]
    EmptyWindow,
}

/// A half-open interval `[start, end)` and the clock it is evaluated against.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TimeWindow {
    start: OffsetDateTime,
    end: OffsetDateTime,
    now: OffsetDateTime,
}

impl TimeWindow {
    /// A window from explicit instants. `now` ends running blocks.
    ///
    /// # Errors
    /// [`TimeWindowError::EmptyWindow`] when `end <= start`.
    pub fn new(
        start: OffsetDateTime,
        end: OffsetDateTime,
        now: OffsetDateTime,
    ) -> Result<Self, TimeWindowError> {
        if end <= start {
            return Err(TimeWindowError::EmptyWindow);
        }
        Ok(Self { start, end, now })
    }

    /// First instant of the window.
    #[must_use]
    pub const fn start(&self) -> OffsetDateTime {
        self.start
    }

    /// First instant after the window.
    #[must_use]
    pub const fn end(&self) -> OffsetDateTime {
        self.end
    }

    /// The part of `block` inside the window, zero if none.
    #[must_use]
    pub fn tracked(&self, block: &TimeBlock) -> Duration {
        let lo = block.start_ts.max(self.start);
        let hi = block_end(block, self.now).min(self.end);
        if hi > lo { hi - lo } else { Duration::ZERO }
    }
}

/// Where a block ends: its end, or `now` while running.
fn block_end(block: &TimeBlock, now: OffsetDateTime) -> OffsetDateTime {
    block.end_ts.unwrap_or(now)
}

/// Everything the totals read. Pass all areas (archived included), the tasks
/// the blocks may reference (closed and deleted included), and the blocks
/// that may overlap the window.
#[derive(Clone, Copy, Debug)]
pub struct TotalsInput<'a> {
    /// Areas.
    pub areas: &'a [Area],
    /// Tasks.
    pub tasks: &'a [Task],
    /// Time blocks.
    pub blocks: &'a [TimeBlock],
}

/// Time tracked on one task (or on no task) in the window.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TaskTotal {
    /// Task id; `None` for blocks without a task.
    pub task_id: Option<Uuid>,
    /// The task's area; `None` when it has no known area.
    pub area_id: Option<Uuid>,
    /// Whole seconds.
    pub seconds: u64,
}

/// Time tracked in one area (or in no area) in the window.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AreaTotal {
    /// Area id; `None` for the "No area" row.
    pub area_id: Option<Uuid>,
    /// Whole seconds.
    pub seconds: u64,
}

/// Totals for a window. Rows with no time are omitted; rows are ordered by
/// most time first, with the `None` row last among equals.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TimeTotals {
    /// All tracked time in the window, whole seconds.
    pub total_seconds: u64,
    /// Per task.
    pub tasks: Vec<TaskTotal>,
    /// Per area.
    pub areas: Vec<AreaTotal>,
}

/// Compute tracked time per task, per area, and overall for `window`.
#[must_use]
pub fn time_totals(window: &TimeWindow, input: &TotalsInput<'_>) -> TimeTotals {
    let known: HashSet<Uuid> = input.areas.iter().map(|a| a.id).collect();
    let task_area: HashMap<Uuid, Option<Uuid>> = input
        .tasks
        .iter()
        .map(|t| (t.id, t.area_id.filter(|id| known.contains(id))))
        .collect();

    let mut total = Duration::ZERO;
    let mut by_task: HashMap<Option<Uuid>, Duration> = HashMap::new();
    let mut by_area: HashMap<Option<Uuid>, Duration> = HashMap::new();
    for block in input.blocks {
        let tracked = window.tracked(block);
        if tracked <= Duration::ZERO {
            continue;
        }
        let area = block
            .task_id
            .and_then(|id| task_area.get(&id).copied().flatten());
        total += tracked;
        *by_task.entry(block.task_id).or_default() += tracked;
        *by_area.entry(area).or_default() += tracked;
    }

    let mut tasks: Vec<TaskTotal> = by_task
        .into_iter()
        .map(|(task_id, d)| TaskTotal {
            task_id,
            area_id: task_id.and_then(|id| task_area.get(&id).copied().flatten()),
            seconds: whole_seconds(d),
        })
        .filter(|t| t.seconds > 0)
        .collect();
    tasks.sort_by(|a, b| order(a.seconds, a.task_id, b.seconds, b.task_id));
    let mut areas: Vec<AreaTotal> = by_area
        .into_iter()
        .map(|(area_id, d)| AreaTotal {
            area_id,
            seconds: whole_seconds(d),
        })
        .filter(|a| a.seconds > 0)
        .collect();
    areas.sort_by(|a, b| order(a.seconds, a.area_id, b.seconds, b.area_id));

    TimeTotals {
        total_seconds: whole_seconds(total),
        tasks,
        areas,
    }
}

/// All time ever tracked in `blocks` (e.g. one task's), running blocks
/// ending at `now`. Whole seconds.
#[must_use]
pub fn total_tracked_seconds(blocks: &[TimeBlock], now: OffsetDateTime) -> u64 {
    let total = blocks
        .iter()
        .map(|b| block_end(b, now) - b.start_ts)
        .filter(|d| *d > Duration::ZERO)
        .fold(Duration::ZERO, |acc, d| acc + d);
    whole_seconds(total)
}

fn whole_seconds(d: Duration) -> u64 {
    u64::try_from(d.whole_seconds()).unwrap_or(0)
}

/// Most time first; `None` after `Some` on ties; then by id for stability.
fn order(a_secs: u64, a_id: Option<Uuid>, b_secs: u64, b_id: Option<Uuid>) -> std::cmp::Ordering {
    b_secs
        .cmp(&a_secs)
        .then_with(|| a_id.is_none().cmp(&b_id.is_none()))
        .then_with(|| a_id.cmp(&b_id))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;
    use crate::domain::task::TaskStatus;
    use crate::domain::time_block::BlockSource;
    use crate::domain::uda::UdaValues;
    use proptest::prelude::*;
    use time::macros::datetime;

    fn area() -> Area {
        Area {
            id: Uuid::now_v7(),
            name: "a".into(),
            color: None,
            sort_order: 0,
            weekly_budget_minutes: None,
            created_at: datetime!(2026-01-01 0:00 UTC),
            modified_at: datetime!(2026-01-01 0:00 UTC),
            archived_at: None,
        }
    }

    fn task(area: Option<&Area>) -> Task {
        Task {
            id: Uuid::now_v7(),
            sid: 1,
            title: "t".into(),
            notes: None,
            status: TaskStatus::Pending,
            area_id: area.map(|a| a.id),
            project_id: None,
            heading_id: None,
            parent_id: None,
            start_date: None,
            deadline: None,
            scheduled_for: None,
            recurrence: None,
            priority: None,
            estimate_minutes: None,
            evening: false,
            udas: UdaValues::default(),
            tags: Vec::new(),
            depends_on: Vec::new(),
            checklist: Vec::new(),
            urgency: 0.0,
            created_at: datetime!(2026-01-01 0:00 UTC),
            modified_at: datetime!(2026-01-01 0:00 UTC),
            done_at: None,
            cancelled_at: None,
            deleted_at: None,
        }
    }

    fn block(task: Option<&Task>, start: OffsetDateTime, end: Option<OffsetDateTime>) -> TimeBlock {
        TimeBlock {
            id: Uuid::now_v7(),
            sid: 1,
            title: "b".into(),
            start_ts: start,
            end_ts: end,
            project_id: None,
            task_id: task.map(|t| t.id),
            notes: None,
            source: BlockSource::Timer,
            billable: false,
            created_at: start,
            modified_at: start,
        }
    }

    fn totals(
        window: &TimeWindow,
        areas: &[Area],
        tasks: &[Task],
        blocks: &[TimeBlock],
    ) -> TimeTotals {
        time_totals(
            window,
            &TotalsInput {
                areas,
                tasks,
                blocks,
            },
        )
    }

    fn day(start: OffsetDateTime, end: OffsetDateTime) -> TimeWindow {
        TimeWindow::new(start, end, datetime!(2026-12-31 0:00 UTC)).unwrap()
    }

    #[test]
    fn rejects_empty_windows() {
        let t = datetime!(2026-06-01 0:00 UTC);
        assert_eq!(TimeWindow::new(t, t, t), Err(TimeWindowError::EmptyWindow));
    }

    #[test]
    fn credits_tasks_and_areas() {
        let a = area();
        let in_area = task(Some(&a));
        let no_area = task(None);
        let mut unknown_area = task(None);
        unknown_area.area_id = Some(Uuid::now_v7());
        let at = |h: u8| datetime!(2026-06-01 0:00 UTC) + Duration::hours(i64::from(h));
        let blocks = [
            block(Some(&in_area), at(1), Some(at(3))),
            block(Some(&in_area), at(4), Some(at(5))),
            block(Some(&no_area), at(6), Some(at(7))),
            block(Some(&unknown_area), at(8), Some(at(9))),
            block(None, at(10), Some(at(11))),
        ];
        let r = totals(
            &day(at(0), at(24)),
            std::slice::from_ref(&a),
            &[in_area.clone(), no_area, unknown_area.clone()],
            &blocks,
        );
        assert_eq!(r.total_seconds, 6 * 3600);
        assert_eq!(
            r.areas,
            vec![
                AreaTotal {
                    area_id: Some(a.id),
                    seconds: 3 * 3600
                },
                AreaTotal {
                    area_id: None,
                    seconds: 3 * 3600
                },
            ],
            "ties put the None row last"
        );
        assert_eq!(r.tasks[0].task_id, Some(in_area.id));
        assert_eq!(r.tasks[0].area_id, Some(a.id));
        assert_eq!(r.tasks[0].seconds, 3 * 3600);
        assert_eq!(r.tasks.last().unwrap().task_id, None, "no-task row last");
        let unknown = r
            .tasks
            .iter()
            .find(|t| t.task_id == Some(unknown_area.id))
            .unwrap();
        assert_eq!(unknown.area_id, None);
    }

    #[test]
    fn blocks_across_midnight_split_between_days() {
        let t = task(None);
        let midnight = datetime!(2026-06-02 0:00 UTC);
        let blocks = [block(
            Some(&t),
            midnight - Duration::minutes(30),
            Some(midnight + Duration::minutes(45)),
        )];
        let monday = totals(
            &day(midnight - Duration::days(1), midnight),
            &[],
            std::slice::from_ref(&t),
            &blocks,
        );
        let tuesday = totals(
            &day(midnight, midnight + Duration::days(1)),
            &[],
            std::slice::from_ref(&t),
            &blocks,
        );
        assert_eq!(monday.total_seconds, 30 * 60);
        assert_eq!(tuesday.total_seconds, 45 * 60);
    }

    #[test]
    fn dst_days_have_their_real_length() {
        let t = task(None);
        let all = [block(
            Some(&t),
            datetime!(2026-01-01 0:00 UTC),
            Some(datetime!(2026-12-31 0:00 UTC)),
        )];
        // US spring forward (23h) and fall back (25h), as resolved by the
        // platform: local midnight to local midnight.
        let spring = day(datetime!(2026-03-08 0:00 -5), datetime!(2026-03-09 0:00 -4));
        let fall = day(datetime!(2026-11-01 0:00 -4), datetime!(2026-11-02 0:00 -5));
        for (window, hours) in [(spring, 23), (fall, 25)] {
            let r = totals(&window, &[], std::slice::from_ref(&t), &all);
            assert_eq!(r.total_seconds, hours * 3600);
        }
    }

    #[test]
    fn running_blocks_end_now() {
        let t = task(None);
        let start = datetime!(2026-06-01 0:00 UTC);
        let now = start + Duration::hours(10);
        let window = TimeWindow::new(start, start + Duration::days(1), now).unwrap();
        let blocks = [
            block(Some(&t), start + Duration::hours(9), None),
            // Started "after now" (another device's clock): nothing yet.
            block(Some(&t), now + Duration::hours(1), None),
        ];
        let r = totals(&window, &[], std::slice::from_ref(&t), &blocks);
        assert_eq!(r.total_seconds, 3600);
        assert_eq!(total_tracked_seconds(&blocks, now), 3600);
    }

    #[test]
    fn all_time_total_ignores_bad_blocks() {
        let start = datetime!(2026-06-01 0:00 UTC);
        let blocks = [
            block(None, start, Some(start + Duration::minutes(90))),
            block(None, start, Some(start - Duration::minutes(5))),
        ];
        assert_eq!(total_tracked_seconds(&blocks, start), 90 * 60);
    }

    proptest! {
        /// Consecutive day windows (some 23h or 25h) partition tracked time.
        #[test]
        fn days_partition_tracked_time(
            spans in proptest::collection::vec((0i64..(6 * 86_400), 0i64..(2 * 86_400)), 0..20),
            lengths in proptest::collection::vec(prop_oneof![Just(23i64), Just(24), Just(25)], 7),
        ) {
            let t = task(None);
            let origin = datetime!(2026-06-01 0:00 UTC);
            let blocks: Vec<TimeBlock> = spans
                .iter()
                .map(|&(s, len)| {
                    let start = origin + Duration::seconds(s);
                    block(Some(&t), start, Some(start + Duration::seconds(len)))
                })
                .collect();
            let mut from = origin;
            let mut sum = 0;
            for hours in &lengths {
                let to = from + Duration::hours(*hours);
                sum += totals(&day(from, to), &[], std::slice::from_ref(&t), &blocks).total_seconds;
                from = to;
            }
            let whole = totals(&day(origin, from), &[], std::slice::from_ref(&t), &blocks);
            prop_assert_eq!(sum, whole.total_seconds);
        }
    }
}
