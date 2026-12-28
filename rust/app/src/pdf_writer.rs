use loom_bridge::{LoomBridgeAnswer, bytes, find, keep};
use std::collections::{HashMap, HashSet};
use std::sync::Mutex;
use telegram_characters::cluster_end;
use telegram_pdf_writer::{
    Alignment, FontFile, Host, Layout, Pages, Run, Style, lay_out, needs_shaping, stored,
};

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
            rise: self.real()?,
            kern: self.real()?,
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
    is_slanted: bool,
}

#[derive(Default)]
struct Facts {
    stores: bool,
    files: Vec<OpenFile>,
    fonts: Vec<Option<usize>>,
    plain: HashMap<usize, Option<usize>>,
    fallbacks: HashMap<(char, usize), Option<usize>>,
    forms: HashMap<String, String>,
    outlines: HashMap<[usize; 3], Option<Vec<u8>>>,
}

struct Job {
    text: String,
    runs: Vec<Run>,
    layout: Layout,
    facts: Facts,
    pages: Option<Pages>,
}

struct Caller<'a> {
    facts: &'a Facts,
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
        *self.facts.fonts.get(font)?
    }

    fn plain_font_file(&mut self, font: usize) -> Option<usize> {
        self.known(self.facts.plain.get(&font), [0, font as u64, 0, 0])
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
        if self.facts.stores {
            stored(bytes)
        } else {
            telegram_png_writer::zlib(bytes)
        }
    }
}

impl Job {
    fn add(&mut self, input: &[u8]) -> Option<()> {
        let mut input = Reader(input);
        let facts = &mut self.facts;
        while !input.0.is_empty() {
            match input.number()? {
                0 => self.runs.push(input.run()?),
                1 => facts.files.push(OpenFile {
                    is_slanted: input.number()? == 1,
                    tables: input.data()?.to_vec(),
                }),
                2 => facts.fonts.push(input.file()?),
                3 => {
                    facts.plain.insert(input.size()?, input.file()?);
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
                _ => return None,
            }
        }
        Some(())
    }

    fn next(&mut self) -> Option<Vec<u8>> {
        let mut caller = Caller {
            facts: &self.facts,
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
        if !caller.questions.is_empty() {
            return Some(asked(&caller.questions));
        }
        let mut answer = file?;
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
            let text = String::from_utf8(input.0.to_vec()).ok()?;
            if !layout.is_valid() || needs_shaping(&text) {
                return None;
            }
            Some(Mutex::new(Job {
                text,
                runs: Vec::new(),
                layout,
                facts: Facts {
                    stores: options == 1,
                    ..Facts::default()
                },
                pages: None,
            }))
        },
    )
}

fn letters(id: u64, _: &[u8]) -> LoomBridgeAnswer {
    bytes(|| {
        let job = find::<Mutex<Job>>(id)?;
        let job = job.lock().ok()?;
        let (text, input) = (job.text.as_str(), job.text.as_bytes());
        let (mut known, mut answer, mut at) = (HashSet::new(), Vec::new(), 0);
        while at < input.len() {
            if input[at] < 0x80 && input.get(at + 1).is_none_or(|&next| next < 0x80) {
                at += 1;
                continue;
            }
            let end = cluster_end(text, at);
            let letter = &text[at..end];
            at = end;
            if !letter.is_ascii() && known.insert(letter) {
                answer.extend_from_slice(&(letter.len() as u64).to_le_bytes());
                answer.extend_from_slice(letter.as_bytes());
            }
        }
        Some(answer)
    })
}

fn add(id: u64, input: &[u8], _: &mut [u8]) -> bool {
    find::<Mutex<Job>>(id).is_some_and(|job| job.lock().is_ok_and(|mut job| job.add(input).is_some()))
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
    fill telegram_pdf_writer_needs_shaping = needs;
}
