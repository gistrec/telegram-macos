use loom_bridge::{LoomBridgeAnswer, bytes, find, keep};
use std::collections::HashMap;
use std::sync::Mutex;
use telegram_pdf_writer::{
    Alignment, FontFile, Host, Layout, Pages, Run, Style, accepts, composable_letters, lay_out,
    needs_shaping, stored,
};

const UNKNOWN: u64 = u64::MAX;
const MOST_TABLES: usize = 16;

struct Reader<'a>(&'a [u8]);

impl<'a> Reader<'a> {
    fn number(&mut self) -> Option<u64> {
        let (word, rest) = self.0.split_first_chunk::<8>()?;
        self.0 = rest;
        Some(u64::from_le_bytes(*word))
    }

    fn size(&mut self) -> Option<usize> {
        self.number()?.try_into().ok()
    }

    fn real(&mut self) -> Option<f64> {
        self.number().map(f64::from_bits)
    }

    fn color(&mut self) -> Option<[f64; 3]> {
        Some([self.real()?, self.real()?, self.real()?])
    }

    fn file(&mut self) -> Option<Option<usize>> {
        Some(self.size()?.checked_sub(1))
    }

    fn data(&mut self) -> Option<&'a [u8]> {
        let size = self.size()?;
        let (data, rest) = self.0.split_at_checked(size)?;
        self.0 = rest;
        Some(data)
    }

    fn text(&mut self) -> Option<String> {
        String::from_utf8(self.data()?.to_vec()).ok()
    }

    fn run(&mut self) -> Option<Run> {
        let end = self.size()?;
        let (font, size, flags) = (self.size()?, self.real()?, self.number()?);
        let (color, background) = (self.color()?, self.color()?);
        let style = Style {
            font,
            size,
            is_italic: flags & 1 != 0,
            color,
            background: (flags & 2 != 0).then_some(background),
            is_underlined: flags & 4 != 0,
            is_struck: flags & 8 != 0,
            kern: self.real()?,
            rise: self.real()?,
            alignment: match flags >> 4 {
                0 => Alignment::Leading,
                1 => Alignment::Center,
                _ => Alignment::Trailing,
            },
        };
        Some(Run { end, style })
    }
}

struct OpenFile {
    tables: Vec<u8>,
    count: usize,
    is_slanted: bool,
}

impl OpenFile {
    fn new(is_slanted: bool) -> Self {
        Self {
            tables: vec![0; 12 + MOST_TABLES * 16],
            count: 0,
            is_slanted,
        }
    }

    fn add(&mut self, tag: &[u8], table: &[u8]) -> Option<()> {
        if self.count == MOST_TABLES || tag.len() != 4 {
            return None;
        }
        let place = [self.tables.len(), table.len()].map(|value| (value as u32).to_be_bytes());
        let record = &mut self.tables[12 + self.count * 16..][..16];
        record[..4].copy_from_slice(tag);
        record[8..].copy_from_slice(place.as_flattened());
        self.count += 1;
        self.tables[5] = self.count as u8;
        self.tables.extend_from_slice(table);
        Some(())
    }
}

#[derive(Clone, Copy)]
struct Font {
    named: Option<usize>,
    plain: Option<Option<usize>>,
}

#[derive(Default)]
struct Facts {
    stores: bool,
    files: Vec<OpenFile>,
    fonts: Vec<Font>,
    fallbacks: HashMap<(char, usize), Option<usize>>,
    forms: HashMap<String, String>,
    outlines: HashMap<[usize; 3], Option<Vec<u8>>>,
}

struct Job {
    text: String,
    units: usize,
    runs: Vec<Run>,
    layout: Layout,
    facts: Facts,
    pages: Option<Pages>,
    file: Vec<u8>,
}

struct Caller<'a> {
    facts: &'a Facts,
    has_all_runs: bool,
    questions: Vec<u64>,
}

impl Caller<'_> {
    fn known<T: Clone>(&mut self, answer: Option<&Option<T>>, question: [u64; 4]) -> Option<T> {
        if answer.is_none() {
            self.questions.extend(question);
        }
        answer.cloned().flatten()
    }
}

impl<'a> Host<'a> for Caller<'a> {
    fn font_file(&mut self, font: usize) -> Option<usize> {
        self.facts.fonts.get(font)?.named
    }

    fn plain_font_file(&mut self, font: usize) -> Option<usize> {
        let answer = self.facts.fonts.get(font)?.plain;
        self.known(answer.as_ref(), [0, font as u64, 0, 0])
    }

    fn font_file_containing(&mut self, character: char, font: usize) -> Option<usize> {
        let answer = self.facts.fallbacks.get(&(character, font));
        self.known(answer, [1, font as u64, character.into(), 0])
    }

    fn open(&mut self, file: usize) -> Option<FontFile<'a>> {
        let facts = self.facts;
        let file = facts.files.get(file)?;
        Some(FontFile {
            bytes: &file.tables,
            face: 0,
            is_slanted: file.is_slanted,
        })
    }

    fn composed(&mut self, letter: &str) -> String {
        self.facts
            .forms
            .get(letter)
            .map_or(letter, String::as_str)
            .to_owned()
    }

    fn missing_run(&mut self) {
        if !self.has_all_runs {
            self.questions.extend([3, 0, 0, 0]);
        }
    }

    fn outline(&mut self, file: usize, start: usize, count: usize) -> Option<&'a [u8]> {
        let facts = self.facts;
        let answer = facts.outlines.get(&[file, start, count]);
        if answer.is_none() {
            self.questions
                .extend([2, file as u64, start as u64, count as u64]);
        }
        answer?.as_deref()
    }

    fn compressed(&mut self, bytes: &[u8]) -> Vec<u8> {
        telegram_png_writer::compress(bytes, self.facts.stores, false)
            .unwrap_or_else(|| stored(bytes))
    }
}

