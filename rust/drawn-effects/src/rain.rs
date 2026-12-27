use std::array;
use std::iter;

use crate::math::{cos, sin};
use crate::picture::{Image, Picture};

pub const LONGEST_SIDE: usize = 4096;
pub const LARGEST_TEXTURE: usize = 4096;

const COUNT: f32 = 32.0;
const LEVELS: f32 = 4095.0;

#[derive(Clone, Copy)]
struct Place {
    first: usize,
    second: usize,
    part: f32,
}

struct Texture<const CHANNELS: usize> {
    side: usize,
    texels: Vec<[u16; CHANNELS]>,
}

impl<const CHANNELS: usize> Texture<CHANNELS> {
    fn new(picture: Picture, channels: [usize; CHANNELS]) -> Option<Self> {
        let side = picture.width;
        if side != picture.height || !side.is_power_of_two() || side > LARGEST_TEXTURE {
            return None;
        }
        let linear: [u16; 256] = array::from_fn(|level| {
            let value = level as f64 / 255.0;
            let light = if value <= 0.04045 { value / 12.92 } else { ((value + 0.055) / 1.055).powf(2.4) };
            (light * 4095.0).round() as u16
        });
        let mut texels = Vec::with_capacity(side * side);
        for column in 0..side {
            let column = picture.rgba[column..].iter().step_by(side);
            texels.extend(column.map(|pixel| channels.map(|channel| linear[usize::from(pixel[channel])])));
        }
        Some(Self { side, texels })
    }

    #[inline]
    fn step(&self, coordinate: f32) -> i64 {
        let place = (coordinate * self.side as f32 - 0.5) * 256.0;
        let (whole, rest) = (place as i64, place - (place as i64) as f32);
        whole + i64::from(rest >= 0.5) - i64::from(rest <= -0.5)
    }

    #[inline]
    fn place(&self, step: i64) -> Place {
        let position = step as f32 / 256.0;
        let start = floor(position);
        let first = start as usize & (self.side - 1);
        Place { first, second: (first + 1) & (self.side - 1), part: position - start as f32 }
    }

    #[inline]
    fn columns(&self, x: Place) -> [&[[u16; CHANNELS]]; 2] {
        [x.first, x.second].map(|column| &self.texels[column * self.side..][..self.side])
    }

    #[inline]
    fn sample([left, right]: [&[[u16; CHANNELS]]; 2], across: f32, y: Place) -> [u16; CHANNELS] {
        let corners = [left[y.first], right[y.first], left[y.second], right[y.second]];
        array::from_fn(|channel| {
            let [upper_left, upper_right, lower_left, lower_right] = corners.map(|corner| f32::from(corner[channel]));
            let upper = upper_left * (1.0 - across) + upper_right * across;
            let lower = lower_left * (1.0 - across) + lower_right * across;
            nearest(upper * (1.0 - y.part) + lower * y.part) as u16
        })
    }
}

#[inline]
fn floor(value: f32) -> i64 {
    let whole = value as i64;
    whole - i64::from(whole as f32 > value)
}

#[inline]
fn nearest(level: f32) -> i32 {
    let whole = level as i32;
    whole + i32::from(level - whole as f32 >= 0.5)
}

struct Column {
    inset: f32,
    slope: f32,
}

struct Axis {
    number: f32,
    step: i64,
    place: Place,
    is_moved: bool,
}

impl Axis {
    fn new(number: f32) -> Self {
        Self { number, step: i64::MIN, place: Place { first: 0, second: 0, part: 0.0 }, is_moved: true }
    }

    fn move_to(&mut self, noise: &Texture<2>, drift: f32) {
        let step = noise.step(self.number / 256.0 + drift);
        self.is_moved = step != self.step;
        if self.is_moved {
            (self.step, self.place) = (step, noise.place(step));
        }
    }
}

struct Block {
    axis: Axis,
    speed: f32,
    offset: f32,
}

#[derive(Clone, Copy)]
struct Tile {
    glyph: u16,
    line: u16,
    light: f32,
    is_changed: bool,
}

const UNSEEN: Tile = Tile { glyph: u16::MAX, line: u16::MAX, light: 0.0, is_changed: false };

struct Run {
    column: u32,
    tile: u32,
    first: u32,
    end: u32,
}

#[derive(Default)]
struct Page {
    width: usize,
    height: usize,
    heights: Vec<f32>,
    columns: Vec<Column>,
    blocks: Vec<Block>,
    cells: Vec<Axis>,
    tiles: Vec<Tile>,
    runs: Vec<Run>,
    ink: Vec<u16>,
}

