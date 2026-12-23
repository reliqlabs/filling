//! The rules of Filling: board generation, solving, moves, saved games and the
//! daily challenge. A port of `vendor/puzzles`, which stays the reference: the
//! same game ID must always give the same board.

mod daily;
mod game;
mod generator;
mod grid;
mod rng;
mod save;
mod solver;

pub use daily::{DailyResult, DailyStatus, daily_date, daily_game_id};
pub use game::{Cell, CellState, Game, NewBoard, Outcome, Snapshot};
pub use grid::Params;

/// Both clocks at one moment. Elapsed time uses the larger of the two deltas, so
/// neither sleep nor a clock set backwards shortens a daily run.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ClockSample {
    pub unix_ms: i64,
    pub monotonic_ms: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
pub enum GameError {
    #[error("{0}")]
    InvalidParams(&'static str),
    #[error("{0}")]
    InvalidId(&'static str),
    #[error("{0}")]
    InvalidSave(&'static str),
    #[error("That square cannot be changed")]
    InvalidMove,
    #[error("No hint available")]
    NoHint,
    #[error("No solution found")]
    NoSolution,
    #[error("Daily challenge expired. Start today's run.")]
    DailyExpired,
}
