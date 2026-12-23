//! The daily challenge: one shared board per day, timed.

use std::cell::Cell;

use crate::{ClockSample, GameError};
use serde::{Deserialize, Serialize};

/// The date changes at 07:00 UTC.
pub(crate) const RESET_OFFSET_MS: i64 = 25_200_000;
/// A run this long is no longer a daily run.
pub(crate) const MAX_ELAPSED_MS: u64 = 86_400_000;
pub(crate) const GAME_ID_PREFIX: &str = "13x9#filling-daily-v1-";

/// The daily date (`YYYY-MM-DD`) at `unix_ms`.
pub fn daily_date(unix_ms: i64) -> Result<String, GameError> {
    if !(RESET_OFFSET_MS..253_402_300_800_000 + RESET_OFFSET_MS).contains(&unix_ms) {
        return Err(GameError::InvalidParams(
            "Daily dates must be in 1970 to 9999",
        ));
    }

    // March-based Gregorian eras put leap days at the end of each year (civil_from_days).
    let days = (unix_ms - RESET_OFFSET_MS) / MAX_ELAPSED_MS as i64 + 719_468;
    let era = days / 146_097;
    let day = days % 146_097;
    let year = (day - day / 1460 + day / 36524 - day / 146096) / 365;
    let ordinal = day - (365 * year + year / 4 - year / 100);
    let month = (5 * ordinal + 2) / 153;
    let day = ordinal - (153 * month + 2) / 5 + 1;
    let year = year + era * 400 + i64::from(month >= 10);
    let month = if month < 10 { month + 3 } else { month - 9 };
    Ok(format!("{year:04}-{month:02}-{day:02}"))
}

pub fn daily_game_id(unix_ms: i64) -> Result<String, GameError> {
    Ok(format!("{GAME_ID_PREFIX}{}", daily_date(unix_ms)?))
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DailyStatus {
    pub date: String,
    pub elapsed_ms: u64,
    /// Hint or Solve was used in this attempt.
    pub assisted: bool,
    pub completed: bool,
    /// The day's board had already been shown before this attempt.
    pub practice: bool,
    /// This attempt can still be ranked. A day has only one that can.
    pub ranked: bool,
}

/// Reported once, by the move that finishes a daily run.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DailyResult {
    pub date: String,
    /// Rounded up to a multiple of 10, and at least 10.
    pub elapsed_ms: u64,
    pub assisted: bool,
    /// The day's first attempt, unassisted, under 24 hours, and finished on the board's own date.
    pub rankable: bool,
    pub practice: bool,
}

#[derive(Serialize, Deserialize)]
pub(crate) struct SavedAttempt {
    date: String,
    game_id: String,
    started_wall: i64,
    elapsed_ms: u64,
    assisted: bool,
    #[serde(default)]
    practice: bool,
}

pub(crate) struct Attempt {
    date: String,
    started: ClockSample,
    monotonic_offset: u64,
    elapsed_ms: Cell<u64>,
    assisted: bool,
    completed: bool,
    practice: bool,
}

impl Attempt {
    pub(crate) fn begin(date: String, practice: bool, now: ClockSample) -> Self {
        Self {
            date,
            started: now,
            monotonic_offset: 0,
            elapsed_ms: Cell::new(0),
            assisted: false,
            completed: false,
            practice,
        }
    }

    fn ranked(&self, now: ClockSample) -> bool {
        !self.practice
            && !self.assisted
            && !self.completed
            && self.elapsed(now) < MAX_ELAPSED_MS
            && daily_date(now.unix_ms).is_ok_and(|date| date == self.date)
    }

    fn elapsed(&self, now: ClockSample) -> u64 {
        if !self.completed {
            let wall = now.unix_ms.saturating_sub(self.started.unix_ms).max(0) as u64;
            let monotonic = now
                .monotonic_ms
                .saturating_sub(self.started.monotonic_ms)
                .saturating_add(self.monotonic_offset);
            self.elapsed_ms
                .set(self.elapsed_ms.get().max(wall).max(monotonic));
        }
        self.elapsed_ms.get()
    }

    pub(crate) fn status(&self, now: ClockSample) -> DailyStatus {
        DailyStatus {
            date: self.date.clone(),
            elapsed_ms: self.elapsed(now),
            assisted: self.assisted,
            completed: self.completed,
            practice: self.practice,
            ranked: self.ranked(now),
        }
    }

