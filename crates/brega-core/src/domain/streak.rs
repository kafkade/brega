//! Daily habit streaks (R-06).
//!
//! Pure: the caller supplies the set of local calendar days the habit was
//! done and the device's local `today`. Which day an entry counts for is
//! fixed when it is logged ([`crate::domain::habit::entry_day`]), so streaks
//! don't shift when the device later changes time zone, and two devices in
//! different zones agree on every saved day. Devices can still disagree on
//! *today* while their clocks are in different days.

use std::collections::BTreeSet;

use time::{Date, Duration};

/// Current and best streak, in days.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Streak {
    /// Consecutive days ending today, or yesterday while today is still
    /// open; 0 once a day was missed.
    pub current: u32,
    /// Longest run of consecutive days ever.
    pub best: u32,
}

/// The streak for `days` as of `today`.
///
/// Days after `today` (logged on a device already in a later day, e.g. in a
/// zone further east) count toward `best` but not `current`.
#[must_use]
pub fn daily_streak(days: &BTreeSet<Date>, today: Date) -> Streak {
    let mut best = 0;
    let mut current = 0;
    let mut run = 0;
    let mut prev: Option<Date> = None;
    for &day in days {
        run = match prev {
            Some(p) if p.next_day() == Some(day) => run + 1,
            _ => 1,
        };
        best = best.max(run);
        if day <= today {
            current = if day >= today - Duration::days(1) {
                run
            } else {
                0
            };
        }
        prev = Some(day);
    }
    Streak { current, best }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;
    use proptest::prelude::*;
    use time::macros::date;

    fn streak(days: &[Date], today: Date) -> Streak {
        daily_streak(&days.iter().copied().collect(), today)
    }

    const TODAY: Date = date!(2026 - 03 - 01);

    #[test]
    fn empty_and_single_days() {
        assert_eq!(streak(&[], TODAY), Streak::default());
        assert_eq!(
            streak(&[TODAY], TODAY),
            Streak {
                current: 1,
                best: 1
            }
        );
    }

    #[test]
    fn yesterday_keeps_the_streak_alive_until_today_ends() {
        let days = [date!(2026 - 02 - 27), date!(2026 - 02 - 28)];
        assert_eq!(
            streak(&days, TODAY),
            Streak {
                current: 2,
                best: 2
            }
        );
        // A day missed: the streak resets, the best stays.
        assert_eq!(
            streak(&days, date!(2026 - 03 - 02)),
            Streak {
                current: 0,
                best: 2
            }
        );
    }

    #[test]
    fn gaps_split_runs_across_month_and_year_boundaries() {
        let days = [
            date!(2025 - 12 - 30),
            date!(2025 - 12 - 31),
            date!(2026 - 01 - 01),
            date!(2026 - 02 - 27),
            date!(2026 - 02 - 28),
            TODAY,
        ];
        assert_eq!(
            streak(&days, TODAY),
            Streak {
                current: 3,
                best: 3
            }
        );
        assert_eq!(
            streak(&days[..3], date!(2026 - 01 - 02)),
            Streak {
                current: 3,
                best: 3
            }
        );
    }

    #[test]
    fn days_after_today_count_only_toward_best() {
        // Another device, already in 3 March, logged it.
        let days = [date!(2026 - 02 - 28), TODAY, date!(2026 - 03 - 03)];
        assert_eq!(
            streak(&days, TODAY),
            Streak {
                current: 2,
                best: 2
            }
        );
        let tomorrow = [date!(2026 - 03 - 02)];
        assert_eq!(
            streak(&tomorrow, TODAY),
            Streak {
                current: 0,
                best: 1
            }
        );
    }

    proptest! {
        #[test]
        fn matches_a_brute_force_count(
            offsets in proptest::collection::btree_set(0i64..60, 0..40),
            today_offset in 0i64..70,
        ) {
            let origin = date!(2026 - 01 - 01);
            let days: BTreeSet<Date> = offsets.iter().map(|o| origin + Duration::days(*o)).collect();
            let today = origin + Duration::days(today_offset);
            let s = daily_streak(&days, today);

            let run_ending = |end: Date| {
                let mut n = 0;
                let mut d = end;
                while days.contains(&d) {
                    n += 1;
                    d -= Duration::days(1);
                }
                n
            };
            let best = days.iter().map(|d| run_ending(*d)).max().unwrap_or(0);
            let current = if days.contains(&today) {
                run_ending(today)
            } else {
                run_ending(today - Duration::days(1))
            };
            prop_assert_eq!(s.best, best);
            prop_assert_eq!(s.current, current);
            prop_assert!(s.current <= s.best);
        }
    }
}
