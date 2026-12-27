#[inline]
pub fn eight_bits(sample: [u8; 2]) -> u8 {
    let nearest = ((u16::from_le_bytes(sample) >> 7) + 1) >> 1;
    (nearest - (nearest >> 8)) as u8
}

pub fn eight_bits_into(samples: &[u8], output: &mut [u8]) -> bool {
    let samples = samples.as_chunks().0;
    if output.len() != samples.len() {
        return false;
    }
    for (byte, sample) in output.iter_mut().zip(samples) {
        *byte = eight_bits(*sample);
    }
    true
}
