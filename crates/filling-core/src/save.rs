//! The `.sav` format of `midend_serialise` and `midend_deserialise`.

use std::fmt::Write;

use serde::{Deserialize, Serialize};
use sha1::{Digest, Sha1};

use crate::daily::SavedAttempt;
use crate::game::{History, Kind, Puzzle};
use crate::grid::parse_desc;
use crate::{GameError, GameError::InvalidSave, Params};

const MAGIC: &str = "Simon Tatham's Portable Puzzle Collection";
const TRUNCATED: GameError = InvalidSave("Saved data ended unexpectedly");
const MALFORMED: GameError = InvalidSave("Invalid save record");
const TOO_LARGE: GameError = InvalidSave("Save file is too large");

fn printable(bytes: &[u8]) -> bool {
    bytes.iter().all(|b| (32..127).contains(b))
}

fn hex(bytes: &[u8]) -> String {
    let mut text = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        write!(text, "{byte:02x}").unwrap();
    }
    text
}

fn unhex(text: &[u8]) -> Result<Vec<u8>, GameError> {
    // misc.c ignores an unmatched nibble and decodes a non-hex digit as zero.
    let digit = |b| char::from(b).to_digit(16).unwrap_or(0) as u8;
    let mut bytes = Vec::new();
    bytes
        .try_reserve_exact(text.len() / 2)
        .map_err(|_| TOO_LARGE)?;
    bytes.extend(
        text.as_chunks()
            .0
            .iter()
            .map(|&[high, low]| digit(high) << 4 | digit(low)),
    );
    Ok(bytes)
}

// obfuscate_bitmap, with a whole number of bytes.
fn obfuscate(bytes: &mut [u8], decode: bool) {
    fn mask(seed: &[u8], target: &mut [u8]) {
        let hash = Sha1::new().chain_update(seed);
        for (counter, chunk) in target.chunks_mut(20).enumerate() {
            let digest = hash.clone().chain_update(counter.to_string()).finalize();
            for (byte, mask) in chunk.iter_mut().zip(digest) {
                *byte ^= mask;
            }
        }
    }
    let (left, right) = bytes.split_at_mut(bytes.len() / 2);
    if decode {
        mask(left, right);
        mask(right, left);
    } else {
        mask(right, left);
        mask(left, right);
    }
}

pub(crate) fn encode(history: &History) -> String {
    let mut out = String::new();
    let mut record = |key: &str, text: &str| {
        writeln!(out, "{key:<8}:{}:{text}", text.len()).unwrap();
    };
    let puzzle = &history.puzzle;
    record("SAVEFILE", MAGIC);
    record("VERSION", "1");
    record("GAME", "Filling");
    record("PARAMS", &puzzle.params.to_string());
    record("CPARAMS", &puzzle.cparams.to_string());
    if let Some(seed) = &puzzle.seed {
        if printable(seed) {
            record("SEED", std::str::from_utf8(seed).unwrap());
        } else {
            record("HEXSEED", &hex(seed));
        }
    }
    record("DESC", &puzzle.desc);
    if let Some(desc) = &puzzle.privdesc {
        record("PRIVDESC", desc);
    }
    if let Some(aux) = &puzzle.aux {
        let mut bytes = aux.clone();
        obfuscate(&mut bytes, false);
        record("AUXINFO", &hex(&bytes));
    }
    record("NSTATES", &(history.moves.len() + 1).to_string());
    record("STATEPOS", &(history.pos + 1).to_string());
    for step in &history.moves {
        let key = match step.kind {
            Kind::Move => "MOVE",
            Kind::Solve => "SOLVE",
            Kind::Restart => "RESTART",
        };
        record(key, &step.text);
    }
    out
}

fn c_string(bytes: &[u8]) -> &[u8] {
    bytes.split(|&b| b == 0).next().unwrap_or_default()
}