    pub(crate) fn played(
        attempt: &mut Option<Self>,
        now: ClockSample,
        assisted: bool,
        completed: bool,
    ) -> Option<DailyResult> {
        let run = attempt.as_mut()?;
        if run.completed {
            return None;
        }
        run.assisted |= assisted;
        if !completed {
            return None;
        }
        let elapsed_ms = run.elapsed(now).max(10).div_ceil(10).saturating_mul(10);
        if elapsed_ms >= MAX_ELAPSED_MS {
            *attempt = None;
            return None;
        }
        let rankable = run.ranked(now);
        run.completed = true;
        run.elapsed_ms.set(elapsed_ms);
        Some(DailyResult {
            date: run.date.clone(),
            elapsed_ms,
            assisted: run.assisted,
            rankable,
            practice: run.practice,
        })
    }

    pub(crate) fn save(&self, now: ClockSample) -> Option<SavedAttempt> {
        (!self.completed).then(|| SavedAttempt {
            date: self.date.clone(),
            game_id: format!("{GAME_ID_PREFIX}{}", self.date),
            started_wall: self.started.unix_ms,
            elapsed_ms: self.elapsed(now),
            assisted: self.assisted,
            practice: self.practice,
        })
    }

    pub(crate) fn restore(saved: SavedAttempt, seed_id: &str, now: ClockSample) -> Option<Self> {
        let age = u64::try_from(now.unix_ms.checked_sub(saved.started_wall)?).ok()?;
        if !(1..MAX_ELAPSED_MS).contains(&age)
            || saved.elapsed_ms >= MAX_ELAPSED_MS
            || saved.game_id != seed_id
            || saved.game_id.strip_prefix(GAME_ID_PREFIX)? != saved.date
            || daily_date(saved.started_wall).ok()? != saved.date
        {
            return None;
        }
        // A relaunch can reset uptime below the age of the run.
        let mut run = Self::begin(saved.date, saved.practice, now);
        run.started.unix_ms = saved.started_wall;
        run.monotonic_offset = age.max(saved.elapsed_ms);
        run.elapsed_ms.set(run.monotonic_offset);
        run.assisted = saved.assisted;
        Some(run)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Game, NewBoard, Outcome, grid::parse_desc, solver};
    use std::sync::LazyLock;

    const START: ClockSample = ClockSample {
        unix_ms: 1_709_190_000_000,
        monotonic_ms: 100,
    };
    static BOARD: LazyLock<NewBoard> = LazyLock::new(|| NewBoard::daily(START.unix_ms).unwrap());

    fn later(ms: u64) -> ClockSample {
        ClockSample {
            unix_ms: START.unix_ms + ms as i64,
            monotonic_ms: START.monotonic_ms + ms,
        }
    }

    fn start(now: ClockSample) -> Game {
        let mut game = Game::new(BOARD.clone());
        game.start_daily(BOARD.clone(), now).unwrap();
        game
    }

    fn finish(game: &mut Game, now: ClockSample) -> Outcome {
        let clues = parse_desc(&BOARD.params, &BOARD.desc).unwrap();
        let solution = solver::solve(&clues, &BOARD.params).unwrap();
        for digit in 1..=9 {
            let cells: Vec<_> = solution
                .iter()
                .enumerate()
                .filter(|&(_, &n)| n == digit)
                .map(|(i, _)| i as u32)
                .collect();
            let outcome = game.set_cells(&cells, digit, now).unwrap();
            if outcome.snapshot.completed {
                return outcome;
            }
        }
        panic!("The daily board did not complete");
    }

    #[test]
    fn daily_date_rolls_at_seven_utc_across_leap_day_and_year_end() {
        for (reset, before, after) in [
            (START.unix_ms, "2024-02-28", "2024-02-29"),
            (1_709_276_400_000, "2024-02-29", "2024-03-01"),
            (1_798_786_800_000, "2026-12-31", "2027-01-01"),
            (4_107_567_600_000, "2100-02-28", "2100-03-01"),
        ] {
            assert_eq!(daily_date(reset - 1).unwrap(), before);
            assert_eq!(daily_date(reset).unwrap(), after);
        }
        let end = 253_402_300_800_000 + RESET_OFFSET_MS;
        assert_eq!(daily_date(RESET_OFFSET_MS).unwrap(), "1970-01-01");
        assert_eq!(daily_date(end - 1).unwrap(), "9999-12-31");
        for timestamp in [i64::MIN, RESET_OFFSET_MS - 1, end, i64::MAX] {
            assert!(matches!(
                daily_date(timestamp),
                Err(GameError::InvalidParams(_))
            ));
        }
        assert_eq!(
            daily_game_id(START.unix_ms).unwrap(),
            "13x9#filling-daily-v1-2024-02-29"
        );
    }

