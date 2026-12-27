use telegram_pdf_writer::{Alignment, Host, Layout, Run, Style, document};

pub const LAYOUT: Layout =
    Layout { width: 612.0, height: 792.0, margin: 36.0, maximum_pages: 1024, maximum_bytes: 32 << 20 };

#[derive(Clone)]
pub struct TestFont {
    pub characters: String,
    pub advance: u16,
    pub descent: i16,
    pub embedding: u16,
    pub angle: i32,
    pub is_composite: bool,
}

fn words(values: &[usize]) -> Vec<u8> {
    values.iter().flat_map(|&value| (value as u16).to_be_bytes()).collect()
}

fn long(value: usize) -> [u8; 4] {
    (value as u32).to_be_bytes()
}

impl TestFont {
    pub fn new(characters: &str) -> Self {
        Self {
            characters: characters.to_owned(),
            advance: 500,
            descent: -200,
            embedding: 0,
            angle: 0,
            is_composite: false,
        }
    }

    pub fn bytes(&self) -> Vec<u8> {
        let count = self.characters.chars().count() + 1;
        let minus = |value: usize| 0x1_0000 - value;
        let square =
            [words(&[1, 0, 0, 400, 700, 3, 0]), vec![1; 4], words(&[0, 400, 0, minus(400), 0, 0, 700, 0])].concat();
        let (mut glyphs, mut places) = (Vec::new(), vec![0]);
        for glyph in 0..count {
            if glyph == count - 1 && self.is_composite {
                glyphs.extend(words(&[minus(1), 0, 0, 400, 700, 0x23, 1, 0, 0, 0x3, 2, 0, 0]));
            } else {
                glyphs.extend_from_slice(&square);
            }
            places.push(glyphs.len() / 2);
        }
        let mut head = vec![0; 54];
        head[18..20].copy_from_slice(&words(&[1000]));
        head[36..44].copy_from_slice(&words(&[0, minus(200), 500, 800]));
        let hhea = [&long(0x1_0000)[..], &words(&[800, self.descent as usize, 0]), &[0; 24], &words(&[count])].concat();
        let mut metrics = vec![0; 96];
        metrics[..2].copy_from_slice(&words(&[4]));
        metrics[8..10].copy_from_slice(&self.embedding.to_be_bytes());
        let mut sorted: Vec<(usize, usize)> =
            self.characters.chars().enumerate().map(|(index, scalar)| (scalar as usize, index + 1)).collect();
        sorted.sort_unstable();
        let groups: Vec<u8> =
            sorted.iter().flat_map(|&(scalar, glyph)| [scalar, scalar, glyph].map(long)).flatten().collect();
        let map = [
            &words(&[0, 1, 3, 10])[..],
            &long(12),
            &words(&[12, 0]),
            &long(16 + groups.len()),
            &long(0),
            &long(sorted.len()),
            &groups,
        ]
        .concat();
        let family: Vec<u8> = "Test".encode_utf16().flat_map(u16::to_be_bytes).collect();
        let names = [
            words(&[0, 2, 30]),
            words(&[3, 1, 0x409, 1, family.len(), 0]),
            words(&[3, 1, 0x409, 6, family.len(), 0]),
            family,
        ]
        .concat();
        let widths = (0..count).flat_map(|glyph| words(&[usize::from(self.advance) + glyph % 5 * 37, 0])).collect();
        let mut tables = vec![
            (b"OS/2", metrics),
            (b"cmap", map),
            (b"glyf", glyphs),
            (b"head", head),
            (b"hhea", hhea),
            (b"hmtx", widths),
            (b"loca", words(&places)),
            (b"maxp", [&long(0x5000)[..], &words(&[count])].concat()),
            (b"name", names),
        ];
        if self.angle != 0 {
            let lines = words(&[minus(75), 50]);
            tables.push((b"post", [&long(0x3_0000)[..], &self.angle.to_be_bytes(), &lines, &[0; 20]].concat()));
        }
        let (mut header, mut body) = ([&long(0x1_0000)[..], &words(&[tables.len(), 0, 0, 0])].concat(), Vec::new());
        for (tag, table) in &tables {
            header.extend_from_slice(*tag);
            header.extend([0, 12 + tables.len() * 16 + body.len(), table.len()].into_iter().flat_map(long));
            body.extend_from_slice(table);
        }
        [header, body].concat()
    }
}

#[derive(Clone)]
pub struct Case {
    pub layout: Layout,
    pub others: usize,
    pub fonts: Vec<usize>,
    pub bytes: Vec<u8>,
    pub runs: Vec<Run>,
}

struct Files<'a> {
    fonts: Vec<&'a [u8]>,
    others: usize,
}

impl<'a> Host<'a> for Files<'a> {
    fn font_file(&mut self, font: usize) -> Option<usize> {
        (font / 8).checked_sub(1)
    }

    fn plain_font_file(&mut self, font: usize) -> Option<usize> {
        Some(usize::from(font & 4 != 0))
    }

    fn font_file_containing(&mut self, character: char, _: usize) -> Option<usize> {
        let value = character as usize;
        (self.others > 0 && value % 7 != 6).then(|| value % 3 % self.others)
    }

    fn bytes_of(&mut self, file: usize) -> Option<(&'a [u8], usize)> {
        self.fonts.get(file).map(|font| (*font, 0))
    }
}

impl Case {
    pub fn new(text: &str, fonts: &[TestFont]) -> Self {
        let fonts: Vec<Vec<u8>> = fonts.iter().map(TestFont::bytes).collect();
        Self {
            layout: LAYOUT,
            others: 0,
            bytes: [fonts.concat(), text.as_bytes().to_vec()].concat(),
            fonts: fonts.iter().map(Vec::len).collect(),
            runs: vec![Run { end: text.encode_utf16().count(), style: Style { font: 8, ..Style::default() } }],
        }
    }

    pub fn document(&self) -> Option<Vec<u8>> {
        let (mut rest, mut fonts) = (&self.bytes[..], Vec::new());
        for &size in &self.fonts {
            let (font, next) = rest.split_at(size.min(rest.len()));
            fonts.push(font);
            rest = next;
        }
        let text = String::from_utf8_lossy(rest);
        let length = text.encode_utf16().count();
        let mut runs: Vec<Run> = self.runs.iter().take_while(|run| run.end < length).copied().collect();
        runs.extend(self.runs.get(runs.len()).or(self.runs.last()).map(|run| Run { end: length, ..*run }));
        document(&text, &runs, &self.layout, &mut Files { fonts, others: self.others })
    }
}

pub const ALIGNMENTS: [Alignment; 3] = [Alignment::Leading, Alignment::Center, Alignment::Trailing];
