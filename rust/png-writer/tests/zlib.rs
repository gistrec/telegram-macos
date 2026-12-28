use telegram_png_writer::{encode, zlib};

#[test]
fn plain_bytes_make_the_stream_of_a_picture() {
    for width in [1usize, 2, 1000, 200_000] {
        let level = |i: usize| (i * i % 19 + 1) as u8;
        let pixel = |i: usize| if i.is_multiple_of(2) { level(i) } else { level(i).wrapping_neg() };
        let row: Vec<u8> = (0..width).flat_map(|i| [pixel(i), pixel(i), pixel(i), 255]).collect();
        let file = encode(width as i64, 1, &row, true).expect("a picture");
        let bytes = [&[0][..], &row].concat();
        assert!(file[41..file.len() - 16] == zlib(&bytes), "different stream for {width}");
    }
    assert_eq!(zlib(&[]), [0x78, 1, 1, 0, 0, 255, 255, 0, 0, 0, 1]);
}