    #[test]
    fn sleep_and_clock_rollback_never_reduce_elapsed_time() {
        let mut game = start(START);
        let rollback = ClockSample {
            unix_ms: START.unix_ms - 1,
            monotonic_ms: 0,
        };
        assert_eq!(game.daily_status(rollback).unwrap().elapsed_ms, 0);
        let asleep = ClockSample {
            monotonic_ms: 101,
            ..later(500)
        };
        assert_eq!(game.snapshot(asleep).daily.unwrap().elapsed_ms, 500);
        assert_eq!(game.daily_status(rollback).unwrap().elapsed_ms, 500);
        let running = ClockSample {
            monotonic_ms: 801,
            ..rollback
        };
        assert_eq!(game.daily_status(running).unwrap().elapsed_ms, 701);
        assert_eq!(game.undo(START).snapshot.daily.unwrap().elapsed_ms, 701);
        game.redo(later(750));
        assert_eq!(game.daily_status(START).unwrap().elapsed_ms, 750);
    }

    #[test]
    fn the_first_completion_freezes_the_result_even_after_undo() {
        let mut game = start(START);
        let win = finish(&mut game, later(103));
        assert!(win.solved_now);
        assert_eq!(
            win.daily_result.unwrap(),
            DailyResult {
                date: "2024-02-29".into(),
                elapsed_ms: 110,
                assisted: false,
                rankable: true,
                practice: false,
            }
        );
        let final_status = win.snapshot.daily.unwrap();
        assert!(final_status.completed);
        assert_eq!(final_status.elapsed_ms, 110);
        let undo = game.undo(later(400));
        assert!(!undo.snapshot.completed && undo.daily_result.is_none());
        assert_eq!(undo.snapshot.daily.unwrap(), final_status);
        assert!(game.redo(later(500)).daily_result.is_none());
        game.undo(later(600));
        assert!(finish(&mut game, later(700)).daily_result.is_none());
        assert!(game.solve(later(800)).unwrap().daily_result.is_none());
        assert_eq!(game.daily_status(later(900)).unwrap(), final_status);
        let json: serde_json::Value = serde_json::from_str(&game.autosave(later(900))).unwrap();
        assert!(json["daily"].is_null());
    }

    #[test]
    fn assistance_survives_undo_and_retries_clear_history() {
        let mut game = start(START);
        assert!(game.daily_status(START).unwrap().ranked);
        let run = game.hint(&[], None, later(10)).unwrap().snapshot.daily;
        assert!(run.is_some_and(|run| run.assisted && !run.ranked));
        game.undo(later(20));
        game.redo(later(30));
        game.undo(later(40));
        let manual = finish(&mut game, later(50)).daily_result.unwrap();
        assert!(manual.assisted && !manual.rankable);
        let retry = game
            .start_daily(BOARD.clone(), later(100))
            .unwrap()
            .snapshot;
        assert!(!retry.can_undo && !retry.can_redo);
        let run = retry.daily.unwrap();
        assert!(!run.assisted && !run.completed);
        assert_eq!(run.elapsed_ms, 0);
        let solved = game.solve(later(101)).unwrap().daily_result.unwrap();
        assert!(solved.assisted && !solved.rankable);
        assert_eq!(solved.elapsed_ms, 10);
        game.start_daily(BOARD.clone(), later(200)).unwrap();
        let win = finish(&mut game, later(200)).daily_result.unwrap();
        assert!(win.practice && !win.rankable);
        assert_eq!(win.elapsed_ms, 10);
    }

