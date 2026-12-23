//! `make_board` and `minimize_clue_set`, in the same order of random draws.

use crate::grid::{Dsf, OUTSIDE, Regions, encode_desc, neighbors};
use crate::rng::Rng;
use crate::solver::Solver;
use crate::{GameError, Params};

/// The description for `params` and `seed`, identical to `new_game_desc`.
pub(crate) fn generate(params: &Params, seed: &[u8]) -> Result<String, GameError> {
    params.validate()?;
    let mut rng = Rng::new(seed);
    let mut order: Vec<_> = (0..params.cells()).collect();
    let mut board = make_board(params, &mut order, &mut rng)?;
    for (i, cell) in order.iter_mut().enumerate() {
        *cell = i;
    }
    rng.shuffle(&mut order);
    minimize_clue_set(params, &mut board, &order);
    Ok(encode_desc(&board))
}

fn make_board(params: &Params, order: &mut [usize], rng: &mut Rng) -> Result<Vec<u8>, GameError> {
    let size = order.len();
    let width = params.width as usize;
    let max_size = params.max_digit() as usize;
    let mut groups = Dsf::new(size);
    let mut roots = vec![0; size];

    // Bound C's retry loop while preserving the permutation between attempts.
    for _ in 0..64 {
        groups.reset();
        rng.shuffle(order);
        let mut dissolves = 0;
        loop {
            let mut changed = false;
            let mut stuck = None;
            for &i in order.iter() {
                let root = groups.root(i);
                let current = groups.size(root);
                let mut best_size = max_size - current + 1;
                let mut any_size = best_size;
                let mut best = None;
                let mut any = None;
                let mut conflict = None;
                let mut directions = neighbors(i, width, size);
                rng.shuffle(&mut directions);
                for j in directions {
                    if j == OUTSIDE {
                        continue;
                    }
                    let other = groups.root(j);
                    if other == root {
                        continue;
                    }
                    let count = groups.size(other);
                    if count == current {
                        conflict = Some(other);
                    }
                    // Even a cell without a conflict consumes these random draws.
                    if count < best_size && rng.upto(10) != 0 {
                        best_size = count;
                        best = Some(other);
                    }
                    if count < any_size {
                        any_size = count;
                        any = Some(other);
                    }
                }
                if let Some(other) = conflict {
                    if let Some(target) = best.or(any) {
                        groups.merge(root, target);
                        changed = true;
                    } else {
                        stuck = Some((root, other));
                    }
                }
            }
            if changed {
                continue;
            }
            let Some((a, b)) = stuck else {
                let mut board: Vec<_> = (0..size).map(|i| groups.size(i) as u8).collect();
                merge_ones(&mut board, width, max_size);
                return Ok(board);
            };
            if dissolves == size {
                break;
            }
            dissolves += 1;
            dissolve_regions(&mut groups, &mut roots, width, a, b);
        }
    }
    Err(GameError::NoSolution)
}

fn dissolve_regions(groups: &mut Dsf, roots: &mut [usize], width: usize, a: usize, b: usize) {
    for (i, root) in roots.iter_mut().enumerate() {
        *root = groups.root(i);
    }
    groups.reset();
    for (i, &root) in roots.iter().enumerate() {
        if root == a || root == b {
            continue;
        }
        if i % width + 1 < width && roots[i + 1] == root {
            groups.merge(i, i + 1);
        }
        if i + width < roots.len() && roots[i + width] == root {
            groups.merge(i, i + width);
        }
    }
}

fn merge_ones(board: &mut [u8], width: usize, max_size: usize) {
    loop {
        let mut changed = false;
        for i in 0..board.len() {
            if board[i] != 1 {
                continue;
            }
            for j in neighbors(i, width, board.len()) {
                if j != OUTSIDE
                    && board[j] as usize != max_size
                    && absorb_one(board, width, i, board[j], max_size)
                {
                    changed = true;
                    break;
                }
            }
        }
        if !changed {
            return;
        }
    }
}

fn absorb_one(board: &mut [u8], width: usize, i: usize, digit: u8, max_size: usize) -> bool {
    // A single cell can bridge several regions of the same size.
    let mut cells = [0; 9];
    cells[0] = i;
    let mut count = 1;
    let mut head = 0;
    while head < count {
        for j in neighbors(cells[head], width, board.len()) {
            if j != OUTSIDE && board[j] == digit && !cells[..count].contains(&j) {
                if count == max_size {
                    return false;
                }
                cells[count] = j;
                count += 1;
            }
        }
        head += 1;
    }
    for &cell in &cells[..count] {
        for j in neighbors(cell, width, board.len()) {
            if j != OUTSIDE && board[j] as usize == count {
                return false;
            }
        }
    }
    for &cell in &cells[..count] {
        board[cell] = count as u8;
    }
    true
}

fn minimize_clue_set(params: &Params, board: &mut [u8], order: &[usize]) {
    let regions = Regions::of(board, params.width as usize);
    let mut solver = Solver::new(params);
    let mut counts = None;
    if params.allow_clueless_regions {
        let end = board.len();
        let mut next = vec![end; end];
        for i in 0..end {
            let root = regions.root(i);
            if root != i {
                next[i] = next[root];
                next[root] = i;
            }
        }
        for &i in order {
            let root = regions.root(i);
            if next[root] == OUTSIDE {
                continue;
            }
            let digit = board[root];
            let set_region = |board: &mut [u8], value| {
                let mut cell = root;
                while cell != end {
                    board[cell] = value;
                    cell = next[cell];
                }
            };
            set_region(board, 0);
            if !solver.run(board) {
                set_region(board, digit);
            }
            next[root] = OUTSIDE;
        }
    } else {
        // Each digit on the full board is also its region's initial clue count.
        counts = Some(board.to_vec());
    }

    for &i in order {
        let digit = board[i];
        if digit == 0 {
            continue;
        }
        let count = counts.as_mut().map(|counts| &mut counts[regions.root(i)]);
        if matches!(count, Some(1)) {
            continue;
        }
        board[i] = 0;
        if !solver.run(board) {
            board[i] = digit;
        } else if let Some(count) = count {
            *count -= 1;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::grid::parse_desc;
    use crate::solver::solve;

    #[test]
    fn tiny_boards_match_new_game_desc() {
        for (size, expected, answer) in [
            ("1x1", "1", "1"),
            ("1x1g", "a", "1"),
            ("1x2", "a2", "22"),
            ("2x2", "a31a", "3313"),
            ("2x2g", "33a3", "3313"),
            ("1x9", "e9c", "999999999"),
            ("9x1", "3d4a2a", "333444422"),
        ] {
            let params = Params::parse(size).unwrap();
            let desc = generate(&params, b"tiny").unwrap();
            assert_eq!(desc, expected, "{size}");
            let clues = parse_desc(&params, &desc).unwrap();
            assert_eq!(
                encode_desc(&solve(&clues, &params).unwrap()),
                answer,
                "{size}"
            );
        }
    }
}
