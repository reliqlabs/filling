//! `solver` and its deduction passes.

use crate::Params;
use crate::grid::{Dsf, OUTSIDE, neighbors};

/// The full board, or `None` if the deductions do not finish it.
pub(crate) fn solve(clues: &[u8], params: &Params) -> Option<Vec<u8>> {
    let mut solver = Solver::new(params);
    solver.run(clues).then_some(solver.board)
}

pub(super) struct Solver {
    width: usize,
    neighbors: Vec<[usize; 4]>,
    board: Vec<u8>,
    empty: usize,
    groups: Dsf,
    next: Vec<usize>,
    bitmap: Vec<u16>,
    candidates: Dsf,
    min_size: Vec<usize>,
}

impl Solver {
    pub(super) fn new(params: &Params) -> Self {
        let size = params.cells();
        let width = params.width as usize;
        Self {
            width,
            neighbors: (0..size).map(|i| neighbors(i, width, size)).collect(),
            board: vec![0; size],
            empty: 0,
            groups: Dsf::new(size),
            next: vec![0; size],
            bitmap: vec![0; size],
            candidates: Dsf::new(size),
            min_size: vec![0; size],
        }
    }

    pub(super) fn run(&mut self, clues: &[u8]) -> bool {
        self.board.copy_from_slice(clues);
        self.groups.reset();
        self.empty = 0;
        for (i, next) in self.next.iter_mut().enumerate() {
            *next = i;
        }
        for (i, &digit) in clues.iter().enumerate() {
            if digit == 0 {
                self.empty += 1;
            } else {
                self.connect(i);
            }
        }
        while self.empty > 0 {
            if !(self.blocked_expansion()
                || self.expand_or_one()
                || self.critical_square()
                || self.bitmap_deductions())
            {
                return false;
            }
        }
        true
    }

    fn adjacent(&self, i: usize) -> impl Iterator<Item = usize> + use<> {
        self.neighbors[i].into_iter().filter(|&j| j != OUTSIDE)
    }

    fn connect(&mut self, i: usize) {
        for j in self.adjacent(i) {
            if self.board[i] == self.board[j]
                && let Some((a, b)) = self.groups.merge(i, j)
            {
                // Splice the two circular lists at the roots used before the merge.
                self.next.swap(a, b);
            }
        }
    }

    fn fill(&mut self, i: usize, digit: u8) {
        self.board[i] = digit;
        self.empty -= 1;
        self.connect(i);
    }

    fn expanded_size(&self, i: usize, digit: u8) -> usize {
        let mut roots = [0; 4];
        let mut count = 0;
        let mut size = 1;
        for j in self.adjacent(i) {
            if self.board[j] == digit {
                let root = self.groups.root(j);
                if !roots[..count].contains(&root) {
                    roots[count] = root;
                    count += 1;
                    size += self.groups.size(root);
                }
            }
        }
        size
    }

    // check_capacity visits at most nine cells. Bit 4 marks them until we restore the board.
    fn has_room_without(&mut self, start: usize, excluded: usize) -> bool {
        let digit = self.board[start];
        let mut touched = [0; 9];
        touched[0] = start;
        let mut count = 1;
        self.board[excluded] = 16;
        self.board[start] |= 16;
        let mut head = 0;
        while head < count && count < digit as usize {
            for j in self.adjacent(touched[head]) {
                if self.board[j] == 0 || self.board[j] == digit {
                    self.board[j] |= 16;
                    touched[count] = j;
                    count += 1;
                    if count == digit as usize {
                        break;
                    }
                }
            }
            head += 1;
        }
        for &j in &touched[..count] {
            self.board[j] &= !16;
        }
        self.board[excluded] = 0;
        count == digit as usize
    }

