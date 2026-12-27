use crate::Host;
use crate::typeface::Typeface;
use open_type::Face;
use std::collections::HashMap;
use std::ops::RangeInclusive;

const SHAPED_SCRIPTS: [RangeInclusive<char>; 14] = [
    '\u{590}'..='\u{8FF}',
    '\u{900}'..='\u{DFF}',
    '\u{E00}'..='\u{FFF}',
    '\u{1000}'..='\u{109F}',
    '\u{1700}'..='\u{18AF}',
    '\u{1900}'..='\u{1C7F}',
    '\u{202B}'..='\u{202B}',
    '\u{202E}'..='\u{202E}',
    '\u{2067}'..='\u{2067}',
    '\u{A800}'..='\u{AAFF}',
    '\u{FB1D}'..='\u{FDFF}',
    '\u{FE70}'..='\u{FEFE}',
    '\u{10800}'..='\u{11FFF}',
    '\u{1E800}'..='\u{1EFFF}',
];
const PAGE: usize = 256;
const PAGES: usize = 0x11_0000 / PAGE;

pub fn needs_shaping(text: &str) -> bool {
    let is_shaped = |scalar: char| scalar >= '\u{590}' && SHAPED_SCRIPTS.iter().any(|script| script.contains(&scalar));
    !text.is_ascii() && text.chars().any(is_shaped)
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Kind {
    #[default]
    Unknown,
    Plain,
    Space,
    WideSpace,
    Tab,
    Hyphen,
    Ideograph,
}

impl Kind {
    pub fn is_space(self) -> bool {
        matches!(self, Self::Space | Self::WideSpace)
    }

    pub fn breaks_before(self) -> bool {
        matches!(self, Self::Ideograph | Self::WideSpace)
    }

    pub fn breaks_after(self) -> bool {
        !matches!(self, Self::Unknown | Self::Plain)
    }
}

#[derive(Clone, Copy, Debug, Default)]
pub struct Letter {
    pub advance: f64,
    pub code: u32,
    pub count: u32,
    pub face: u32,
    pub kind: Kind,
}

struct Letters<'t> {
    primary: usize,
    pages: Vec<Option<Box<[Letter; PAGE]>>>,
    clusters: HashMap<&'t str, Letter>,
}

pub struct Fonts<'t, 'a> {
    pub typefaces: Vec<Typeface<'a>>,
    pub parts: Vec<(u16, f64)>,
    loaded: HashMap<usize, Option<usize>>,
    fallbacks: HashMap<(char, usize), Option<usize>>,
    places: HashMap<usize, usize>,
    letters: Vec<Letters<'t>>,
}

impl<'t, 'a> Fonts<'t, 'a> {
    pub fn new() -> Self {
        Self {
            typefaces: Vec::new(),
            parts: Vec::new(),
            loaded: HashMap::new(),
            fallbacks: HashMap::new(),
            places: HashMap::new(),
            letters: Vec::new(),
        }
    }

    pub fn place_of(&mut self, font: usize, host: &mut impl Host<'a>) -> Option<usize> {
        if let Some(&place) = self.places.get(&font) {
            return Some(place);
        }
        let named = host.font_file(font).and_then(|file| self.load(file, host));
        let primary = match named {
            Some(face) => face,
            None => {
                let file = host.plain_font_file(font)?;
                self.load(file, host)?
            }
        };
        let place = self.letters.len();
        self.letters.push(Letters { primary, pages: Vec::new(), clusters: HashMap::new() });
        self.places.insert(font, place);
        Some(place)
    }

    pub fn primary(&self, place: usize) -> usize {
        self.letters[place].primary
    }

    fn load(&mut self, file: usize, host: &mut impl Host<'a>) -> Option<usize> {
        if let Some(&known) = self.loaded.get(&file) {
            return known;
        }
        let face = host.bytes_of(file).and_then(|(bytes, face)| Face::faces(bytes).into_iter().nth(face));
        let index = face.and_then(Typeface::new).map(|typeface| {
            self.typefaces.push(typeface);
            self.typefaces.len() - 1
        });
        self.loaded.insert(file, index);
        index
    }

