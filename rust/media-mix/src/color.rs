use crate::Size;
use std::sync::Mutex;
use std::thread;

#[derive(Clone, Copy)]
pub enum Matrix {
    Bt601,
    Bt709,
}

#[derive(Clone, Copy)]
pub enum Order {
    Rgba,
    Bgra,
}

#[derive(Clone, Copy)]
pub struct Color {
    pub matrix: Matrix,
    pub full_range: bool,
}

struct Weights {
    red: f64,
    green: f64,
    blue: f64,
    luma: f64,
    chroma: f64,
    base: i32,
}

fn fixed(value: f64) -> i32 {
    (value * 65536.0).round() as i32
}

pub(crate) fn rows(size: Size, processors: usize) -> usize {
    let count = (size.width * size.height / (1 << 18)).min(processors).clamp(1, 8);
    size.height.div_ceil(2).div_ceil(count) * 2
}

pub(crate) fn render<T: Send>(parts: impl ExactSizeIterator<Item = T> + Send, run: impl Fn(T) + Sync) {
    if parts.len() <= 1 {
        return parts.for_each(run);
    }
    let helpers = parts.len() - 1;
    let parts = Mutex::new(parts);
    let work = || {
        while let Some(part) = parts.lock().ok().and_then(|mut p| p.next()) {
            run(part);
        }
    };
    thread::scope(|scope| {
        for _ in 0..helpers {
            if thread::Builder::new().spawn_scoped(scope, work).is_err() {
                break;
            }
        }
        work();
    });
}

impl Color {
    fn weights(self) -> Weights {
        let (red, blue) = match self.matrix {
            Matrix::Bt601 => (0.299, 0.114),
            Matrix::Bt709 => (0.2126, 0.0722),
        };
        let (luma, chroma, base) = if self.full_range { (1.0, 1.0, 0) } else { (219.0 / 255.0, 224.0 / 255.0, 16) };
        Weights { red, green: 1.0 - red - blue, blue, luma, chroma, base }
    }

    pub fn planes(self, pixels: &[u8], size: Size, order: Order, processors: usize, output: &mut [u8]) -> Option<()> {
        let count = size.bytes()?;
        let width = size.width;
        let area = width * size.height;
        if output.len() != count || pixels.len() != area * 4 {
            return None;
        }
        let w = self.weights();
        let mut shares = [w.red, w.green, w.blue].map(fixed);
        let mut lights = [w.red, w.green, w.blue].map(|c| fixed(c * w.luma));
        let mut scales = [w.red, w.blue].map(|c| fixed(w.chroma / 2.0 / (1.0 - c)));

        let (y, uv) = output.split_at_mut(area);
        let (u, v) = uv.split_at_mut(uv.len() / 2);
        let (front, back) = match order {
            Order::Rgba => (v, u),
            Order::Bgra => {
                shares.reverse();
                lights.reverse();
                scales.reverse();
                (u, v)
            }
        };
        let line = width.div_ceil(2);
        let band = rows(size, processors);
        let chroma = band / 2 * line;
        let planes = y.chunks_mut(width * band).zip(front.chunks_mut(chroma)).zip(back.chunks_mut(chroma));
        let input = pixels.as_chunks::<4>().0.chunks(width * band);
        let weigh = |[a, b, c]: [i32; 3], by: [i32; 3]| a * by[0] + b * by[1] + c * by[2];
        let mix = |[a, b, c, d]: [&[u8; 4]; 4]| {
            let sums = [0, 1, 2].map(|i| i32::from(a[i]) + i32::from(b[i]) + i32::from(c[i]) + i32::from(d[i]));
            let gray = weigh(sums, shares);
            (component(sums[0], gray, scales[0]), component(sums[2], gray, scales[1]))
        };
        render(planes.zip(input), |(((y, front), back), src)| {
            let lines = src.chunks(2 * width).zip(y.chunks_mut(2 * width));
            for (((pair, light), front), back) in lines.zip(front.chunks_mut(line)).zip(back.chunks_mut(line)) {
                for (&[a, b, c, _], value) in pair.iter().zip(light) {
                    *value = (((weigh([a, b, c].map(i32::from), lights) + 32768) >> 16) + w.base).min(255) as u8;
                }
                let (top, side) = pair[..width].as_chunks::<2>();
                let (bottom, corner) = pair[pair.len() - width..].as_chunks::<2>();
                for (((t, b), f), l) in top.iter().zip(bottom).zip(front.iter_mut()).zip(back.iter_mut()) {
                    (*f, *l) = mix([&t[0], &t[1], &b[0], &b[1]]);
                }
                if let ([t], [b], [.., f], [.., l]) = (side, corner, front, back) {
                    (*f, *l) = mix([t, t, b, b]);
                }
            }
        });
        Some(())
    }

    pub fn pixels(self, planes: &[u8], size: Size, order: Order, processors: usize, output: &mut [u8]) -> Option<()> {
        if planes.len() != size.bytes()? {
            return None;
        }
        let width = size.width;
        let area = width * size.height;
        let w = self.weights();
        let gain = fixed(1.0 / w.luma);
        let red = fixed(2.0 * (1.0 - w.red) / w.chroma);
        let blue = fixed(2.0 * (1.0 - w.blue) / w.chroma);
        let green_red = fixed(2.0 * (1.0 - w.red) * w.red / w.green / w.chroma);
        let green_blue = fixed(2.0 * (1.0 - w.blue) * w.blue / w.green / w.chroma);
        let (y, uv) = planes.split_at(area);
        let (u, v) = uv.split_at(uv.len() / 2);
        if output.len() != area * 4 {
            return None;
        }
        let line = width.div_ceil(2);
        let band = rows(size, processors);
        let parts = output.as_chunks_mut::<4>().0.chunks_mut(band * width).enumerate();
        render(parts, |(part, out)| {
            for (row, dst) in out.chunks_mut(width).enumerate() {
                let row = part * band + row;
                let start = (row / 2) * line;
                let colors = u[start..].iter().zip(&v[start..]);
                let light = &y[row * width..][..width];
                let paint = |value: u8, cb: u8, cr: u8| {
                    let (cb, cr) = (i32::from(cb) - 128, i32::from(cr) - 128);
                    let light = (i32::from(value) - w.base) * gain + 32768;
                    let byte = |tint: i32| ((light + tint) >> 16).clamp(0, 255) as u8;
                    let (r, g, b) = (byte(cr * red), byte(-cr * green_red - cb * green_blue), byte(cb * blue));
                    match order {
                        Order::Rgba => [r, g, b, 255],
                        Order::Bgra => [b, g, r, 255],
                    }
                };
                let (pairs, last) = dst.as_chunks_mut::<2>();
                for ((p, l), (&cb, &cr)) in pairs.iter_mut().zip(light.as_chunks::<2>().0).zip(colors) {
                    *p = [paint(l[0], cb, cr), paint(l[1], cb, cr)];
                }
                if let [p] = last {
                    let j = start + width / 2;
                    *p = paint(light[width - 1], u[j], v[j]);
                }
            }
        });
        Some(())
    }
}

fn component(value: i32, gray: i32, scale: i32) -> u8 {
    let product = i64::from((value << 16) - gray) * i64::from(scale);
    (128 + ((product + (1 << 33) + (product >> 63)) >> 34)).clamp(0, 255) as u8
}
