//! Board size, descriptions and connected regions.

use crate::GameError;

/// Larger boards are refused, so an ID or a save cannot ask for unbounded memory.
pub const MAX_CELLS: usize = 10_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Params {
    pub width: u32,
    pub height: u32,
    /// Allow a region that shows none of its numbers at the start.
    pub allow_clueless_regions: bool,
}

impl Params {
    /// Parses `13x9` or `13x9g`, as `decode_params` does, then validates it.
    pub fn parse(text: &str) -> Result<Self, GameError> {
        fn dimension(s: &str) -> Result<u32, GameError> {
            s.parse()
                .ok()
                .filter(|_| !s.starts_with('+'))
                .ok_or(GameError::InvalidParams("Invalid grid size"))
        }

        let size = text.strip_suffix('g').unwrap_or(text);
        let (width, height) = size.split_once('x').unwrap_or((size, size));
        let params = Self {
            width: dimension(width)?,
            height: dimension(height)?,
            allow_clueless_regions: text.ends_with('g'),
        };
        params.validate()?;
        Ok(params)
    }

    pub fn validate(&self) -> Result<(), GameError> {
        if self.width == 0 || self.height == 0 {
            return Err(GameError::InvalidParams("Grid dimensions must be positive"));
        }
        if u64::from(self.width) * u64::from(self.height) > MAX_CELLS as u64 {
            return Err(GameError::InvalidParams("Grid is too large"));
        }
        Ok(())
    }

    pub(super) fn max_digit(&self) -> u8 {
        self.width.max(self.height).clamp(3, 9) as u8
    }

    pub(crate) fn cells(&self) -> usize {
        self.width as usize * self.height as usize
    }
}

/// `13x9`, or `13x9g` with clueless regions allowed (`encode_params`).
impl std::fmt::Display for Params {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let suffix = if self.allow_clueless_regions { "g" } else { "" };
        write!(f, "{}x{}{suffix}", self.width, self.height)
    }
}

/// Clues in row-major order from a description, 0 for blank (`validate_desc` and `new_game`).
pub(crate) fn parse_desc(params: &Params, desc: &str) -> Result<Vec<u8>, GameError> {
    params.validate()?;
    let size = params.cells();
    let mut clues = Vec::new();
    clues
        .try_reserve_exact(size)
        .map_err(|_| GameError::InvalidId("Cannot allocate grid"))?;
    for byte in desc.bytes() {
        let (value, count) = match byte {
            b'a'..=b'z' => (0, usize::from(byte - b'a' + 1)),
            b'0'..=b'9' if byte - b'0' <= params.max_digit() => (byte - b'0', 1),
            _ => {
                return Err(GameError::InvalidId(
                    "Invalid character in game description",
                ));
            }
        };
        if clues.len() + count > size {
            return Err(GameError::InvalidId("Too much data to fit in grid"));
        }
        clues.resize(clues.len() + count, value);
    }
    if clues.len() != size {
        return Err(GameError::InvalidId("Not enough data to fill grid"));
    }
    Ok(clues)
}

/// The description of a board of clues (the encoding half of `new_game_desc`).
pub(crate) fn encode_desc(clues: &[u8]) -> String {
    let mut desc = String::with_capacity(clues.len());
    let mut run = 0;
    for &digit in clues {
        if digit == 0 {
            run += 1;
            if run == 26 {
                desc.push('z');
                run = 0;
            }
        } else {
            if run > 0 {
                desc.push(char::from(b'a' - 1 + run));
                run = 0;
            }
            desc.push(char::from(b'0' + digit));
        }
    }
    if run > 0 {
        desc.push(char::from(b'a' - 1 + run));
    }
    desc
}

pub(super) const OUTSIDE: usize = usize::MAX;

pub(super) fn neighbors(i: usize, width: usize, size: usize) -> [usize; 4] {
    let x = i % width;
    [
        if x > 0 { i - 1 } else { OUTSIDE },
        if x + 1 < width { i + 1 } else { OUTSIDE },
        if i >= width { i - width } else { OUTSIDE },
        if i + width < size { i + width } else { OUTSIDE },
    ]
}

