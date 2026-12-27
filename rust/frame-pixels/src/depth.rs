#[inline]
pub fn eight_bits([low, high]: [u8; 2]) -> u8 {
    high.saturating_add(low >> 6 & 1)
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
