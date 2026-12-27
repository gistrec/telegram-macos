use open_type::Face;
use path_raster::uint;

const MAXIMUM_GLYPH_BYTES: usize = 1 << 20;
const MAXIMUM_OUTLINE_BYTES: usize = 1 << 24;
const MAXIMUM_DEPTH: usize = 8;
const MAXIMUM_COMPONENTS: usize = 256;
const TABLES: [&[u8; 4]; 9] = [b"cvt ", b"fpgm", b"glyf", b"head", b"hhea", b"hmtx", b"loca", b"maxp", b"prep"];

pub fn program(face: &Face, glyph_count: usize, used: impl Iterator<Item = u16>) -> Option<Vec<u8>> {
    let head = face.table(b"head").filter(|head| head.len() >= 54)?;
    let locations = face.table(b"loca")?;
    for tag in [b"hhea", b"hmtx", b"maxp"] {
        face.table(tag)?;
    }
    let is_short = uint(head, 50, 2)? == 0;
    let outlines = outlines(face, locations, is_short, glyph_count, used)?;
    let glyph_bytes = outlines.iter().map(|(_, outline)| outline.len().next_multiple_of(4)).sum::<usize>();

    let length = |tag: &[u8; 4]| match tag {
        b"glyf" => Some(glyph_bytes),
        b"loca" => Some((glyph_count + 1) * 4),
        _ => face.table(tag).map(<[u8]>::len),
    };
    let tables = TABLES.into_iter().filter_map(|tag| Some((tag, length(tag)?)));
    let count = tables.clone().count();
    let body = tables.clone().map(|(_, length)| length.next_multiple_of(4)).sum::<usize>();
    let mut font = Vec::with_capacity(12 + count * 16 + body);
    let selector = count.ilog2();
    let range = 16 << selector;
    font.extend_from_slice(&0x0001_0000u32.to_be_bytes());
    for value in [count, range, selector as usize, count * 16 - range] {
        font.extend_from_slice(&(value as u16).to_be_bytes());
    }
    font.resize(12 + count * 16, 0);
    let mut header = 0;
    for (index, (tag, length)) in tables.enumerate() {
        let place = font.len();
        match tag {
            b"glyf" => {
                for (_, outline) in &outlines {
                    font.extend_from_slice(outline);
                    font.resize(font.len().next_multiple_of(4), 0);
                }
            }
            b"loca" => add_places(&outlines, glyph_count, &mut font),
            _ => font.extend_from_slice(face.table(tag)?),
        }
        font.resize(font.len().next_multiple_of(4), 0);
        if tag == b"head" {
            header = place;
            font[place + 8..place + 12].fill(0);
            font[place + 50..place + 52].copy_from_slice(&[0, 1]);
        }
        let record = [checksum(&font[place..]), place as u32, length as u32].map(u32::to_be_bytes);
        let entry = &mut font[12 + index * 16..][..16];
        entry[..4].copy_from_slice(tag);
        entry[4..].copy_from_slice(record.as_flattened());
    }
    let rest = 0xB1B0_AFBA_u32.wrapping_sub(checksum(&font));
    font[header + 8..header + 12].copy_from_slice(&rest.to_be_bytes());
    Some(font)
}

fn outlines<'a>(
    face: &Face<'a>,
    locations: &[u8],
    is_short: bool,
    glyph_count: usize,
    used: impl Iterator<Item = u16>,
) -> Option<Vec<(usize, &'a [u8])>> {
    let location = |glyph: usize| match is_short {
        true => uint(locations, glyph * 2, 2).map(|place| place * 2),
        false => uint(locations, glyph * 4, 4),
    };
    let mut pending: Vec<(usize, usize)> = used.map(|glyph| (usize::from(glyph), 0)).collect();
    let mut seen = vec![false; glyph_count];
    let (mut outlines, mut total) = (Vec::new(), 0);
    while let Some((glyph, depth)) = pending.pop() {
        if glyph >= glyph_count || depth > MAXIMUM_DEPTH || seen[glyph] {
            continue;
        }
        seen[glyph] = true;
        let (Some(start), Some(end)) = (location(glyph), location(glyph + 1)) else { continue };
        if end <= start {
            continue;
        }
        let count = end - start;
        total += count.min(MAXIMUM_OUTLINE_BYTES);
        if count > MAXIMUM_GLYPH_BYTES || total > MAXIMUM_OUTLINE_BYTES {
            return None;
        }
        let outline = face.bytes(b"glyf", start, count)?;
        outlines.push((glyph, outline));
        add_components(outline, depth + 1, &mut pending);
    }
    outlines.sort_unstable_by_key(|outline| outline.0);
    Some(outlines)
}

fn add_components(outline: &[u8], depth: usize, pending: &mut Vec<(usize, usize)>) {
    if uint(outline, 0, 2).is_none_or(|contours| contours < 0x8000) {
        return;
    }
    let mut at = 10;
    for _ in 0..MAXIMUM_COMPONENTS {
        let (Some(flags), Some(glyph)) = (uint(outline, at, 2), uint(outline, at + 2, 2)) else { return };
        pending.push((glyph, depth));
        at += if flags & 0x1 != 0 { 8 } else { 6 };
        at += match flags {
            _ if flags & 0x8 != 0 => 2,
            _ if flags & 0x40 != 0 => 4,
            _ if flags & 0x80 != 0 => 8,
            _ => 0,
        };
        if flags & 0x20 == 0 {
            return;
        }
    }
}

fn add_places(outlines: &[(usize, &[u8])], glyph_count: usize, font: &mut Vec<u8>) {
    let (mut place, mut next) = (0, 0);
    for (glyph, outline) in outlines {
        for _ in next..=*glyph {
            font.extend_from_slice(&(place as u32).to_be_bytes());
        }
        next = glyph + 1;
        place += outline.len().next_multiple_of(4);
    }
    for _ in next..=glyph_count {
        font.extend_from_slice(&(place as u32).to_be_bytes());
    }
}

fn checksum(bytes: &[u8]) -> u32 {
    bytes.as_chunks::<4>().0.iter().fold(0, |sum, word| sum.wrapping_add(u32::from_be_bytes(*word)))
}
