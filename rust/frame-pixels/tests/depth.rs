use telegram_frame_pixels::{eight_bits, eight_bits_into};

const RECORDED: &str = include_str!("depth.txt");

struct Random(u64);

impl Random {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D) >> 33
    }
}

fn hash(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xCBF2_9CE4_8422_2325, |state, byte| (state ^ u64::from(*byte)).wrapping_mul(0x100_0000_01B3))
}

fn rounded(samples: &[u8]) -> Vec<u8> {
    let mut bytes = vec![0; samples.len() / 2];
    assert!(eight_bits_into(samples, &mut bytes));
    bytes
}

fn answer(samples: &[u8]) -> String {
    let bytes = rounded(samples);
    format!("{} {:016x}", bytes.len(), hash(&bytes))
}

#[test]
fn samples_have_the_recorded_bytes_of_swift() {
    let every = (0..=u16::MAX).flat_map(u16::to_le_bytes).collect::<Vec<_>>();
    let mut random = Random(5030);
    let mut answers = vec![answer(&every)];
    for _ in 0..200 {
        let count = random.next() % 4000;
        answers.push(answer(&(0..count).map(|_| random.next() as u8).collect::<Vec<_>>()));
    }
    assert_eq!(answers, RECORDED.lines().collect::<Vec<_>>());
}

#[test]
fn a_sample_is_rounded_to_the_nearest_byte() {
    let samples = [0x7F, 0x10, 0x80, 0x10, 0xC0, 0xFF, 0, 0];
    assert_eq!(rounded(&samples), [0x10, 0x11, 0xFF, 0]);
    for sample in 0..=u16::MAX {
        let nearest = ((u32::from(sample) + 128) >> 8).min(255);
        assert_eq!(u32::from(eight_bits(sample.to_le_bytes())), nearest, "{sample}");
    }
}

#[test]
fn an_output_of_another_length_is_refused_and_kept() {
    let samples = [0x80; 9];
    for length in [0, 3, 5, 9] {
        let mut bytes = vec![7; length];
        assert!(!eight_bits_into(&samples, &mut bytes));
        assert_eq!(bytes, vec![7; length]);
    }
    assert!(eight_bits_into(&[], &mut []));
}