fn record<'a>(input: &mut &'a [u8]) -> Result<(&'a [u8], &'a [u8]), GameError> {
    while matches!(input.first(), Some(b'\n' | b'\r')) {
        *input = &input[1..];
    }
    let (header, mut rest) = input.split_at_checked(9).ok_or(TRUNCATED)?;
    if header[8] != b':' {
        return Err(MALFORMED);
    }
    let key = header
        .split(|b| matches!(b, b' ' | b':' | 0))
        .next()
        .unwrap_or_default();
    let mut len = 0usize;
    loop {
        let (&b, tail) = rest.split_first().ok_or(TRUNCATED)?;
        rest = tail;
        if b == b':' {
            break;
        }
        if !b.is_ascii_digit() || len >= (i32::MAX as usize - 10) / 10 {
            return Err(MALFORMED);
        }
        len = len * 10 + usize::from(b - b'0');
    }
    let (value, tail) = rest.split_at_checked(len).ok_or(TRUNCATED)?;
    *input = tail;
    let value = c_string(value);
    if key != b"SEED" && !printable(value) {
        return Err(InvalidSave("Forbidden characters in saved game file"));
    }
    Ok((key, value))
}

fn state_number(value: &str) -> Result<i32, GameError> {
    let value = value.trim_ascii_start();
    let digits = value.strip_prefix(['+', '-']).unwrap_or(value);
    let end = digits.bytes().take_while(u8::is_ascii_digit).count();
    if end == 0 {
        return Ok(0);
    }
    value[..value.len() - digits.len() + end]
        .parse()
        .map_err(|_| MALFORMED)
}

pub(crate) fn decode(mut input: &[u8]) -> Result<History, GameError> {
    if record(&mut input)? != (b"SAVEFILE", MAGIC.as_bytes()) {
        return Err(InvalidSave("Missing save file header"));
    }
    let (mut params, mut cparams, mut desc, mut privdesc) = (None, None, None, None);
    let (mut seed, mut aux) = (None, None);
    let (mut states, mut position) = (None, -1);
    let mut moves = Vec::new();
    while states != Some(moves.len() + 1) || position < 0 {
        let (key, bytes) = record(&mut input)?;
        if key == b"SEED" {
            seed = Some(bytes.to_vec());
            continue;
        }
        let value = std::str::from_utf8(bytes).map_err(|_| MALFORMED)?;
        match key {
            b"VERSION" if value != "1" => return Err(InvalidSave("Unsupported save version")),
            b"GAME" if value != "Filling" => {
                return Err(InvalidSave("Save is from a different game"));
            }
            b"PARAMS" => params = Some(value),
            b"CPARAMS" => cparams = Some(value),
            b"DESC" => desc = Some(value),
            b"PRIVDESC" => privdesc = Some(value),
            b"HEXSEED" | b"AUXINFO" => {
                let mut data = unhex(bytes)?;
                if key == b"AUXINFO" {
                    obfuscate(&mut data, true);
                }
                data.truncate(c_string(&data).len());
                if key == b"HEXSEED" {
                    seed = Some(data);
                } else {
                    aux = Some(data);
                }
            }
            b"NSTATES" => {
                let count = state_number(value)?;
                if states.is_some() || count < 1 {
                    return Err(InvalidSave("Invalid or duplicate state count"));
                }
                states = Some(count as usize);
            }
            b"STATEPOS" => position = state_number(value)?,
            b"MOVE" | b"SOLVE" | b"RESTART" => {
                if states.is_none() || position < 0 {
                    return Err(InvalidSave("Missing state count or position before move"));
                }
                let kind = match key {
                    b"SOLVE" => Kind::Solve,
                    b"RESTART" => Kind::Restart,
                    _ => Kind::Move,
                };
                moves.try_reserve(1).map_err(|_| TOO_LARGE)?;
                moves.push((kind, value));
            }
            _ => {}
        }
    }

    if position < 1 || position as usize > moves.len() + 1 {
        return Err(InvalidSave("Game position is out of range"));
    }
    let parse = |text: Option<&str>| {
        Params::parse(text.ok_or(InvalidSave("Missing parameters"))?)
            .map_err(|_| InvalidSave("Invalid parameters"))
    };
    let params = parse(params)?;
    let cparams = parse(cparams)?;
    let desc = desc.ok_or(InvalidSave("Missing game description"))?;
    if privdesc.is_some() {
        parse_desc(&cparams, desc).map_err(|_| InvalidSave("Invalid game description"))?;
    }
    let mut history = History::new(Puzzle {
        params,
        cparams,
        desc: desc.to_owned(),
        privdesc: privdesc.map(str::to_owned),
        seed,
        aux,
    })
    .map_err(|_| InvalidSave("Invalid game description"))?;
    history
        .moves
        .try_reserve_exact(moves.len())
        .map_err(|_| TOO_LARGE)?;
    for (kind, text) in moves {
        history
            .execute(kind, text.to_owned())
            .map_err(|_| InvalidSave("Invalid saved move"))?;
    }
    history.seek(position as usize - 1);
    Ok(history)
}