// A negative entry stores the size of a root. Other entries point to parents.
pub(super) struct Dsf(Vec<i32>);

impl Dsf {
    pub(super) fn new(size: usize) -> Self {
        Self(vec![-1; size])
    }

    pub(super) fn reset(&mut self) {
        self.0.fill(-1);
    }

    pub(super) fn root(&self, mut i: usize) -> usize {
        while self.0[i] >= 0 {
            i = self.0[i] as usize;
        }
        i
    }

    pub(super) fn size(&self, i: usize) -> usize {
        -self.0[self.root(i)] as usize
    }

    pub(super) fn merge(&mut self, i: usize, j: usize) -> Option<(usize, usize)> {
        let a = self.root(i);
        let b = self.root(j);
        if a == b {
            return None;
        }
        // dsf_merge keeps the second root on ties. Solver visitation depends on it.
        let (keep, drop) = if self.0[a] < self.0[b] {
            (a, b)
        } else {
            (b, a)
        };
        self.0[keep] += self.0[drop];
        self.0[drop] = keep as i32;
        Some((a, b))
    }
}

/// Orthogonally connected groups of equal values, blanks included (`make_dsf`).
pub(crate) struct Regions {
    dsf: Dsf,
    minima: Vec<usize>,
}

impl Regions {
    pub(crate) fn of(board: &[u8], width: usize) -> Self {
        let mut dsf = Dsf::new(board.len());
        for i in 0..board.len() {
            for j in neighbors(i, width, board.len()) {
                if j != OUTSIDE && board[i] == board[j] {
                    dsf.merge(i, j);
                }
            }
        }
        let mut minima = vec![0; board.len()];
        for i in (0..board.len()).rev() {
            minima[dsf.root(i)] = i;
        }
        Self { dsf, minima }
    }

    /// The lowest index in the region that holds `cell`.
    pub(crate) fn root(&self, cell: usize) -> usize {
        self.minima[self.dsf.root(cell)]
    }

    pub(crate) fn size(&self, cell: usize) -> usize {
        self.dsf.size(cell)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dimensions_must_be_positive_decimal_and_fit_the_cell_limit() {
        assert_eq!(Params::parse("7g").unwrap().to_string(), "7x7g");
        assert_eq!(Params::parse("100x100").unwrap().cells(), MAX_CELLS);
        for text in [
            "",
            "+2",
            "-1",
            "2x",
            "x1",
            "1x0",
            "0",
            "2x2gg",
            "2x2 ",
            "100x101",
            "4294967296",
            "4294967295x4294967295",
        ] {
            assert!(
                matches!(Params::parse(text), Err(GameError::InvalidParams(_))),
                "{text}"
            );
        }
    }

    #[test]
    fn descriptions_limit_digits_and_expand_exactly_one_grid() {
        let params = Params::parse("2").unwrap();
        assert_eq!(parse_desc(&params, "03b").unwrap(), [0, 3, 0, 0]);
        for desc in ["4c", "c", "e", "b1a0", "aA2a", "éaa"] {
            assert!(
                matches!(parse_desc(&params, desc), Err(GameError::InvalidId(_))),
                "{desc}"
            );
        }
        let params = Params::parse("27x3").unwrap();
        let clues = parse_desc(&params, "zz9zaa").unwrap();
        assert_eq!(encode_desc(&clues), "zz9zb");
        assert!(matches!(
            parse_desc(&params, "zz:zb"),
            Err(GameError::InvalidId(_))
        ));
    }

    #[test]
    fn region_heads_are_minima_even_for_blanks() {
        let regions = Regions::of(&[0, 5, 5, 0, 0, 5, 1, 5, 5], 3);
        assert_eq!(regions.root(7), 1);
        assert_eq!(regions.size(7), 5);
        assert_eq!(regions.root(4), 0);
        assert_eq!(regions.size(4), 3);
        assert_eq!(regions.size(6), 1);
    }
}
