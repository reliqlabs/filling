//! `filling-core` for Swift and Kotlin. Types are copied across the boundary; all
//! rules stay in the core.

use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Instant;

use filling_core as core;

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum FillingError {
    #[error("{0}")]
    InvalidParams(core::GameError),
    #[error("{0}")]
    InvalidId(core::GameError),
    #[error("{0}")]
    InvalidSave(core::GameError),
    #[error("{0}")]
    InvalidMove(core::GameError),
    #[error("{0}")]
    NoHint(core::GameError),
    #[error("{0}")]
    NoSolution(core::GameError),
    #[error("{0}")]
    DailyExpired(core::GameError),
}

impl From<core::GameError> for FillingError {
    fn from(error: core::GameError) -> Self {
        use core::GameError::*;
        match error {
            InvalidParams(_) => Self::InvalidParams(error),
            InvalidId(_) => Self::InvalidId(error),
            InvalidSave(_) => Self::InvalidSave(error),
            InvalidMove => Self::InvalidMove(error),
            NoHint => Self::NoHint(error),
            NoSolution => Self::NoSolution(error),
            DailyExpired => Self::DailyExpired(error),
        }
    }
}

#[derive(Clone, Copy, uniffi::Record)]
pub struct Params {
    pub width: u32,
    pub height: u32,
    /// Allow a region that shows none of its numbers at the start.
    pub allow_clueless_regions: bool,
}

/// Both clocks at one moment. `monotonic_ms` must keep counting while the device sleeps.
#[derive(Clone, Copy, uniffi::Record)]
pub struct ClockSample {
    pub unix_ms: i64,
    pub monotonic_ms: u64,
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum CellState {
    /// Blank, or part of a region that can still grow to its number.
    Open,
    /// The region has exactly as many cells as its number.
    Complete,
    /// The region is too big, or too small with no blank cell beside it.
    Error,
}

#[derive(Clone, Copy, uniffi::Record)]
pub struct Cell {
    /// 1 to 9, or 0 for blank.
    pub value: u8,
    pub is_clue: bool,
    pub state: CellState,
    /// Draw a thick line on this side. Always set on the outer edge.
    pub wall_right: bool,
    pub wall_below: bool,
}

#[derive(uniffi::Record)]
pub struct DailyStatus {
    pub date: String,
    pub elapsed_ms: u64,
    pub assisted: bool,
    pub completed: bool,
    /// The day's board had already been shown before this run.
    pub practice: bool,
    /// This run can still be ranked. A day has only one, so ask before giving it up.
    pub ranked: bool,
}

/// Reported once, by the move that finishes a daily run.
#[derive(uniffi::Record)]
pub struct DailyResult {
    pub date: String,
    /// A multiple of 10.
    pub elapsed_ms: u64,
    pub assisted: bool,
    /// Only submit the time to a leaderboard if this is set.
    pub rankable: bool,
    pub practice: bool,
}

#[derive(uniffi::Record)]
pub struct Snapshot {
    pub params: Params,
    /// Row-major, `width * height` cells.
    pub cells: Vec<Cell>,
    pub completed: bool,
    pub can_undo: bool,
    pub can_redo: bool,
    pub game_id: String,
    pub seed_id: Option<String>,
    pub daily: Option<DailyStatus>,
}

#[derive(uniffi::Record)]
pub struct Outcome {
    pub snapshot: Snapshot,
    /// This call completed the board without Hint or Solve.
    pub solved_now: bool,
    pub daily_result: Option<DailyResult>,
}

impl From<Params> for core::Params {
    fn from(p: Params) -> Self {
        Self {
            width: p.width,
            height: p.height,
            allow_clueless_regions: p.allow_clueless_regions,
        }
    }
}

impl From<ClockSample> for core::ClockSample {
    fn from(c: ClockSample) -> Self {
        Self {
            unix_ms: c.unix_ms,
            monotonic_ms: c.monotonic_ms,
        }
    }
}

impl From<core::DailyStatus> for DailyStatus {
    fn from(d: core::DailyStatus) -> Self {
        Self {
            date: d.date,
            elapsed_ms: d.elapsed_ms,
            assisted: d.assisted,
            completed: d.completed,
            practice: d.practice,
            ranked: d.ranked,
        }
    }
}

impl From<core::Snapshot> for Snapshot {
    fn from(s: core::Snapshot) -> Self {
        let cell = |c: core::Cell| Cell {
            value: c.value,
            is_clue: c.is_clue,
            state: match c.state {
                core::CellState::Open => CellState::Open,
                core::CellState::Complete => CellState::Complete,
                core::CellState::Error => CellState::Error,
            },
            wall_right: c.wall_right,
            wall_below: c.wall_below,
        };
        Self {
            params: Params {
                width: s.params.width,
                height: s.params.height,
                allow_clueless_regions: s.params.allow_clueless_regions,
            },
            cells: s.cells.into_iter().map(cell).collect(),
            completed: s.completed,
            can_undo: s.can_undo,
            can_redo: s.can_redo,
            game_id: s.game_id,
            seed_id: s.seed_id,
            daily: s.daily.map(Into::into),
        }
    }
}

impl From<core::Outcome> for Outcome {
    fn from(o: core::Outcome) -> Self {
        Self {
            snapshot: o.snapshot.into(),
            solved_now: o.solved_now,
            daily_result: o.daily_result.map(|r| DailyResult {
                date: r.date,
                elapsed_ms: r.elapsed_ms,
                assisted: r.assisted,
                rankable: r.rankable,
                practice: r.practice,
            }),
        }
    }
}

/// The daily date (`YYYY-MM-DD`) at `unix_ms`. It changes at 07:00 UTC.
#[uniffi::export]
pub fn daily_date(unix_ms: i64) -> Result<String, FillingError> {
    Ok(core::daily_date(unix_ms)?)
}

/// One game on screen. Methods that make a board can take seconds for a big grid, so
/// call them off the main thread. They only lock the game once the board is ready.
#[derive(uniffi::Object)]
pub struct Session {
    game: Mutex<core::Game>,
}

impl Session {
    fn game(&self) -> MutexGuard<'_, core::Game> {
        self.game
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn wrap(game: core::Game) -> Arc<Self> {
        Arc::new(Self {
            game: Mutex::new(game),
        })
    }
}

#[uniffi::export]
impl Session {
    /// `seed` is any text. The same params and seed always give the same board.
    #[uniffi::constructor]
    pub fn new(params: Params, seed: String) -> Result<Arc<Self>, FillingError> {
        Ok(Self::wrap(core::Game::new(core::NewBoard::generate(
            params.into(),
            &seed,
        )?)))
    }