#[derive(Serialize, Deserialize)]
struct Autosave<T, D> {
    save: String,
    daily: T,
    #[serde(default)]
    seen_days: D,
}

pub(crate) fn autosave(
    history: &History,
    daily: Option<SavedAttempt>,
    seen_days: &[String],
) -> String {
    serde_json::to_string(&Autosave {
        save: encode(history),
        daily,
        seen_days,
    })
    .expect("An autosave contains only strings, integers and booleans")
}

type Restored = (History, Option<SavedAttempt>, Vec<String>);

pub(crate) fn restore(text: &str) -> Result<Restored, GameError> {
    let data: Autosave<serde_json::Value, Vec<String>> =
        serde_json::from_str(text).map_err(|_| InvalidSave("Invalid autosave JSON"))?;
    Ok((
        decode(data.save.as_bytes())?,
        serde_json::from_value(data.daily).ok(),
        data.seen_days,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ClockSample, Game, NewBoard};

    const NOW: ClockSample = ClockSample {
        unix_ms: 0,
        monotonic_ms: 0,
    };
    const HEADER: &str = "SAVEFILE:41:Simon Tatham's Portable Puzzle Collection\n\
                          VERSION :1:1\nGAME    :7:Filling\n";
    const BOARD: &str = "PARAMS  :3:2x2\nCPARAMS :3:2x2\nDESC    :1:d\n";
    const EMPTY: &str = "NSTATES :1:1\nSTATEPOS:1:1\n";

    #[test]
    fn save_preserves_hint_solution_restart_and_undo_position() {
        let mut game = Game::new(NewBoard::from_id("3x3:a21a321b").unwrap());
        game.set_cells(&[0], 2, NOW).unwrap();
        game.hint(&[], Some(7), NOW).unwrap();
        game.solve(NOW).unwrap();
        game.restart(NOW);
        let solved = game.undo(NOW).snapshot;
        let text = format!(
            "{HEADER}PARAMS  :3:3x3\nCPARAMS :3:3x3\nDESC    :8:a21a321b\n\
                           NSTATES :1:5\nSTATEPOS:1:4\nMOVE    :3:0_2\nMOVE    :4:H7_3\n\
                           SOLVE   :10:s221332132\nRESTART :8:a21a321b\n"
        );
        assert_eq!(game.export_save(), text.as_bytes());
        let mut opened = Game::import_save(text.as_bytes()).unwrap();
        assert_eq!(opened.snapshot(NOW), solved);
        assert_eq!(opened.redo(NOW).snapshot, game.redo(NOW).snapshot);
        assert!(opened.undo(NOW).snapshot.completed);
        assert_eq!(opened.undo(NOW).snapshot.cells[7].value, 3);
        assert_eq!(opened.undo(NOW).snapshot.cells[7].value, 0);
    }

    #[test]
    fn short_term_params_and_private_clues_control_replay() {
        let text = format!(
            "{HEADER}PARAMS  :3:3x3\nCPARAMS :4:2x2g\nDESC    :1:d\nPRIVDESC:2:1c\n\
                            NSTATES :1:3\nSTATEPOS:1:2\nMOVE    :5:0x0_2\nRESTART :2:c1\n"
        );
        let input = text
            .replace("VERSION :1:1", "EXTRA   :3:abc")
            .replace('\n', "\r\n\r");
        let mut game = Game::import_save(format!("\n{input}ignored").as_bytes()).unwrap();
        assert_eq!(game.export_save(), text.as_bytes());
        let current = game.snapshot(NOW);
        assert_eq!(current.game_id, "2x2g:d");
        assert!(current.cells[0].is_clue);
        assert_eq!(current.cells[0].value, 2);
        let restarted = game.redo(NOW).snapshot;
        assert!(!restarted.cells[0].is_clue && restarted.cells[3].is_clue);
        assert_eq!(game.undo(NOW).snapshot, current);
        assert_eq!(game.undo(NOW).snapshot.cells[0].value, 1);
        game.redo(NOW);
        assert!(
            game.restart(NOW)
                .snapshot
                .cells
                .iter()
                .all(|cell| cell.value == 0)
        );
    }

    #[test]
    fn binary_seeds_and_auxiliary_solutions_round_trip() {
        let text = format!(
            "{HEADER}PARAMS  :3:2x2\nCPARAMS :3:2x2\nHEXSEED :4:ff0a\n\
                           DESC    :1:d\nAUXINFO :10:99454f18e8\n{EMPTY}"
        );
        let mut game = Game::import_save(text.as_bytes()).unwrap();
        assert_eq!(game.export_save(), text.as_bytes());
        assert_eq!(game.hint(&[], None, NOW), Err(GameError::NoHint));
        let solved = game.solve(NOW).unwrap();
        assert!(solved.snapshot.completed && !solved.solved_now);
        assert!(game.export_save().ends_with(b"SOLVE   :5:s1333\n"));
        let raw = format!("{HEADER}SEED    :3:é\n\n{BOARD}{EMPTY}");
        let opened = Game::import_save(raw.as_bytes()).unwrap();
        assert_eq!(opened.snapshot(NOW).seed_id.as_deref(), Some("2x2#é\n"));
        assert!(
            String::from_utf8(opened.export_save())
                .unwrap()
                .contains("HEXSEED :6:c3a90a\n")
        );
    }

    #[test]
    fn malformed_records_and_invalid_redo_moves_are_rejected() {
        for invalid in [
            "NSTATES :10:2147483647\nSTATEPOS:1:1\n",
            "UNKNOWN :9999999999999999999999:x",
            "SEED    :1000000000:x",
            "UNKNOWN :1:\t\n",
            "NSTATES :1:1\nNSTATES :1:2\nSTATEPOS:1:1\n",
            "NSTATES :1:2\nSTATEPOS:1:1\nMOVE    :3:4_1",
            "NSTATES :1:2\nSTATEPOS:1:1\nMOVE    :5:1,2_",
            "NSTATES :1:2\nSTATEPOS:1:1\nSOLVE   :4:s123",
            "NSTATES :1:2\nSTATEPOS:1:1\nRESTART :1:e",
        ] {
            let text = format!("{HEADER}{BOARD}{invalid}");
            assert!(
                matches!(Game::import_save(text.as_bytes()), Err(InvalidSave(_))),
                "{invalid}"
            );
        }
    }

    #[test]
    fn external_saves_do_not_carry_cross_game_history() {
        let mut game = Game::new(NewBoard::from_id("2x2:d").unwrap());
        game.replace(NewBoard::from_id("2x2:1c").unwrap(), NOW);
        assert!(
            !Game::import_save(&game.export_save())
                .unwrap()
                .snapshot(NOW)
                .can_undo
        );
        game.undo(NOW);
        let autosave = game.autosave(NOW);
        let json: serde_json::Value = serde_json::from_str(&autosave).unwrap();
        assert_eq!(
            json,
            serde_json::json!({"save": format!("{HEADER}{BOARD}{EMPTY}"), "daily": null, "seen_days": []})
        );
        assert!(
            !Game::restore(&autosave, NOW)
                .unwrap()
                .snapshot(NOW)
                .can_redo
        );
        for broken in ["{", r#"{"daily":null,"save":"bad save"}"#] {
            assert!(matches!(Game::restore(broken, NOW), Err(InvalidSave(_))));
        }
    }
}
