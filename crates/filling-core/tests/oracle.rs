use std::fs;
use std::path::{Path, PathBuf};

use filling_core::{CellState, ClockSample, Game, GameError, NewBoard, Params, Snapshot};
use serde::Deserialize;

const NOW: ClockSample = ClockSample {
    unix_ms: 1_800_000_000_000,
    monotonic_ms: 100,
};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/core-v1")
        .join(name)
}

fn rows<T: for<'a> Deserialize<'a>>(path: &Path, mut check: impl FnMut(T, &str)) {
    let text = fs::read_to_string(path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    assert!(!text.is_empty(), "{} is empty", path.display());
    for (i, line) in text.lines().enumerate() {
        let at = format!("{}:{}", path.display(), i + 1);
        let row = serde_json::from_str(line).unwrap_or_else(|e| panic!("{at}: {e}"));
        check(row, &at);
    }
}

fn board(snapshot: &Snapshot) -> String {
    snapshot
        .cells
        .iter()
        .map(|c| char::from(b'0' + c.value))
        .collect()
}

#[derive(Deserialize)]
struct Generated {
    params: String,
    seed: String,
    desc: String,
    solution: String,
}

#[test]
fn generation() {
    rows(&fixture("generate.jsonl"), |row: Generated, at| {
        let at = format!("{at}: generate {} {:?}", row.params, row.seed);
        let params = Params::parse(&row.params).expect(&at);
        let mut game = Game::new(NewBoard::generate(params, &row.seed).expect(&at));
        let id = format!("{}:{}", row.params, row.desc);
        assert_eq!(game.snapshot(NOW).game_id, id, "{at}");
        let solution = game.solve(NOW).expect(&at).snapshot;
        assert_eq!(board(&solution), row.solution, "{at}");
    });
}

#[derive(Deserialize)]
struct Step {
    cmd: String,
    board: String,
    clues: String,
    states: String,
    walls: String,
    completed: bool,
    can_undo: bool,
    can_redo: bool,
    game_id: String,
    seed_id: Option<String>,
    save: String,
}

fn indices(text: &str, at: &str) -> Vec<u32> {
    if text == "-" {
        return Vec::new();
    }
    text.split(',').map(|s| s.parse().expect(at)).collect()
}

fn replay(game: &mut Option<Game>, step: &Step, at: &str) -> Result<(), GameError> {
    // Explicit IDs discard history in midend_game_id_int. UI_NEWGAME preserves it.
    if let Some(id) = step.cmd.strip_prefix("id ") {
        *game = Some(Game::new(NewBoard::from_id(id)?));
        return Ok(());
    }
    let game = game.as_mut().expect(at);
    let mut words = step.cmd.split_ascii_whitespace();
    match words.next().expect(at) {
        "new" => {
            let seed = step.seed_id.as_deref().expect(at);
            game.replace(NewBoard::from_id(seed)?, NOW);
        }
        "set" => {
            let cells = indices(words.next().expect(at), at);
            let value = words.next().expect(at).parse().expect(at);
            game.set_cells(&cells, value, NOW)?;
        }
        "hint" => {
            let cells = indices(words.next().expect(at), at);
            let cursor = match words.next().expect(at) {
                "-" => None,
                index => Some(index.parse().expect(at)),
            };
            match game.hint(&cells, cursor, NOW) {
                Ok(_) | Err(GameError::NoHint) => (),
                Err(e) => return Err(e),
            }
        }
        "solve" => {
            game.solve(NOW)?;
        }
        "undo" => {
            game.undo(NOW);
        }
        "redo" => {
            game.redo(NOW);
        }
        "restart" => {
            game.restart(NOW);
        }
        // The save holds the current game's full history, excluding cross-game undo and redo.
        "reload" | "clear-history" => *game = Game::import_save(&game.export_save())?,
        _ => panic!("{at}: unknown command"),
    }
    Ok(())
}

fn check_step(game: &Game, step: &Step, at: &str) {
    let snapshot = game.snapshot(NOW);
    let mut clues = String::with_capacity(snapshot.cells.len());
    let mut states = String::with_capacity(snapshot.cells.len());
    let mut walls = String::with_capacity(snapshot.cells.len());
    for cell in &snapshot.cells {
        clues.push(char::from(b'0' + if cell.is_clue { cell.value } else { 0 }));
        states.push(match cell.state {
            CellState::Complete => 'C',
            CellState::Error => 'E',
            CellState::Open => '.',
        });
        let flags = u8::from(cell.wall_right) + 2 * u8::from(cell.wall_below);
        walls.push(char::from(b'0' + flags));
    }
    assert_eq!(board(&snapshot), step.board, "{at}: board");
    assert_eq!(clues, step.clues, "{at}: clues");
    assert_eq!(states, step.states, "{at}: states");
    assert_eq!(walls, step.walls, "{at}: walls");
    assert_eq!(snapshot.completed, step.completed, "{at}: completed");
    assert_eq!(snapshot.can_undo, step.can_undo, "{at}: can_undo");
    assert_eq!(snapshot.can_redo, step.can_redo, "{at}: can_redo");
    assert_eq!(snapshot.game_id, step.game_id, "{at}: game_id");
    assert_eq!(snapshot.seed_id, step.seed_id, "{at}: seed_id");
    assert_eq!(game.export_save(), step.save.as_bytes(), "{at}: save");

    let imported = Game::import_save(step.save.as_bytes()).expect(at);
    let loaded = imported.snapshot(NOW);
    assert_eq!(loaded.cells, snapshot.cells, "{at}: imported cells");
    assert_eq!(
        loaded.completed, step.completed,
        "{at}: imported completion"
    );
    // Derive local history from the C save because cross-game history cannot survive import.
    let field = |name: &str| -> usize {
        let line = step.save.lines().find(|s| s.starts_with(name)).expect(at);
        line.rsplit(':').next().expect(at).parse().expect(at)
    };
    let pos = field("STATEPOS");
    assert_eq!(loaded.can_undo, pos > 1, "{at}: imported can_undo");
    assert_eq!(
        loaded.can_redo,
        pos < field("NSTATES"),
        "{at}: imported can_redo"
    );
    assert_eq!(
        imported.export_save(),
        step.save.as_bytes(),
        "{at}: re-export"
    );
}

#[test]
fn traces() {
    let mut paths: Vec<_> = fs::read_dir(fixture("traces"))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|p| p.extension().is_some_and(|ext| ext == "trace"))
        .collect();
    paths.sort();
    assert!(!paths.is_empty(), "No trace fixtures");
    for path in paths {
        let source = fs::read_to_string(&path).unwrap();
        let mut commands = source.lines().filter(|line| !line.is_empty());
        let mut game = None;
        rows(&path.with_extension("jsonl"), |step: Step, at| {
            let at = format!("{at}: {}", step.cmd);
            assert_eq!(commands.next(), Some(step.cmd.as_str()), "{at}");
            replay(&mut game, &step, &at).expect(&at);
            check_step(game.as_ref().expect(&at), &step, &at);
        });
        if let Some(cmd) = commands.next() {
            panic!("{}: missing output for {cmd}", path.display());
        }
    }
}

#[derive(Deserialize)]
struct BadSave {
    file: String,
    accepted: bool,
    message: Option<String>,
    board: Option<String>,
}

#[test]
fn malformed_saves() {
    rows(&fixture("saves/bad.jsonl"), |row: BadSave, at| {
        let at = format!("{at}: import {} (C: {:?})", row.file, row.message);
        let bytes = fs::read(fixture("saves/bad").join(&row.file)).expect(&at);
        match Game::import_save(&bytes) {
            Ok(game) if row.accepted => {
                assert_eq!(board(&game.snapshot(NOW)), row.board.expect(&at), "{at}");
            }
            Ok(_) => panic!("{at}: accepted a save C rejected"),
            Err(GameError::InvalidSave(_)) if !row.accepted => (),
            Err(e) => panic!("{at}: {e:?}"),
        }
    });
}