    fn fallback(&mut self, scalar: char, font: usize, host: &mut impl Host<'a>) -> Option<usize> {
        if let Some(&known) = self.fallbacks.get(&(scalar, font)) {
            return known;
        }
        let found = host.font_file_containing(scalar, font).and_then(|file| self.load(file, host));
        self.fallbacks.insert((scalar, font), found);
        found
    }

    #[inline]
    pub fn letter(
        &mut self,
        cluster: &'t str,
        first: char,
        place: usize,
        font: usize,
        host: &mut impl Host<'a>,
    ) -> Option<Letter> {
        let letters = &self.letters[place];
        let is_single = cluster.len() == first.len_utf8();
        let (page, index) = (first as usize / PAGE, first as usize % PAGE);
        let known = match is_single {
            true => letters.pages.get(page).and_then(Option::as_ref).map(|page| page[index]),
            false => letters.clusters.get(cluster).copied(),
        };
        if let Some(letter) = known.filter(|letter| letter.kind != Kind::Unknown) {
            return Some(letter);
        }
        let letter = self.new_letter(cluster, first, place, font, host)?;
        let letters = &mut self.letters[place];
        if is_single {
            if letters.pages.is_empty() {
                letters.pages.resize_with(PAGES, || None);
            }
            letters.pages[page].get_or_insert_with(|| Box::new([Letter::default(); PAGE]))[index] = letter;
        } else {
            letters.clusters.insert(cluster, letter);
        }
        Some(letter)
    }

    #[cold]
    fn new_letter(
        &mut self,
        cluster: &str,
        first: char,
        place: usize,
        font: usize,
        host: &mut impl Host<'a>,
    ) -> Option<Letter> {
        let mut face = self.letters[place].primary;
        if cluster == "\t" || first.is_control() || first == '\u{FFFC}' {
            let kind = if cluster == "\t" { Kind::Tab } else { Kind::Plain };
            return Some(Letter { face: face as u32, kind, ..Letter::default() });
        }
        let mut shape = self.typefaces[face].shape(cluster);
        if shape.is_none() {
            let missing = self.typefaces[face].missing(cluster).unwrap_or(first);
            if let Some(other) = self.fallback(missing, font, host)
                && let Some(found) = self.typefaces[other].shape(cluster)
            {
                (face, shape) = (other, Some(found));
            }
        }
        let start = self.parts.len();
        let typeface = &mut self.typefaces[face];
        for (glyph, text) in shape.unwrap_or_else(|| vec![(0, cluster.to_owned())]) {
            let advance = typeface.font.advance(glyph);
            self.parts.push((typeface.code(glyph, &text)?, advance));
        }
        let kind = match first {
            '\u{A0}' | '\u{202F}' | '\u{2007}' => Kind::Plain,
            '\u{3000}' => Kind::WideSpace,
            '\u{2E80}'..='\u{9FFF}'
            | '\u{AC00}'..='\u{D7AF}'
            | '\u{F900}'..='\u{FAFF}'
            | '\u{FF00}'..='\u{FF60}'
            | '\u{20000}'..='\u{3FFFF}' => Kind::Ideograph,
            _ if first.is_whitespace() => Kind::Space,
            _ if cluster == "-" => Kind::Hyphen,
            _ => Kind::Plain,
        };
        let letter = Letter { face: face as u32, kind, ..Letter::default() };
        Some(match self.parts[start..] {
            [(code, advance)] => {
                self.parts.truncate(start);
                Letter { advance, code: code.into(), count: 1, ..letter }
            }
            [] => letter,
            _ => Letter { code: start as u32, count: (self.parts.len() - start) as u32, ..letter },
        })
    }
}