    /// Reopens what `autosave` returned.
    #[uniffi::constructor]
    pub fn restore(autosave: String, now: ClockSample) -> Result<Arc<Self>, FillingError> {
        Ok(Self::wrap(core::Game::restore(&autosave, now.into())?))
    }

    pub fn autosave(&self, now: ClockSample) -> String {
        self.game().autosave(now.into())
    }

    pub fn new_game(
        &self,
        params: Params,
        seed: String,
        now: ClockSample,
    ) -> Result<Outcome, FillingError> {
        let board = core::NewBoard::generate(params.into(), &seed)?;
        Ok(self.game().replace(board, now.into()).into())
    }

    /// Opens `13x9#seed` or `13x9:description`.
    pub fn open_id(&self, id: String, now: ClockSample) -> Result<Outcome, FillingError> {
        let board = core::NewBoard::from_id(&id)?;
        Ok(self.game().replace(board, now.into()).into())
    }

    /// Starts today's daily run. Only the day's first is ranked. Later ones are practice, and
    /// a ranked run in progress carries on.
    pub fn start_daily(&self, mut now: ClockSample) -> Result<Outcome, FillingError> {
        let began = Instant::now();
        let board = core::NewBoard::daily(now.unix_ms)?;
        // The run starts when the board is ready.
        let spent = began.elapsed().as_millis() as u64;
        now.unix_ms += spent as i64;
        now.monotonic_ms += spent;
        Ok(self.game().start_daily(board, now.into())?.into())
    }

    /// Sets cells to 1 to 9, or clears them with 0. Clues among `cells` are skipped.
    pub fn set_cells(
        &self,
        cells: Vec<u32>,
        value: u8,
        now: ClockSample,
    ) -> Result<Outcome, FillingError> {
        Ok(self.game().set_cells(&cells, value, now.into())?.into())
    }

    /// Fills one wrong or blank cell: the first in `selection`, else `cursor`, else the
    /// first on the board.
    pub fn hint(
        &self,
        selection: Vec<u32>,
        cursor: Option<u32>,
        now: ClockSample,
    ) -> Result<Outcome, FillingError> {
        Ok(self.game().hint(&selection, cursor, now.into())?.into())
    }

    pub fn solve(&self, now: ClockSample) -> Result<Outcome, FillingError> {
        Ok(self.game().solve(now.into())?.into())
    }

    pub fn undo(&self, now: ClockSample) -> Outcome {
        self.game().undo(now.into()).into()
    }

    pub fn redo(&self, now: ClockSample) -> Outcome {
        self.game().redo(now.into()).into()
    }

    /// Clears the board, as a move that can be undone. The clock of a daily run keeps going, so
    /// to start a practice run again use `start_daily`.
    pub fn restart(&self, now: ClockSample) -> Outcome {
        self.game().restart(now.into()).into()
    }

    pub fn snapshot(&self, now: ClockSample) -> Snapshot {
        self.game().snapshot(now.into()).into()
    }

    /// Cheap enough to call several times a second for a timer.
    pub fn daily_status(&self, now: ClockSample) -> Option<DailyStatus> {
        self.game().daily_status(now.into()).map(Into::into)
    }

    pub fn export_save(&self) -> Vec<u8> {
        self.game().export_save()
    }

    /// Opens a `.sav` file. On error the current game is unchanged.
    pub fn import_save(&self, bytes: Vec<u8>, now: ClockSample) -> Result<Snapshot, FillingError> {
        let opened = core::Game::import_save(&bytes)?;
        let mut game = self.game();
        game.switch_to(opened);
        Ok(game.snapshot(now.into()).into())
    }
}
