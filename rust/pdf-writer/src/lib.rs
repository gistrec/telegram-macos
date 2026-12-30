#![forbid(unsafe_code)]

mod composer;
mod file;
mod letters;
mod numbers;
mod store;
mod style;
mod subset;
#[cfg(test)]
#[path = "../tests/cases/font.rs"]
mod test_font;
mod typeface;

pub use composer::Pages;
pub use letters::{composable_letters, needs_shaping};
pub use store::stored;
pub use style::{Alignment, Layout, Run, Style};

pub const MAXIMUM_TEXT_UNITS: usize = 4_000_000;

#[derive(Clone, Copy, Debug)]
pub struct FontFile<'a> {
    pub bytes: &'a [u8],
    pub face: usize,
    pub is_slanted: bool,
}

pub trait Host<'a> {
    fn font_file(&mut self, font: usize) -> Option<usize>;

    fn plain_font_file(&mut self, font: usize) -> Option<usize>;

    fn font_file_containing(&mut self, character: char, font: usize) -> Option<usize>;

    fn open(&mut self, file: usize) -> Option<FontFile<'a>>;

    fn composed(&mut self, letter: &str) -> String;

    fn missing_run(&mut self) {}

    fn outline(&mut self, _file: usize, _start: usize, _count: usize) -> Option<&'a [u8]> {
        None
    }

    fn compressed(&mut self, bytes: &[u8]) -> Vec<u8> {
        stored(bytes)
    }
}

pub fn accepts(layout: &Layout, text_units: usize) -> bool {
    layout.is_valid() && text_units <= MAXIMUM_TEXT_UNITS
}

pub fn document<'a>(text: &str, runs: &[Run], layout: &Layout, host: &mut impl Host<'a>) -> Option<Vec<u8>> {
    lay_out(text, runs, layout, host)?.finish(host)
}

pub fn lay_out<'a>(text: &str, runs: &[Run], layout: &Layout, host: &mut impl Host<'a>) -> Option<Pages> {
    if !accepts(layout, text.encode_utf16().count()) || needs_shaping(text) {
        return None;
    }
    let mut composer = composer::Composer::new(layout, host);
    composer.add(text, runs)?;
    Some(composer.pages())
}
