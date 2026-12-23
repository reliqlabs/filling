//! A game in progress: moves, history, and what to draw.

use std::fmt::Write;

use crate::daily::{Attempt, GAME_ID_PREFIX};
use crate::grid::{OUTSIDE, Regions, neighbors, parse_desc};
use crate::{ClockSample, DailyResult, DailyStatus, GameError, Params, daily_date, daily_game_id};
use crate::{generator, save, solver};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CellState {
    /// Blank, or part of a region that can still grow to its number.
    Open,
    /// The region has exactly as many cells as its number.
    Complete,
    /// The region is too big, or too small with no blank cell beside it.
    Error,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Cell {
    /// 1 to 9, or 0 for blank.
    pub value: u8,
    pub is_clue: bool,
    pub state: CellState,
    /// Draw a thick line on this side. Always set on the outer edge.
    pub wall_right: bool,
    pub wall_below: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Snapshot {
    pub params: Params,
    /// Row-major, `width * height` cells.
    pub cells: Vec<Cell>,
    pub completed: bool,
    pub can_undo: bool,
    pub can_redo: bool,
    /// `13x9:description`
    pub game_id: String,
    /// `13x9#seed`, if the board came from a seed.
    pub seed_id: Option<String>,
    pub daily: Option<DailyStatus>,
}

/// What a call changed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Outcome {
    pub snapshot: Snapshot,
    /// This call completed the board without Hint or Solve.
    pub solved_now: bool,
    pub daily_result: Option<DailyResult>,
}

/// A board that is ready to play. Making one can take seconds for a big grid, so it
/// is separate from `Game`: callers can generate without holding the game.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NewBoard {
    pub(crate) params: Params,
    pub(crate) desc: String,
    pub(crate) seed: Option<String>,
}

impl NewBoard {
    pub fn generate(params: Params, seed: &str) -> Result<Self, GameError> {
        if seed.contains('\0') {
            return Err(GameError::InvalidId("A seed cannot contain a null byte"));
        }
        let desc = generator::generate(&params, seed.as_bytes())?;
        Ok(Self {
            params,
            desc,
            seed: Some(seed.to_owned()),
        })
    }

    /// From `params#seed` or `params:description`.
    pub fn from_id(id: &str) -> Result<Self, GameError> {
        let split = id
            .find(['#', ':'])
            .ok_or(GameError::InvalidId("Missing # or :"))?;
        let params =
            Params::parse(&id[..split]).map_err(|_| GameError::InvalidId("Invalid grid size"))?;
        let text = &id[split + 1..];
        if id.as_bytes()[split] == b'#' {
            return Self::generate(params, text);
        }
        parse_desc(&params, text).map_err(|_| GameError::InvalidId("Invalid board description"))?;
        Ok(Self {
            params,
            desc: text.to_owned(),
            seed: None,
        })
    }

    /// Today's daily board.
    pub fn daily(unix_ms: i64) -> Result<Self, GameError> {
        Self::from_id(&daily_game_id(unix_ms)?)
    }
}

pub(crate) struct Puzzle {
    pub params: Params,
    pub cparams: Params,
    pub desc: String,
    pub privdesc: Option<String>,
    pub seed: Option<Vec<u8>>,
    pub aux: Option<Vec<u8>>,
}

impl Puzzle {
    fn seed_id(&self) -> Option<String> {
        let seed = std::str::from_utf8(self.seed.as_deref()?).ok()?;
        Some(format!("{}#{seed}", self.cparams))
    }