    #[test]
    fn only_the_first_run_of_a_day_is_ranked() {
        const DAY: u64 = MAX_ELAPSED_MS;
        let mut game = start(START);
        game.set_cells(&[0, 1, 2], 9, later(10)).unwrap();
        let kept = game.start_daily(BOARD.clone(), later(20)).unwrap().snapshot;
        assert!(kept.can_undo, "Starting again must not end the ranked run");
        assert_eq!(kept.daily.unwrap().elapsed_ms, 20);

        // Leaving the run uses it up, whatever comes in between.
        game.replace(NewBoard::from_id("9x7#other").unwrap(), later(30));
        let other = NewBoard::from_id("9x7#saved").unwrap();
        game.switch_to(Game::import_save(&Game::new(other).export_save()).unwrap());
        let mut game = Game::restore(&game.autosave(later(40)), later(50)).unwrap();
        let run = game.start_daily(BOARD.clone(), later(60)).unwrap().snapshot;
        assert!(run.daily.is_some_and(|run| run.practice && !run.ranked));
        let mut game = Game::restore(&game.autosave(later(70)), later(80)).unwrap();
        let result = finish(&mut game, later(90)).daily_result.unwrap();
        assert!(result.practice && !result.rankable && !result.assisted);

        // The next day has its own run. Turning the clock back does not renew the last one.
        let next = NewBoard::daily(later(DAY).unix_ms).unwrap();
        let run = game.start_daily(next, later(DAY)).unwrap().snapshot;
        assert!(run.daily.unwrap().ranked);
        let run = game.start_daily(BOARD.clone(), later(100)).unwrap();
        assert!(run.snapshot.daily.unwrap().practice);
    }

    #[test]
    fn seeing_the_board_before_the_clock_starts_uses_the_ranked_run() {
        let peek = Game::new(NewBoard::from_id("9x7#x").unwrap());
        let restored = |game: &Game| Game::restore(&game.autosave(START), START).unwrap();
        let mut opened = restored(&peek);
        opened.replace(BOARD.clone(), START);
        let mut imported = restored(&peek);
        imported.switch_to(Game::import_save(&start(START).export_save()).unwrap());
        // An autosave from before ranked runs were limited has no list of days.
        let text = start(START).autosave(START);
        let mut json: serde_json::Value = serde_json::from_str(&text).unwrap();
        json.as_object_mut().unwrap().remove("seen_days");
        json["daily"] = serde_json::Value::Null;
        let old = Game::restore(&json.to_string(), START).unwrap();
        for mut game in [opened, imported, old] {
            let run = game.start_daily(BOARD.clone(), START).unwrap().snapshot;
            assert!(run.daily.unwrap().practice);
        }
    }

    #[test]
    fn a_shared_daily_board_uses_the_ranked_run_but_other_boards_do_not() {
        let ranked_after = |open: &dyn Fn(&mut Game)| {
            let mut game = Game::new(NewBoard::from_id("9x7#x").unwrap());
            open(&mut game);
            game.replace(NewBoard::from_id("9x7#y").unwrap(), START);
            let mut game = Game::restore(&game.autosave(START), START).unwrap();
            let run = game.start_daily(BOARD.clone(), START).unwrap().snapshot;
            run.daily.unwrap().ranked
        };
        // What Share game ID sends, which has no seed.
        let shared = start(START).snapshot(START).game_id;
        let shared = NewBoard::from_id(&shared).unwrap();
        assert!(!ranked_after(&|game| {
            game.replace(shared.clone(), START);
        }));
        let save = Game::new(shared.clone()).export_save();
        assert!(!ranked_after(&|game| {
            game.switch_to(Game::import_save(&save).unwrap());
        }));
        let other = Game::new(NewBoard::from_id("13x9#other").unwrap());
        let other = NewBoard::from_id(&other.snapshot(START).game_id).unwrap();
        assert!(ranked_after(&|game| {
            game.replace(other.clone(), START);
        }));
    }

    #[test]
    fn a_failed_hint_and_an_unchanged_solve_do_not_count_as_assistance() {
        let mut board = BOARD.clone();
        let clues = parse_desc(&board.params, &board.desc).unwrap();
        board.desc = crate::grid::encode_desc(&solver::solve(&clues, &board.params).unwrap());
        let mut game = Game::new(BOARD.clone());
        game.start_daily(board, START).unwrap();
        assert_eq!(game.hint(&[], None, START), Err(GameError::NoHint));
        assert!(!game.solve(START).unwrap().snapshot.daily.unwrap().assisted);
    }