    fn blocked_expansion(&mut self) -> bool {
        let before = self.empty;
        'region: for i in 0..self.board.len() {
            let digit = self.board[i];
            if digit == 0 || self.groups.root(i) != i || self.groups.size(i) == digit as usize {
                continue;
            }
            let mut candidate = None;
            let mut j = i;
            loop {
                for k in self.adjacent(j) {
                    if self.board[k] != 0 || candidate == Some(k) {
                        continue;
                    }
                    if self.expanded_size(k, digit) <= digit as usize {
                        if candidate.is_some() {
                            continue 'region;
                        }
                        candidate = Some(k);
                    }
                }
                j = self.next[j];
                if j == i {
                    break;
                }
            }
            if let Some(k) = candidate {
                self.fill(k, digit);
            }
        }
        self.empty != before
    }

    fn expand_or_one(&mut self) -> bool {
        let before = self.empty;
        'cell: for i in 0..self.board.len() {
            if self.board[i] != 0 {
                continue;
            }
            let mut one = true;
            for j in self.adjacent(i) {
                let digit = self.board[j];
                if digit == 0 {
                    one = false;
                    continue;
                }
                if one && (digit == 1 || self.expanded_size(i, digit) <= digit as usize) {
                    one = false;
                }
                if self.groups.size(j) != digit as usize && !self.has_room_without(j, i) {
                    self.fill(i, digit);
                    continue 'cell;
                }
            }
            if one {
                self.fill(i, 1);
            }
        }
        self.empty != before
    }

    fn distance(&self, a: usize, b: usize) -> usize {
        (a % self.width).abs_diff(b % self.width) + (a / self.width).abs_diff(b / self.width)
    }

    fn critical_square(&mut self) -> bool {
        let before = self.empty;
        for i in 0..self.board.len() {
            let digit = self.board[i];
            if digit == 0 || self.groups.root(i) != i || self.next[i] == i {
                continue;
            }
            let size = self.groups.size(i);
            if size >= digit as usize {
                continue;
            }
            let slack = digit as usize - size;
            for j in 0..self.board.len() {
                // C skips both a miss and a first hit at the canonical cell itself.
                if self.board[j] != 0 || self.distance(i, j) <= slack {
                    continue;
                }
                let mut k = self.next[i];
                while k != i && self.distance(k, j) > slack {
                    k = self.next[k];
                }
                if k != i && !self.has_room_without(i, j) {
                    self.fill(j, digit);
                }
            }
        }
        self.empty != before
    }

    fn bitmap_deductions(&mut self) -> bool {
        let size = self.board.len();
        let width = self.width;
        self.bitmap.fill(0x3fe);
        for i in 0..size {
            let digit = self.board[i];
            if digit != 0 {
                self.bitmap[i] = 0;
                for j in self.adjacent(i) {
                    self.bitmap[j] &= !(1 << digit);
                }
            }
        }

        // A new region must fit without touching a known cell of the same digit.
        for n in 1..=9 {
            let bit = 1 << n;
            self.candidates.reset();
            for row in (0..size).step_by(width) {
                for i in row..row + width - 1 {
                    if self.bitmap[i] & self.bitmap[i + 1] & bit != 0 {
                        self.candidates.merge(i, i + 1);
                    }
                }
            }
            for i in 0..size - width {
                if self.bitmap[i] & self.bitmap[i + width] & bit != 0 {
                    self.candidates.merge(i, i + width);
                }
            }
            for i in 0..size {
                if self.bitmap[i] & bit != 0 && self.candidates.size(i) < n {
                    self.bitmap[i] &= !bit;
                }
            }
        }

        // Reinstate digits reachable by extending an existing region.
        for n in 1..=9 {
            for i in 0..size {
                self.min_size[i] = if self.board[i] as usize == n {
                    self.groups.size(i)
                } else {
                    n + 1
                };
            }
            for score in 1..n {
                for i in 0..size {
                    if self.min_size[i] == score {
                        for j in self.adjacent(i) {
                            self.min_size[j] = self.min_size[j].min(score + 1);
                        }
                    }
                }
            }
            for i in 0..size {
                if self.min_size[i] <= n {
                    self.bitmap[i] |= 1 << n;
                }
            }
        }
        let before = self.empty;
        for i in 0..size {
            if self.board[i] == 0 && self.bitmap[i].is_power_of_two() {
                self.fill(i, self.bitmap[i].trailing_zeros() as u8);
            }
        }
        self.empty != before
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deductions_stop_on_an_ambiguous_grid() {
        let params = Params::parse("2x2").unwrap();
        assert_eq!(solve(&[0; 4], &params), None);
    }
}
