//! The generator from `random.c:204-285`. Boards depend on its exact output.

use sha1::{Digest, Sha1};

pub(crate) struct Rng {
    seed: [u8; 40],
    data: [u8; 20],
    pos: usize,
}

impl Rng {
    pub(crate) fn new(seed: &[u8]) -> Self {
        let first = Sha1::digest(seed);
        let mut state = [0; 40];
        state[..20].copy_from_slice(&first);
        state[20..].copy_from_slice(&Sha1::digest(first));
        Self {
            seed: state,
            data: Sha1::digest(state).into(),
            pos: 0,
        }
    }

    /// `random_bits`
    pub(crate) fn bits(&mut self, bits: u32) -> u32 {
        let mut value = 0;
        for _ in 0..bits.div_ceil(8) {
            if self.pos == self.data.len() {
                for byte in &mut self.seed[..20] {
                    *byte = byte.wrapping_add(1);
                    if *byte != 0 {
                        break;
                    }
                }
                self.data = Sha1::digest(self.seed).into();
                self.pos = 0;
            }
            value = (value << 8) | u32::from(self.data[self.pos]);
            self.pos += 1;
        }
        value & ((1u64 << bits) - 1) as u32
    }

    /// `random_upto`: uniform in `0..limit`.
    pub(crate) fn upto(&mut self, limit: u32) -> u32 {
        let bits = limit.ilog2() + 4;
        let divisor = (1u32 << bits) / limit;
        let max = limit * divisor;
        loop {
            let value = self.bits(bits);
            if value < max {
                return value / divisor;
            }
        }
    }

    /// `shuffle` from `misc.c`
    pub(crate) fn shuffle<T>(&mut self, items: &mut [T]) {
        for i in (1..items.len()).rev() {
            let j = self.upto((i + 1) as u32) as usize;
            items.swap(i, j);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Rng;

    #[derive(serde::Deserialize)]
    struct Sequence {
        seed: String,
        count: usize,
        bits: Vec<u32>,
        upto: Vec<u32>,
        shuffle: Vec<u32>,
    }

    #[test]
    fn matches_c_across_refills_and_rejections() {
        let limits = [1, 3, 10, 17, 100, 257, 65537, 134217729];
        for line in include_str!("../../../fixtures/core-v1/rng.jsonl").lines() {
            let row: Sequence = serde_json::from_str(line).unwrap();
            let mut rng = Rng::new(row.seed.as_bytes());
            for i in 0..row.count {
                assert_eq!(rng.bits((i % 31 + 1) as u32), row.bits[i], "bits {i}");
                assert_eq!(rng.upto(limits[i % limits.len()]), row.upto[i], "upto {i}");
            }
            let mut items: Vec<_> = (0..100).collect();
            rng.shuffle(&mut items);
            assert_eq!(items, row.shuffle, "shuffle for {:?}", row.seed);
        }
    }
}