    #[test]
    fn changing_period_disables_ranking_and_rounded_timeout_drops_the_run() {
        let mut game = start(later(MAX_ELAPSED_MS - 10));
        let reset = later(MAX_ELAPSED_MS);
        let late = finish(&mut game, reset).daily_result.unwrap();
        assert!(!late.assisted && !late.rankable);
        assert_eq!(
            game.start_daily(BOARD.clone(), reset),
            Err(GameError::DailyExpired)
        );
        assert!(game.daily_status(reset).is_none());
        game.start_daily(BOARD.clone(), START).unwrap();
        let expired = finish(&mut game, later(MAX_ELAPSED_MS - 9));
        assert!(expired.snapshot.completed && expired.snapshot.daily.is_none());
        assert!(expired.daily_result.is_none());
        let under = finish(&mut start(START), later(MAX_ELAPSED_MS - 10))
            .daily_result
            .unwrap();
        assert!(under.rankable);
        assert_eq!(under.elapsed_ms, MAX_ELAPSED_MS - 10);
    }

    #[test]
    fn replacing_or_importing_ends_a_run_and_daily_start_drops_both_directions() {
        let mut game = start(START);
        assert!(
            Game::import_save(&game.export_save())
                .unwrap()
                .daily_status(START)
                .is_none()
        );
        assert!(game.replace(BOARD.clone(), START).snapshot.daily.is_none());
        let old = game.undo(START).snapshot;
        assert!(old.daily.is_none() && old.can_redo);
        let retry = game.start_daily(BOARD.clone(), START).unwrap().snapshot;
        assert!(!retry.can_undo && !retry.can_redo);
        game.replace(BOARD.clone(), START);
        game.start_daily(BOARD.clone(), START).unwrap();
        assert!(!game.undo(START).snapshot.can_undo);
        assert!(game.daily_status(START).is_some());
    }

    #[test]
    fn autosave_rebuilds_monotonic_time_from_wall_age_after_a_relaunch() {
        let mut game = start(START);
        game.hint(&[], None, later(100)).unwrap();
        game.undo(later(110));
        let text = game.autosave(later(140));
        let json: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(
            json["daily"],
            serde_json::json!({
                "date":"2024-02-29", "game_id":"13x9#filling-daily-v1-2024-02-29",
                "started_wall":START.unix_ms, "elapsed_ms":140, "assisted":true,
                "practice":false,
            })
        );
        let relaunch = ClockSample {
            monotonic_ms: 3,
            ..later(500)
        };
        let mut restored = Game::restore(&text, relaunch).unwrap();
        assert_eq!(restored.export_save(), game.export_save());
        let status = restored.daily_status(relaunch).unwrap();
        assert!(status.assisted && !status.completed);
        assert_eq!(status.elapsed_ms, 500);
        let backwards = ClockSample {
            monotonic_ms: 20,
            ..later(200)
        };
        assert_eq!(restored.daily_status(backwards).unwrap().elapsed_ms, 517);
        assert!(
            !finish(&mut restored, backwards)
                .daily_result
                .unwrap()
                .rankable
        );
        let early = Game::restore(&text, later(10)).unwrap();
        assert_eq!(early.daily_status(later(10)).unwrap().elapsed_ms, 140);
        assert_eq!(early.daily_status(later(30)).unwrap().elapsed_ms, 160);
    }

    #[test]
    fn invalid_attempt_metadata_keeps_the_board_as_free_play() {
        let game = start(START);
        let text = game.autosave(later(100));
        for now in [
            START,
            later(MAX_ELAPSED_MS),
            ClockSample {
                unix_ms: i64::MIN,
                ..START
            },
        ] {
            let restored = Game::restore(&text, now).unwrap();
            assert!(restored.daily_status(now).is_none());
            assert_eq!(restored.export_save(), game.export_save());
        }
        for (old, new) in [
            ("\"date\":\"2024-02-29\"", "\"date\":\"2024-02-28\""),
            ("13x9#filling", "13x9#another"),
            ("filling-daily-v1-", "another-daily-v1-"),
            ("PARAMS  :4:13x9", "PARAMS  :4:12x9"),
            ("CPARAMS :4:13x9", "CPARAMS :4:9x13"),
        ] {
            let changed = text.replacen(old, new, 1);
            let restored = Game::restore(&changed, later(200)).unwrap();
            assert!(restored.daily_status(later(200)).is_none(), "{old}");
        }
    }
}