impl Page {
    fn new(width: usize, height: usize) -> Self {
        let heights = (0..height).map(|row| (row as f32 + 0.5) / height as f32 - 0.5 - 0.1).collect::<Vec<_>>();
        let ends = [heights[0], heights[height - 1]].map(|height| (height * -2.0 * COUNT) as i64);
        let (low, high) = (ends[0].min(ends[1]).min(0), ends[0].max(ends[1]).max(0));
        let cells = (low..=high).map(|cell| Axis::new(cell as f32)).collect::<Vec<_>>();
        let (mut columns, mut blocks, mut runs) = (Vec::with_capacity(width), Vec::<Block>::new(), Vec::<Run>::new());
        for column in 0..width {
            let x = (column as f32 + 0.5) / width as f32 - 0.5;
            let place = 0.08 / x * 2.0 * COUNT;
            let (number, slope) = (place.trunc(), 0.9 - x.abs());
            columns.push(Column { inset: place - number, slope });
            if !number.is_finite() {
                continue;
            }
            if blocks.last().is_none_or(|block| block.axis.number != number) {
                let pixel = number / COUNT * width as f32;
                let (speed, offset) = (cos(pixel * 3.0) * 0.3 + 0.7, sin(pixel * 15.0));
                blocks.push(Block { axis: Axis::new(number), speed, offset });
            }
            let start = ((blocks.len() - 1) * cells.len()) as i64 - low;
            let mut last = None;
            for (row, height) in heights.iter().enumerate() {
                let tile = (start + (slope * height * -2.0 * COUNT) as i64) as u32;
                if last != Some(tile) {
                    runs.push(Run { column: column as u32, tile, first: row as u32, end: row as u32 });
                    last = Some(tile);
                }
                if let Some(run) = runs.last_mut() {
                    run.end += 1;
                }
            }
        }
        runs.sort_unstable_by_key(|run| (run.first, run.column));
        let tiles = vec![UNSEEN; blocks.len() * cells.len()];
        Self { width, height, heights, columns, blocks, cells, tiles, runs, ink: vec![0; width * height] }
    }

    fn turn(&mut self, noise: &Texture<2>, time: f32) {
        let drift = time * 0.000_25;
        self.cells.iter_mut().for_each(|cell| cell.move_to(noise, drift));
        for (block, tiles) in self.blocks.iter_mut().zip(self.tiles.chunks_exact_mut(self.cells.len())) {
            block.axis.move_to(noise, drift);
            let (x, turned) = (block.axis.place, time * block.speed);
            let columns = noise.columns(x);
            for (cell, tile) in self.cells.iter().zip(tiles) {
                let phase = cell.number / COUNT + turned + block.offset;
                tile.light = 1.0 / ((phase - floor(phase) as f32) * 30.0) - 0.02;
                tile.is_changed = false;
                if block.axis.is_moved || cell.is_moved {
                    let levels = Texture::sample(columns, x.part, cell.place);
                    let [glyph, line] = levels.map(|level| (u32::from(level) * 256 / 4095) as u16);
                    tile.is_changed = (glyph, line) != (tile.glyph, tile.line);
                    (tile.glyph, tile.line) = (glyph, line);
                }
            }
        }
    }

    fn write(&mut self, symbols: &Texture<1>) {
        for run in &self.runs {
            let tile = self.tiles[run.tile as usize];
            if !tile.is_changed {
                continue;
            }
            let column = &self.columns[run.column as usize];
            let cell = self.cells[run.tile as usize % self.cells.len()].number;
            let glyph = symbols.place(symbols.step((column.inset * 0.8 + f32::from(tile.glyph)) * -0.25));
            let (texels, line) = (symbols.columns(glyph), f32::from(tile.line));
            let rows = run.first as usize..run.end as usize;
            let ink = self.ink[rows.start * self.width + run.column as usize..].iter_mut().step_by(self.width);
            for (ink, height) in ink.zip(&self.heights[rows]) {
                let place = column.slope * height * -2.0 * COUNT;
                let place = symbols.place(symbols.step(((place - cell) * 0.8 + line) * -0.25));
                [*ink] = Texture::sample(texels, glyph.part, place);
            }
        }
    }

    fn light(&self) -> Vec<u8> {
        let mut pixels = vec![0; self.ink.len() * 4];
        let (mut lights, mut runs) = (vec![0.0; self.width], self.runs.iter().peekable());
        let rows = pixels.chunks_exact_mut(self.width * 4).zip(self.ink.chunks_exact(self.width));
        for (row, (pixels, ink)) in rows.enumerate() {
            for run in iter::from_fn(|| runs.next_if(|run| run.first as usize == row)) {
                lights[run.column as usize] = self.tiles[run.tile as usize].light;
            }
            for ((pixel, ink), light) in pixels.as_chunks_mut().0.iter_mut().zip(ink).zip(&lights) {
                *pixel = lit(*ink, *light).to_le_bytes();
            }
        }
        pixels
    }
}

#[inline]
fn lit(ink: u16, light: f32) -> u32 {
    let ink = f32::from(ink) / LEVELS;
    let alpha = ink * light;
    let alpha = if alpha > 0.0 { alpha } else { 0.0 };
    let alpha = if alpha < 1.0 { alpha } else { 1.0 };
    nearest(ink * alpha * 255.0) as u32 * 0x01_0101 | (nearest(alpha * alpha * 255.0) as u32) << 24
}

pub struct Rain {
    symbols: Texture<1>,
    noise: Texture<2>,
    page: Page,
}

impl Rain {
    pub fn new(symbols: Picture, noise: Picture) -> Option<Self> {
        Some(Self {
            symbols: Texture::new(symbols, [1])?,
            noise: Texture::new(noise, [2, 1])?,
            page: Page::default(),
        })
    }

    pub fn draw(&mut self, width: usize, height: usize, time: f32) -> Option<Image> {
        let sides = 1..=LONGEST_SIDE;
        if !sides.contains(&width) || !sides.contains(&height) || time.is_nan() || time.abs() >= 1e9 {
            return None;
        }
        if (self.page.width, self.page.height) != (width, height) {
            self.page = Page::new(width, height);
        }
        self.page.turn(&self.noise, time);
        self.page.write(&self.symbols);
        Some(Image { width, height, pixels: self.page.light() })
    }
}