    fn initial_clues(&self) -> Result<Vec<u8>, GameError> {
        parse_desc(
            &self.cparams,
            self.privdesc.as_deref().unwrap_or(&self.desc),
        )
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Kind {
    Move,
    Solve,
    Restart,
}

struct Change {
    cell: u16,
    before: u8,
    after: u8,
    old_clue: u8,
}

#[derive(Clone, Copy, Default)]
struct Flags {
    completed: bool,
    cheated: bool,
}

pub(crate) struct Step {
    pub kind: Kind,
    pub text: String,
    changes: Vec<Change>,
    flags: Flags,
}

pub(crate) struct History {
    pub puzzle: Puzzle,
    pub moves: Vec<Step>,
    pub pos: usize,
    clues: Vec<u8>,
    values: Vec<u8>,
}

// execute_move uses strtol with base 0 for both indices and values.
fn number(text: &str) -> Result<usize, GameError> {
    let text = text.trim_ascii_start();
    let negative = text.starts_with('-');
    let text = text.strip_prefix(['+', '-']).unwrap_or(text);
    let (digits, radix) = if text.starts_with("0x") || text.starts_with("0X") {
        (&text[2..], 16)
    } else if text.starts_with('0') {
        (text, 8)
    } else {
        (text, 10)
    };
    if digits.starts_with('+') {
        return Err(GameError::InvalidMove);
    }
    let value = usize::from_str_radix(digits, radix).map_err(|_| GameError::InvalidMove)?;
    if negative && value != 0 {
        return Err(GameError::InvalidMove);
    }
    Ok(value)
}

impl History {
    pub(crate) fn new(puzzle: Puzzle) -> Result<Self, GameError> {
        let clues = puzzle.initial_clues()?;
        Ok(Self {
            puzzle,
            moves: Vec::new(),
            pos: 0,
            values: clues.clone(),
            clues,
        })
    }

    fn flags(&self) -> Flags {
        self.moves[..self.pos]
            .last()
            .map_or(Flags::default(), |step| step.flags)
    }

    fn complete(&self) -> bool {
        if self.values.contains(&0) {
            return false;
        }
        let regions = Regions::of(&self.values, self.puzzle.cparams.width as usize);
        self.values
            .iter()
            .enumerate()
            .all(|(i, &n)| regions.size(i) == n as usize)
    }

    // The saved move string, not its record key, controls cheating and edits to clues.
    pub(crate) fn execute(&mut self, kind: Kind, text: String) -> Result<bool, GameError> {
        let mut changes = Vec::new();
        let mut change = |i: usize, after: u8| {
            if self.values[i] != after || (kind == Kind::Restart && self.clues[i] != after) {
                changes.push(Change {
                    cell: i as u16,
                    before: self.values[i],
                    after,
                    old_clue: self.clues[i],
                });
            }
        };
        let mut flags = self.flags();
        if kind == Kind::Restart {
            let clues = parse_desc(&self.puzzle.cparams, &text)?;
            for (i, value) in clues.into_iter().enumerate() {
                change(i, value);
            }
            flags = Flags::default();
        } else {
            let body = text.strip_prefix('H').unwrap_or(&text);
            flags.cheated |= text.starts_with('H') || body.starts_with('s');
            if let Some(solution) = body.strip_prefix('s') {
                if solution.len() != self.values.len()
                    || !solution.bytes().all(|b| b.is_ascii_digit())
                {
                    return Err(GameError::InvalidMove);
                }
                for (i, digit) in solution.bytes().enumerate() {
                    change(i, digit - b'0');
                }
            } else {
                let (indices, value) = body.split_once('_').ok_or(GameError::InvalidMove)?;
                let value = number(value)?;
                if value > 9 {
                    return Err(GameError::InvalidMove);
                }
                for index in indices.split(',') {
                    let i = number(index)?;
                    if i >= self.values.len() {
                        return Err(GameError::InvalidMove);
                    }
                    change(i, value as u8);
                }
            }
        }
        let changed = !changes.is_empty();
        self.moves.truncate(self.pos);
        self.moves.push(Step {
            kind,
            text,
            changes,
            flags,
        });
        self.seek(self.pos + 1);
        if kind != Kind::Restart && !flags.completed {
            self.moves[self.pos - 1].flags.completed = self.complete();
        }
        Ok(changed)
    }

    pub(crate) fn seek(&mut self, pos: usize) {
        while self.pos != pos {
            let forward = self.pos < pos;
            let index = if forward { self.pos } else { self.pos - 1 };
            let step = &self.moves[index];
            for change in &step.changes {
                let i = change.cell as usize;
                self.values[i] = if forward { change.after } else { change.before };
                if step.kind == Kind::Restart {
                    self.clues[i] = if forward {
                        change.after
                    } else {
                        change.old_clue
                    };
                }
            }
            self.pos = index + usize::from(forward);
        }
    }

    // draw_grid: one blank next to any member keeps the entire undersized region open.
    fn cells(&self) -> Vec<Cell> {
        let values = &self.values;
        let width = self.puzzle.cparams.width as usize;
        let regions = Regions::of(values, width);
        let mut open = vec![false; values.len()];
        for (i, &value) in values.iter().enumerate() {
            if value != 0 && regions.size(i) < value as usize {
                open[regions.root(i)] |= neighbors(i, width, values.len())
                    .into_iter()
                    .any(|j| j != OUTSIDE && values[j] == 0);
            }
        }
        values
            .iter()
            .enumerate()
            .map(|(i, &value)| {
                let size = regions.size(i);
                let state = if value == 0 || open[regions.root(i)] {
                    CellState::Open
                } else if size == value as usize {
                    CellState::Complete
                } else {
                    CellState::Error
                };
                let wall = |j| {
                    let other = values[j];
                    value != other
                        && ((value != 0 && other != 0)
                            || (value != 0 && size >= value as usize)
                            || (other != 0 && regions.size(j) >= other as usize))
                };
                Cell {
                    value,
                    is_clue: self.clues[i] != 0,
                    state,
                    wall_right: i % width + 1 == width || wall(i + 1),
                    wall_below: i + width >= values.len() || wall(i + width),
                }
            })
            .collect()
    }
}

pub struct Game {
    current: History,
    previous: Option<History>,
    next: Option<History>,
    daily: Option<Attempt>,
    /// Dates whose daily board has been shown, which uses up their ranked run. A shared board
    /// has no seed to tell its date, so its description is kept instead.
    seen_days: Vec<String>,
}

impl Game {
    pub fn new(board: NewBoard) -> Self {
        let puzzle = Puzzle {
            params: board.params,
            cparams: board.params,
            desc: board.desc,
            privdesc: None,
            seed: board.seed.map(String::into_bytes),
            aux: None,
        };
        Self::from_history(History::new(puzzle).expect("NewBoard has a validated description"))
    }

    fn from_history(current: History) -> Self {
        Self {
            current,
            previous: None,
            next: None,
            daily: None,
            seen_days: Vec::new(),
        }
    }

    /// Shows another game but keeps the record of used ranked runs. Returns the old game.
    pub fn switch_to(&mut self, mut game: Self) -> Self {
        game.seen_days = std::mem::take(&mut self.seen_days);
        game.note_day();
        std::mem::replace(self, game)
    }

    fn note_day(&mut self) {
        let puzzle = &self.current.puzzle;
        let id = puzzle.seed_id();
        let day = match &id {
            Some(id) => id
                .strip_prefix(GAME_ID_PREFIX)
                .filter(|date| date.len() == 10),
            None => matches!((puzzle.cparams.width, puzzle.cparams.height), (13, 9))
                .then_some(&*puzzle.desc),
        };
        let Some(day) = day.map(str::to_owned) else {
            return;
        };
        if !self.seen_days.contains(&day) {
            if self.seen_days.len() == 31 {
                self.seen_days.remove(0);
            }
            self.seen_days.push(day);
        }
    }

    fn outcome(&self, now: ClockSample) -> Outcome {
        Outcome {
            snapshot: self.snapshot(now),
            solved_now: false,
            daily_result: None,
        }
    }

    fn play(&mut self, kind: Kind, text: String, now: ClockSample) -> Result<Outcome, GameError> {
        let before = self.current.flags();
        let assistance = kind == Kind::Solve || text.starts_with('H');
        let changed = self.current.execute(kind, text)?;
        self.next = None;
        let after = self.current.flags();
        let daily_result =
            Attempt::played(&mut self.daily, now, changed && assistance, after.completed);
        Ok(Outcome {
            snapshot: self.snapshot(now),
            solved_now: !before.completed && after.completed && !before.cheated && !after.cheated,
            daily_result,
        })
    }

    /// Starts another board and ends any daily run. Undo can return to the old game
    /// if both have the same params.
    pub fn replace(&mut self, board: NewBoard, now: ClockSample) -> Outcome {
        let mut old = self.switch_to(Self::new(board));
        if old.current.puzzle.params == self.current.puzzle.params
            && old.current.puzzle.cparams == self.current.puzzle.cparams
        {
            old.current.moves.truncate(old.current.pos);
            self.previous = Some(old.current);
        }
        self.outcome(now)
    }

    /// Starts a timed run on `board`, with no way to undo to the previous game. Only the
    /// day's first run can be ranked, so a ranked run in progress carries on instead.
    /// Fails if `board` is not the daily board at `now`.
    pub fn start_daily(&mut self, board: NewBoard, now: ClockSample) -> Result<Outcome, GameError> {
        if self.daily_status(now).is_some_and(|run| run.ranked) {
            return Ok(self.outcome(now));
        }
        self.daily = None;
        let date = daily_date(now.unix_ms)?;
        if !board.seed.as_ref().is_some_and(|seed| {
            format!("{}#{seed}", board.params) == format!("{GAME_ID_PREFIX}{date}")
        }) {
            return Err(GameError::DailyExpired);
        }
        let practice = [&date, &board.desc]
            .iter()
            .any(|day| self.seen_days.contains(day));
        self.switch_to(Self::new(board));
        self.daily = Some(Attempt::begin(date, practice, now));
        Ok(self.outcome(now))
    }

    /// Sets cells to 1 to 9, or clears them with 0. Clues among `cells` are skipped.
    pub fn set_cells(
        &mut self,
        cells: &[u32],
        value: u8,
        now: ClockSample,
    ) -> Result<Outcome, GameError> {
        let history = &self.current;
        if value > 9 || cells.iter().any(|&i| i as usize >= history.values.len()) {
            return Err(GameError::InvalidMove);
        }
        let Params { width, height, .. } = history.puzzle.cparams;
        let limit = if width == 2 && height == 2 {
            3
        } else {
            width.max(height)
        };
        if value as u32 > limit {
            return Ok(self.outcome(now));
        }
        let mut indices: Vec<_> = cells
            .iter()
            .copied()
            .filter(|&i| history.clues[i as usize] == 0 && history.values[i as usize] != value)
            .collect();
        if indices.is_empty() {
            return Ok(self.outcome(now));
        }
        indices.sort_unstable();
        indices.dedup();
        let mut text = String::new();
        for i in indices {
            if !text.is_empty() {
                text.push(',');
            }
            write!(text, "{i}").unwrap();
        }
        write!(text, "_{value}").unwrap();
        self.play(Kind::Move, text, now)
    }

    /// Fills one wrong or blank cell: the first in `selection`, else `cursor`, else the
    /// first on the board.
    pub fn hint(
        &mut self,
        selection: &[u32],
        cursor: Option<u32>,
        now: ClockSample,
    ) -> Result<Outcome, GameError> {
        let history = &self.current;
        if selection
            .iter()
            .chain(cursor.iter())
            .any(|&i| i as usize >= history.values.len())
        {
            return Err(GameError::InvalidMove);
        }
        let solution =
            solver::solve(&history.clues, &history.puzzle.cparams).ok_or(GameError::NoHint)?;
        let wrong = |&i: &usize| history.clues[i] == 0 && history.values[i] != solution[i];
        let target = selection
            .iter()
            .map(|&i| i as usize)
            .filter(wrong)
            .min()
            .or_else(|| cursor.map(|i| i as usize).filter(wrong))
            .or_else(|| (0..solution.len()).find(wrong))
            .ok_or(GameError::NoHint)?;
        self.play(Kind::Move, format!("H{target}_{}", solution[target]), now)
    }

    pub fn solve(&mut self, now: ClockSample) -> Result<Outcome, GameError> {
        let puzzle = &self.current.puzzle;
        let text = if let Some(aux) = &puzzle.aux {
            std::str::from_utf8(aux)
                .map_err(|_| GameError::NoSolution)?
                .to_owned()
        } else {
            let solution = solver::solve(&puzzle.initial_clues()?, &puzzle.cparams)
                .ok_or(GameError::NoSolution)?;
            let mut text = String::with_capacity(solution.len() + 1);
            text.push('s');
            text.extend(solution.into_iter().map(|n| char::from(b'0' + n)));
            text
        };
        self.play(Kind::Solve, text, now)
            .map_err(|_| GameError::NoSolution)
    }

    /// Does nothing if there is nothing to undo.
    pub fn undo(&mut self, now: ClockSample) -> Outcome {
        if self.current.pos != 0 {
            self.current.seek(self.current.pos - 1);
        } else if let Some(previous) = self.previous.take() {
            self.next = Some(std::mem::replace(&mut self.current, previous));
        }
        self.outcome(now)
    }

    pub fn redo(&mut self, now: ClockSample) -> Outcome {
        if self.current.pos < self.current.moves.len() {
            self.current.seek(self.current.pos + 1);
        } else if let Some(next) = self.next.take() {
            self.previous = Some(std::mem::replace(&mut self.current, next));
        }
        self.outcome(now)
    }

    /// Clears the board as an undoable move. A daily run is restarted with
    /// `start_daily` instead.
    pub fn restart(&mut self, now: ClockSample) -> Outcome {
        if self.current.pos == 0 {
            return self.outcome(now);
        }
        self.play(Kind::Restart, self.current.puzzle.desc.clone(), now)
            .expect("The public description was validated on load")
    }

    pub fn snapshot(&self, now: ClockSample) -> Snapshot {
        let history = &self.current;
        let puzzle = &history.puzzle;
        Snapshot {
            params: puzzle.cparams,
            cells: history.cells(),
            completed: history.flags().completed,
            can_undo: history.pos != 0 || self.previous.is_some(),
            can_redo: history.pos < history.moves.len() || self.next.is_some(),
            game_id: format!("{}:{}", puzzle.cparams, puzzle.desc),
            seed_id: puzzle.seed_id(),
            daily: self.daily_status(now),
        }
    }

    pub fn daily_status(&self, now: ClockSample) -> Option<DailyStatus> {
        self.daily.as_ref().map(|run| run.status(now))
    }

    /// A `.sav` file that `midend_deserialise` accepts.
    pub fn export_save(&self) -> Vec<u8> {
        save::encode(&self.current).into_bytes()
    }

    /// Opens a `.sav` file as an ordinary game, never as a daily run.
    pub fn import_save(bytes: &[u8]) -> Result<Self, GameError> {
        save::decode(bytes).map(Self::from_history)
    }

    /// The save plus the state of a daily run in progress, as JSON.
    pub fn autosave(&self, now: ClockSample) -> String {
        save::autosave(
            &self.current,
            self.daily.as_ref().and_then(|run| run.save(now)),
            &self.seen_days,
        )
    }

    /// Reopens an `autosave`. A daily run older than 24 hours returns as an ordinary game.
    pub fn restore(autosave: &str, now: ClockSample) -> Result<Self, GameError> {
        let (history, saved, seen_days) = save::restore(autosave)?;
        let mut game = Self::from_history(history);
        game.seen_days = seen_days;
        game.note_day();
        let puzzle = &game.current.puzzle;
        if puzzle.params == puzzle.cparams && !game.current.flags().completed {
            game.daily = saved.and_then(|run| Attempt::restore(run, &puzzle.seed_id()?, now));
        }
        Ok(game)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: ClockSample = ClockSample {
        unix_ms: 0,
        monotonic_ms: 0,
    };
    const ID: &str = "3x3:a21a321b";

    fn board(id: &str) -> NewBoard {
        NewBoard::from_id(id).unwrap()
    }

    #[test]
    fn invalid_ids_and_unresolved_clues_are_distinct() {
        for id in ["", "3x3", "#seed", "0x1:a", "2x2:abc", "3x3:a", "1x1#x\0y"] {
            assert!(
                matches!(NewBoard::from_id(id), Err(GameError::InvalidId(_))),
                "{id}"
            );
        }
        let mut game = Game::new(board("3x3:i"));
        assert_eq!(game.solve(NOW), Err(GameError::NoSolution));
        assert_eq!(game.hint(&[], None, NOW), Err(GameError::NoHint));
        assert!(!game.snapshot(NOW).can_undo);
        let seed = Game::new(board("1x1#a:b#c")).snapshot(NOW);
        assert_eq!(seed.seed_id.as_deref(), Some("1x1#a:b#c"));
        assert_eq!(seed.game_id, "1x1:1");
    }

    #[test]
    fn only_changed_editable_cells_enter_history() {
        let mut game = Game::new(board("2x2:1c"));
        let start = game.snapshot(NOW);
        assert_eq!(game.restart(NOW).snapshot, start);
        assert_eq!(game.set_cells(&[1, 4], 1, NOW), Err(GameError::InvalidMove));
        assert_eq!(game.set_cells(&[1], 10, NOW), Err(GameError::InvalidMove));
        assert_eq!(game.set_cells(&[1], 4, NOW).unwrap().snapshot, start);
        assert_eq!(game.set_cells(&[0], 2, NOW).unwrap().snapshot, start);
        game.set_cells(&[1], 3, NOW).unwrap();
        let win = game.set_cells(&[3, 0, 2, 1, 3], 3, NOW).unwrap();
        assert!(win.solved_now && win.snapshot.completed);
        assert_eq!(win.snapshot.cells[0].value, 1);
        assert!(game.export_save().ends_with(b"MOVE    :5:2,3_3\n"));
        let clear = game.set_cells(&[2], 0, NOW).unwrap();
        assert!(!clear.solved_now && clear.snapshot.completed);
        assert_eq!(game.undo(NOW).snapshot.cells[2].value, 3);
        let undone = game.undo(NOW);
        assert!(!undone.snapshot.completed && undone.snapshot.can_redo);
        assert_eq!(
            game.set_cells(&[1], 3, NOW).unwrap().snapshot,
            undone.snapshot
        );
        let redone = game.redo(NOW);
        assert!(!redone.solved_now && redone.snapshot.completed);
        game.undo(NOW);
        assert!(!game.set_cells(&[3], 2, NOW).unwrap().snapshot.can_redo);
        assert_eq!(game.undo(NOW).snapshot, undone.snapshot);
        assert_eq!(game.undo(NOW).snapshot.cells, start.cells);
    }

    #[test]
    fn hints_prefer_row_major_selection_then_cursor_then_board() {
        let mut game = Game::new(board(ID));
        game.set_cells(&[3], 1, NOW).unwrap();
        assert_eq!(game.hint(&[9], None, NOW), Err(GameError::InvalidMove));
        assert_eq!(game.hint(&[], Some(9), NOW), Err(GameError::InvalidMove));
        let selected = game.hint(&[8, 1, 3], Some(0), NOW).unwrap();
        assert_eq!(selected.snapshot.cells[3].value, 3);
        let cursor = game.hint(&[3], Some(7), NOW).unwrap();
        assert_eq!(cursor.snapshot.cells[7].value, 3);
        let first = game.hint(&[], Some(1), NOW).unwrap();
        assert_eq!(first.snapshot.cells[0].value, 2);
        let win = game.set_cells(&[8], 2, NOW).unwrap();
        assert!(win.snapshot.completed && !win.solved_now);
        assert_eq!(game.hint(&[], None, NOW), Err(GameError::NoHint));
        assert!(!game.restart(NOW).snapshot.completed);
        assert!(game.undo(NOW).snapshot.completed);
        game.redo(NOW);
        game.set_cells(&[0, 8], 2, NOW).unwrap();
        assert!(game.set_cells(&[3, 7], 3, NOW).unwrap().solved_now);
        game.undo(NOW);
        let solve = game.solve(NOW).unwrap();
        assert!(solve.snapshot.completed && !solve.solved_now && !solve.snapshot.can_redo);
        assert_eq!(game.undo(NOW).snapshot.cells[3].value, 0);
    }

    #[test]
    fn replacement_keeps_one_game_and_cuts_off_future_moves() {
        let mut game = Game::new(board("2x2:d"));
        game.set_cells(&[1], 1, NOW).unwrap();
        game.set_cells(&[2], 2, NOW).unwrap();
        game.undo(NOW);
        let new = game.replace(board("2x2:1c"), NOW);
        assert!(new.snapshot.can_undo && !new.snapshot.can_redo);
        game.set_cells(&[2], 3, NOW).unwrap();
        game.undo(NOW);
        let old = game.undo(NOW).snapshot;
        assert_eq!(old.game_id, "2x2:d");
        assert_eq!(old.cells[1].value, 1);
        assert!(old.can_redo);
        assert_eq!(game.redo(NOW).snapshot.game_id, "2x2:1c");
        assert_eq!(game.redo(NOW).snapshot.cells[2].value, 3);
        game.undo(NOW);
        game.undo(NOW);
        assert!(!game.set_cells(&[2], 1, NOW).unwrap().snapshot.can_redo);
        game.replace(board("2x2:1c"), NOW);
        game.replace(board("2x2:c1"), NOW);
        assert!(!game.undo(NOW).snapshot.can_undo);
        for id in ["2x2g:d", "3x3:i"] {
            let start = game.replace(board(id), NOW).snapshot;
            assert!(!start.can_undo && !start.can_redo);
            assert_eq!(game.undo(NOW).snapshot, start);
        }
    }

    #[test]
    fn borders_and_errors_consider_the_whole_region() {
        let mut game = Game::new(board("4x2:33a11221"));
        let cells = game.snapshot(NOW).cells;
        assert_eq!(cells[0].state, CellState::Open);
        assert!(!cells[0].wall_right && cells[0].wall_below);
        assert!(!cells[1].wall_right && cells[2].wall_right);
        assert_eq!(cells[3].state, CellState::Error);
        assert!(cells[3].wall_right && !cells[3].wall_below);
        assert_eq!(cells[5].state, CellState::Complete);
        assert!(cells[5].wall_below && !cells[5].wall_right);
        let blocked = game.set_cells(&[2], 2, NOW).unwrap().snapshot.cells;
        assert_eq!(blocked[0].state, CellState::Error);
        assert_eq!(blocked[1].state, CellState::Error);
        assert_eq!(blocked[5].state, CellState::Error);
    }
}