impl Job {
    fn add(&mut self, input: &[u8]) -> Option<()> {
        let mut input = Reader(input);
        let facts = &mut self.facts;
        while !input.0.is_empty() {
            match input.number()? {
                0 => self.runs.push(input.run()?),
                1 => facts.files.push(OpenFile::new(input.number()? == 1)),
                2 => {
                    let (named, plain) = (input.file()?, input.number()?);
                    let plain = (plain != UNKNOWN).then(|| (plain as usize).checked_sub(1));
                    facts.fonts.push(Font { named, plain });
                }
                3 => {
                    let font = facts.fonts.get_mut(input.size()?)?;
                    font.plain = Some(input.file()?);
                }
                4 => {
                    let font = input.size()?;
                    let character = char::from_u32(input.number()?.try_into().ok()?)?;
                    facts.fallbacks.insert((character, font), input.file()?);
                }
                5 => {
                    facts.forms.insert(input.text()?, input.text()?);
                }
                6 => {
                    let place = [input.size()?, input.size()?, input.size()?];
                    let outline = Some(input.data()?.to_vec()).filter(|data| !data.is_empty());
                    facts.outlines.insert(place, outline);
                }
                7 => facts.files.last_mut()?.add(input.data()?, input.data()?)?,
                _ => return None,
            }
        }
        Some(())
    }

    fn next(&mut self) -> Option<Vec<u8>> {
        let mut caller = Caller {
            facts: &self.facts,
            has_all_runs: self.runs.last().map_or(0, |run| run.end) >= self.units,
            questions: Vec::new(),
        };
        if self.pages.is_none() {
            let pages = lay_out(&self.text, &self.runs, &self.layout, &mut caller);
            if !caller.questions.is_empty() {
                return Some(asked(&caller.questions));
            }
            self.pages = Some(pages?);
            self.text = String::new();
            self.runs = Vec::new();
        }
        let file = self.pages.as_mut()?.finish(&mut caller);
        let questions = caller.questions;
        if let Some(&font) = questions.get(1) {
            let outlines = &mut self.facts.outlines;
            outlines.retain(|place, _| place[0] as u64 == font);
            return Some(asked(&questions));
        }
        self.file = file?;
        let mut answer = (self.file.len() as u64).to_le_bytes().to_vec();
        answer.push(1);
        Some(answer)
    }
}

fn asked(questions: &[u64]) -> Vec<u8> {
    let mut answer: Vec<u8> = questions
        .iter()
        .flat_map(|word| word.to_le_bytes())
        .collect();
    answer.push(0);
    answer
}

fn start(options: u64, input: &[u8]) -> LoomBridgeAnswer {
    keep(
        |_: &Mutex<Job>| 0,
        || {
            let mut input = Reader(input);
            let layout = Layout {
                width: input.real()?,
                height: input.real()?,
                margin: input.real()?,
                maximum_pages: input.size()?,
                maximum_bytes: input.size()?,
            };
            let units = input.size()?;
            if !accepts(&layout, units) {
                return None;
            }
            Some(Mutex::new(Job {
                text: String::new(),
                units,
                runs: Vec::new(),
                layout,
                facts: Facts {
                    stores: options == 1,
                    ..Facts::default()
                },
                pages: None,
                file: Vec::new(),
            }))
        },
    )
}

fn letters(id: u64, input: &[u8]) -> LoomBridgeAnswer {
    bytes(|| {
        let job = find::<Mutex<Job>>(id)?;
        let text = std::str::from_utf8(input).ok()?;
        if needs_shaping(text) {
            return None;
        }
        job.lock().ok()?.text = text.to_owned();
        let mut answer = Vec::new();
        for letter in composable_letters(text) {
            answer.extend_from_slice(&(letter.len() as u64).to_le_bytes());
            answer.extend_from_slice(letter.as_bytes());
        }
        Some(answer)
    })
}

fn add(id: u64, input: &[u8], _: &mut [u8]) -> bool {
    let job = find::<Mutex<Job>>(id);
    job.is_some_and(|job| job.lock().is_ok_and(|mut job| job.add(input).is_some()))
}

fn read(id: u64, input: &[u8], output: &mut [u8]) -> bool {
    let mut copy = || {
        let job = find::<Mutex<Job>>(id)?;
        let mut job = job.lock().ok()?;
        let file = &mut job.file;
        let start = Reader(input).size()?;
        let end = start.checked_add(output.len())?;
        output.copy_from_slice(file.get(start..end)?);
        if end == file.len() {
            *file = Vec::new();
        }
        Some(())
    };
    copy().is_some()
}

fn next(id: u64, _: &[u8]) -> LoomBridgeAnswer {
    bytes(|| {
        let job = find::<Mutex<Job>>(id)?;
        job.lock().ok()?.next()
    })
}

fn needs(_: u64, input: &[u8], output: &mut [u8]) -> bool {
    let (Ok(text), [output]) = (std::str::from_utf8(input), output) else {
        return false;
    };
    *output = needs_shaping(text).into();
    true
}

loom_bridge::border! {
    answer telegram_pdf_writer_start = start;
    answer telegram_pdf_writer_letters = letters;
    answer telegram_pdf_writer_next = next;
}

loom_bridge::border! {
    fill telegram_pdf_writer_add = add;
    fill telegram_pdf_writer_read = read;
    fill telegram_pdf_writer_needs_shaping = needs;
}
