//! Local image OCR. The app supplies pinned models and its bundled ONNX Runtime.
use std::{
    f32::consts::FRAC_PI_4,
    path::{Path, PathBuf},
    sync::Mutex,
};

use ort::{session::Session, value::TensorRef};
use serde_json::{Value, json};

use super::{AcResult, decode, protect};

const MAX_IMAGE: usize = 24 * 1024 * 1024;
const MAX_REGIONS: usize = 512;
static OCR: Mutex<Option<Models>> = Mutex::new(None);

struct Models {
    directory: PathBuf,
    mrz_directory: PathBuf,
    detector: Session,
    orientation: Option<Session>,
    reader: Option<(Session, Vec<char>)>,
    mrz: Option<(Session, Vec<char>)>,
}

fn session(path: &Path) -> Result<Session, String> {
    Session::builder()
        .and_then(|s| Ok(s.with_intra_threads(2)?))
        .and_then(|s| Ok(s.with_memory_pattern(false)?))
        .and_then(|mut s| s.commit_from_file(path))
        .map_err(|e| format!("Cannot load OCR model: {e}"))
}

impl Models {
    fn open(directory: &Path, mrz_directory: &Path, library: &Path) -> Result<Self, String> {
        ort::init_from(library)
            .map_err(|e| format!("Bundled OCR runtime unavailable: {e}"))?
            .commit();
        Ok(Self {
            directory: directory.to_owned(),
            mrz_directory: mrz_directory.to_owned(),
            detector: session(&directory.join("det.onnx"))?,
            orientation: None,
            reader: None,
            mrz: None,
        })
    }

    fn rotation(&mut self, image: &Image) -> Result<Rotation, String> {
        let model = match &mut self.orientation {
            Some(model) => model,
            slot @ None => slot.insert(session(&self.directory.join("orient.onnx"))?),
        };
        classify_orientation(image, model)
    }

    fn reader(&mut self, mrz: bool) -> Result<&mut (Session, Vec<char>), String> {
        let slot = if mrz { &mut self.mrz } else { &mut self.reader };
        if slot.is_none() {
            let (directory, name) = if mrz {
                (&self.mrz_directory, "mrz")
            } else {
                (&self.directory, "rec")
            };
            let alphabet = match mrz {
                true => {
                    let bytes =
                        std::fs::read(directory.join("mrz.json")).map_err(|e| e.to_string())?;
                    let config: Value =
                        serde_json::from_slice(&bytes).map_err(|e| e.to_string())?;
                    config["Outputs"][0]["Alphabet"]
                        .as_str()
                        .ok_or("Missing OCR alphabet")?
                        .chars()
                        .collect()
                }
                false => {
                    let config = std::fs::read_to_string(directory.join("rec.txt"))
                        .map_err(|e| e.to_string())?;
                    let mut alphabet = config
                        .lines()
                        .map(|line| {
                            let mut chars = line.chars();
                            chars
                                .next()
                                .filter(|_| chars.next().is_none())
                                .ok_or("Invalid OCR alphabet")
                        })
                        .collect::<Result<Vec<_>, _>>()?;
                    // PaddleOCR adds a space token after the published dictionary.
                    alphabet.push(' ');
                    alphabet
                }
            };
            *slot = Some((session(&directory.join(format!("{name}.onnx")))?, alphabet));
        }
        slot.as_mut()
            .ok_or_else(|| "OCR model is unavailable".into())
    }
}

struct Image {
    pixels: Vec<u8>,
    width: usize,
    height: usize,
    channels: usize,
}

impl Image {
    fn bgr(&self, x: f32, y: f32) -> [f32; 3] {
        let x = x.clamp(0., (self.width - 1) as f32);
        let y = y.clamp(0., (self.height - 1) as f32);
        let (left, top) = (x as usize, y as usize);
        let (right, bottom) = (
            (left + 1).min(self.width - 1),
            (top + 1).min(self.height - 1),
        );
        let (dx, dy) = (x - left as f32, y - top as f32);
        let at = |px, py, c| f32::from(self.pixels[(py * self.width + px) * self.channels + c]);
        std::array::from_fn(|channel| {
            let c = if self.channels == 1 { 0 } else { 2 - channel };
            let a = at(left, top, c) * (1. - dx) + at(right, top, c) * dx;
            let b = at(left, bottom, c) * (1. - dx) + at(right, bottom, c) * dx;
            a * (1. - dy) + b * dy
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Rotation {
    None,
    Counterclockwise,
    Half,
    Clockwise,
}

impl Rotation {
    fn apply(self, image: Image) -> Image {
        if self == Self::None {
            return image;
        }
        let Image {
            pixels,
            width,
            height,
            channels,
        } = image;
        let (out_width, out_height) = if self == Self::Half {
            (width, height)
        } else {
            (height, width)
        };
        let mut rotated = vec![0; pixels.len()];
        for y in 0..out_height {
            for x in 0..out_width {
                let (sx, sy) = match self {
                    Self::Counterclockwise => (width - 1 - y, x),
                    Self::Half => (width - 1 - x, height - 1 - y),
                    Self::Clockwise => (y, height - 1 - x),
                    Self::None => unreachable!(),
                };
                let source = (sy * width + sx) * channels;
                let target = (y * out_width + x) * channels;
                rotated[target..target + channels]
                    .copy_from_slice(&pixels[source..source + channels]);
            }
        }
        Image {
            pixels: rotated,
            width: out_width,
            height: out_height,
            channels,
        }
    }

    fn original_rect(self, [left, top, right, bottom]: [f32; 4]) -> [f32; 4] {
        match self {
            Self::None => [left, top, right, bottom],
            Self::Counterclockwise => [1. - bottom, left, 1. - top, right],
            Self::Half => [1. - right, 1. - bottom, 1. - left, 1. - top],
            Self::Clockwise => [top, 1. - right, bottom, 1. - left],
        }
    }
}

fn classify_orientation(image: &Image, model: &mut Session) -> Result<Rotation, String> {
    // PP-LCNet resizes the shorter side to 256, then takes a 224px RGB center crop.
    const SIZE: usize = 224;
    let step = image.width.min(image.height) as f32 / 256.;
    let mut input = vec![0.; 3 * SIZE * SIZE];
    for y in 0..SIZE {
        for x in 0..SIZE {
            let [blue, green, red] = image.bgr(
                (image.width as f32 - 1.) / 2. + (x as f32 - 111.5) * step,
                (image.height as f32 - 1.) / 2. + (y as f32 - 111.5) * step,
            );
            for (channel, pixel) in [red, green, blue].into_iter().enumerate() {
                input[channel * SIZE * SIZE + y * SIZE + x] = (pixel / 255.
                    - [0.485, 0.456, 0.406][channel])
                    / [0.229, 0.224, 0.225][channel];
            }
        }
    }
    let input = TensorRef::from_array_view(([1, 3, SIZE, SIZE], input.as_slice()))
        .map_err(|e| e.to_string())?;
    let result = model.run(ort::inputs![input]).map_err(|e| e.to_string())?;
    let (shape, scores) = result[0]
        .try_extract_tensor::<f32>()
        .map_err(|e| e.to_string())?;
    if shape.as_ref() != [1, 4] {
        return Err("Unexpected OCR orientation output".into());
    }
    // These labels describe the corrective turn. Leave ambiguous pages alone.
    Ok(scores
        .iter()
        .zip([
            Rotation::None,
            Rotation::Counterclockwise,
            Rotation::Half,
            Rotation::Clockwise,
        ])
        .find(|(score, _)| **score >= 0.88)
        .map_or(Rotation::None, |(_, rotation)| rotation))
}

fn has_paper_margins(image: &Image) -> bool {
    const SAMPLES: [f32; 7] = [0.14, 0.26, 0.38, 0.50, 0.62, 0.74, 0.86];
    let lightness = |x, y| {
        let [b, g, r] = image.bgr(x * (image.width - 1) as f32, y * (image.height - 1) as f32);
        (0.114 * b + 0.587 * g + 0.299 * r) as u8
    };
    let mut center = Vec::with_capacity(25);
    for &y in &SAMPLES[1..6] {
        for &x in &SAMPLES[1..6] {
            center.push(lightness(x, y));
        }
    }
    center.sort_unstable();
    let paper = center[12];
    if paper < 145 {
        return false;
    }
    // UVDoc works best on a visible sheet. Require contrasting background
    // along all four edges so we leave tight crops and full-bleed scans alone.
    [
        SAMPLES.map(|u| lightness(u, 0.025)),
        SAMPLES.map(|u| lightness(u, 0.975)),
        SAMPLES.map(|u| lightness(0.025, u)),
        SAMPLES.map(|u| lightness(0.975, u)),
    ]
    .iter()
    .all(|side| {
        side.iter()
            .filter(|&&v| paper.saturating_sub(v) >= 42)
            .count()
            >= 4
    })
}

fn unwarp_photo(image: &Image, directory: &Path) -> Result<Image, String> {
    // The official UVDoc ONNX export accepts and returns planar BGR in [0, 1].
    // Cap its working image to keep its input and output below 27 MiB each.
    let scale = (1536. / image.width.max(image.height) as f32).min(1.);
    let width = ((image.width as f32 * scale).round() as usize).max(1);
    let height = ((image.height as f32 * scale).round() as usize).max(1);
    let size = width * height;
    let mut input = vec![0.; 3 * size];
    for y in 0..height {
        for x in 0..width {
            let bgr = image.bgr(
                (x as f32 + 0.5) * image.width as f32 / width as f32 - 0.5,
                (y as f32 + 0.5) * image.height as f32 / height as f32 - 0.5,
            );
            for (c, value) in bgr.into_iter().enumerate() {
                input[c * size + y * width + x] = value / 255.;
            }
        }
    }
    let input = TensorRef::from_array_view(([1, 3, height, width], input.as_slice()))
        .map_err(|e| e.to_string())?;
    let mut model = session(&directory.join("unwarp.onnx"))?;
    let result = model.run(ort::inputs![input]).map_err(|e| e.to_string())?;
    let (shape, data) = result[0]
        .try_extract_tensor::<f32>()
        .map_err(|e| e.to_string())?;
    if shape.as_ref() != [1, 3, height as i64, width as i64] {
        return Err("Unexpected OCR photo correction output".into());
    }
    let mut pixels = Vec::with_capacity(3 * size);
    for i in 0..size {
        pixels.extend(
            [data[2 * size + i], data[size + i], data[i]]
                .map(|value| (value.clamp(0., 1.) * 255.).round() as u8),
        );
    }
    Ok(Image {
        pixels,
        width,
        height,
        channels: 3,
    })
}

fn pixels(bytes: &[u8]) -> Result<Image, String> {
    let crate::pictures::Raster { w, h, channels, buffer } = crate::pictures::decode_png(bytes)?;
    if channels == 1 || channels == 3 {
        return Ok(Image {
            pixels: buffer,
            width: w as usize,
            height: h as usize,
            channels,
        });
    }
    let mut rgb = Vec::with_capacity(w as usize * h as usize * 3);
    for p in buffer.chunks_exact(channels) {
        let alpha = u16::from(p[channels - 1]);
        for c in 0..3 {
            let value = u16::from(p[if channels == 2 { 0 } else { c }]);
            rgb.push(((value * alpha + 255 * (255 - alpha) + 127) / 255) as u8);
        }
    }
    Ok(Image {
        pixels: rgb,
        width: w as usize,
        height: h as usize,
        channels: 3,
    })
}

#[derive(Clone, Copy)]
struct Region {
    center: [f32; 2],
    width: f32,
    height: f32,
    angle: f32,
}

impl Region {
    fn point(self, u: f32, v: f32) -> [f32; 2] {
        let (sin, cos) = self.angle.sin_cos();
        let x = (u - 0.5) * self.width;
        let y = (v - 0.5) * self.height;
        [
            self.center[0] + x * cos - y * sin,
            self.center[1] + x * sin + y * cos,
        ]
    }

    fn rect(self, image: &Image) -> [f32; 4] {
        let corners = [
            self.point(0., 0.),
            self.point(0., 1.),
            self.point(1., 0.),
            self.point(1., 1.),
        ];
        let [left, top, right, bottom] = corners.into_iter().fold(
            [f32::MAX, f32::MAX, f32::MIN, f32::MIN],
            |[l, t, r, b], [x, y]| [l.min(x), t.min(y), r.max(x), b.max(y)],
        );
        [
            (left / image.width as f32).clamp(0., 1.),
            (top / image.height as f32).clamp(0., 1.),
            (right / image.width as f32).clamp(0., 1.),
            (bottom / image.height as f32).clamp(0., 1.),
        ]
    }
}

fn regions(score: &[f32], width: usize, height: usize, image: &Image) -> Vec<Region> {
    // DB shrinks each connected probability-map region. Restore margins around
    // its oriented bounds before reading the crop from the original image.
    // Thresholds and expansion ratio from the PP-OCRv6 Medium detector.
    let mut mask: Vec<_> = score.iter().map(|&p| p >= 0.2).collect();
    let mut queue = Vec::new();
    let mut found = Vec::new();
    let sx = image.width as f32 / width as f32;
    let sy = image.height as f32 / height as f32;
    for start in 0..mask.len() {
        if !mask[start] {
            continue;
        }
        mask[start] = false;
        queue.clear();
        queue.push(start);
        let (mut sum, mut xx, mut yy, mut xy, mut xs, mut ys) = (0., 0., 0., 0., 0., 0.);
        let mut cursor = 0;
        while let Some(&pixel) = queue.get(cursor) {
            cursor += 1;
            let (x, y) = (pixel % width, pixel / width);
            let (px, py) = ((x as f32 + 0.5) * sx, (y as f32 + 0.5) * sy);
            sum += score[pixel];
            xs += px;
            ys += py;
            xx += px * px;
            yy += py * py;
            xy += px * py;
            for ny in y.saturating_sub(1)..=(y + 1).min(height - 1) {
                for nx in x.saturating_sub(1)..=(x + 1).min(width - 1) {
                    let neighbor = ny * width + nx;
                    if mask[neighbor] {
                        mask[neighbor] = false;
                        queue.push(neighbor);
                    }
                }
            }
        }
        let n = cursor as f32;
        if cursor < 9 || sum / n < 0.45 {
            continue;
        }
        let (cx, cy) = (xs / n, ys / n);
        let mut angle = 0.5
            * (xy / n - cx * cy)
                .mul_add(2., 0.)
                .atan2((xx - yy) / n - cx * cx + cy * cy);
        if angle.abs() > FRAC_PI_4 {
            angle -= angle.signum() * std::f32::consts::FRAC_PI_2;
        }
        let (sin, cos) = angle.sin_cos();
        let [left, top, right, bottom] = queue.iter().fold(
            [f32::MAX, f32::MAX, f32::MIN, f32::MIN],
            |[l, t, r, b], pixel| {
                let dx = (*pixel % width) as f32 * sx + sx / 2. - cx;
                let dy = (*pixel / width) as f32 * sy + sy / 2. - cy;
                let u = dx * cos + dy * sin;
                let v = -dx * sin + dy * cos;
                [l.min(u), t.min(v), r.max(u), b.max(v)]
            },
        );
        let span_x = right - left + sx;
        let span_y = bottom - top + sy;
        if span_x.min(span_y) < 2. {
            continue;
        }
        let padding = 1.4 * span_x * span_y / (2. * (span_x + span_y));
        let (u, v) = ((left + right) / 2., (top + bottom) / 2.);
        found.push((
            sum,
            Region {
                center: [cx + u * cos - v * sin, cy + u * sin + v * cos],
                width: span_x + 2. * padding,
                height: span_y + 2. * padding,
                angle,
            },
        ));
    }
    if found.len() > MAX_REGIONS {
        found.sort_unstable_by(|a, b| b.0.total_cmp(&a.0));
        found.truncate(MAX_REGIONS);
    }
    found.into_iter().map(|(_, region)| region).collect()
}

fn detect(image: &Image, model: &mut Session, mrz: bool) -> Result<Vec<Region>, String> {
    let max_side = if mrz { 1536 } else { 1280 };
    let factor = (max_side as f32 / image.width.max(image.height) as f32).min(1.);
    let dimension = |size| (((size as f32 * factor / 32.).round() as usize).max(1)) * 32;
    let (width, height) = (dimension(image.width), dimension(image.height));
    let mut input = vec![0.; 3 * width * height];
    for y in 0..height {
        for x in 0..width {
            let rgb = image.bgr(
                (x as f32 + 0.5) * image.width as f32 / width as f32 - 0.5,
                (y as f32 + 0.5) * image.height as f32 / height as f32 - 0.5,
            );
            for c in 0..3 {
                input[c * width * height + y * width + x] =
                    (rgb[c] / 255. - [0.485, 0.456, 0.406][c]) / [0.229, 0.224, 0.225][c];
            }
        }
    }
    let input = TensorRef::from_array_view(([1, 3, height, width], input.as_slice()))
        .map_err(|e| e.to_string())?;
    let output = model.run(ort::inputs![input]).map_err(|e| e.to_string())?;
    let (shape, score) = output[0]
        .try_extract_tensor::<f32>()
        .map_err(|e| e.to_string())?;
    if shape.as_ref() != [1, 1, height as i64, width as i64] {
        return Err("Unexpected OCR detector output".into());
    }
    Ok(regions(score, width, height, image))
}

fn ctc(output: &[f32], classes: usize, alphabet: &[char], mrz: bool) -> (String, f32) {
    let mut text = String::new();
    let mut last = 0;
    let mut confidence = 0.;
    for step in output.chunks_exact(classes) {
        let mut best = 0;
        for (index, &prob) in step.iter().enumerate().skip(1) {
            let ch = alphabet[index - 1];
            if (!mrz || ch.is_ascii_uppercase() || ch.is_ascii_digit() || ch == '<')
                && prob > step[best]
            {
                best = index;
            }
        }
        if best != 0 && best != last {
            text.push(alphabet[best - 1]);
            confidence += step[best];
        }
        last = best;
    }
    let mean = confidence / text.chars().count().max(1) as f32;
    (text, mean)
}

fn recognize_region(
    image: &Image,
    region: Region,
    reader: &mut Session,
    alphabet: &[char],
    mrz: bool,
) -> Result<String, String> {
    let height = if mrz { 32 } else { 48 };
    let scaled = (region.width * height as f32 / region.height).ceil() as usize;
    let content = scaled.clamp(16, 1536);
    let width = if mrz {
        content
    } else {
        // Pad to the published 640-pixel recognition width.
        // Leave the additional padding recommended for long text crops.
        (content + content.div_ceil(2))
            .max(640)
            .next_multiple_of(16)
    };
    let crop = |x, y| {
        let [px, py] = region.point(
            (x as f32 + 0.5) / content as f32,
            (y as f32 + 0.5) / height as f32,
        );
        image.bgr(px, py)
    };
    let output = if mrz {
        let mut input = Vec::with_capacity(width * height * 3);
        for y in 0..height {
            for x in 0..width {
                input.extend(crop(x, y).map(|value| value.round() as u8));
            }
        }
        let input = TensorRef::from_array_view(([1, height, width, 3], input.as_slice()))
            .map_err(|e| e.to_string())?;
        reader.run(ort::inputs![input]).map_err(|e| e.to_string())?
    } else {
        let mut input = vec![0.; 3 * height * width];
        for y in 0..height {
            for x in 0..content {
                let bgr = crop(x, y);
                for c in 0..3 {
                    input[c * height * width + y * width + x] = bgr[c] / 127.5 - 1.;
                }
            }
        }
        let input = TensorRef::from_array_view(([1, 3, height, width], input.as_slice()))
            .map_err(|e| e.to_string())?;
        reader.run(ort::inputs![input]).map_err(|e| e.to_string())?
    };
    let (shape, scores) = output[0]
        .try_extract_tensor::<f32>()
        .map_err(|e| e.to_string())?;
    let classes = alphabet.len() + 1;
    if shape.len() != 3 || shape[0] != 1 || shape[2] != classes as i64 {
        return Err("Unexpected OCR reader output".into());
    }
    let (text, confidence) = ctc(scores, classes, alphabet, mrz);
    Ok(if confidence >= 0.45 || mrz {
        text
    } else {
        String::new()
    })
}

fn word_breaks(image: &Image, region: Region) -> Vec<f32> {
    // Only infer spacing from pronounced gaps on light paper. Fail closed on
    // textured backgrounds, dark pages and crops without a distinct wide gap.
    let height = 48;
    let width = (region.width * height as f32 / region.height).round() as usize;
    if !(64..=1536).contains(&width) {
        return Vec::new();
    }
    let sample = |x: usize, y: usize| {
        let [px, py] = region.point(
            (x as f32 + 0.5) / width as f32,
            (y as f32 + 0.5) / height as f32,
        );
        let [blue, green, red] = image.bgr(px, py);
        (77. * red + 150. * green + 29. * blue) / 256.
    };
    let border = (0..width)
        .step_by(4)
        .map(|x| sample(x, 0).max(sample(x, height - 1)))
        .sum::<f32>()
        / width.div_ceil(4) as f32;
    if border < 180. {
        return Vec::new();
    }
    let mut ink = Vec::with_capacity(width);
    for x in 0..width {
        ink.push(
            (0..height)
                .filter(|&y| sample(x, y) < border - 60.)
                .take(2)
                .count()
                == 2,
        );
    }
    let mut gaps = Vec::new();
    let mut start = None;
    let mut seen_ink = false;
    for (x, occupied) in ink.into_iter().enumerate() {
        if occupied {
            if let Some(left) = start.take() {
                gaps.push((left, x));
            }
            seen_ink = true;
        } else if seen_ink {
            start.get_or_insert(x);
        }
    }
    if gaps.len() < 2 {
        return Vec::new();
    }
    let mut widths: Vec<_> = gaps.iter().map(|(a, b)| b - a).collect();
    // Estimate character spacing from the smaller half of the gaps.
    widths.sort_unstable();
    let threshold = (2 * widths[widths.len() / 3] + 2).max(7);
    let cuts: Vec<_> = gaps
        .into_iter()
        .filter(|(a, b)| b - a >= threshold)
        .map(|(l, r)| (l + r) as f32 / (2 * width) as f32)
        .collect();
    if cuts.len() > 8 { Vec::new() } else { cuts }
}

fn restore_spaces(
    image: &Image,
    region: Region,
    reader: &mut Session,
    alphabet: &[char],
    text: String,
) -> Result<String, String> {
    let text = text.trim();
    if text.chars().count() < 6 || text.chars().any(char::is_whitespace) {
        return Ok(text.to_owned());
    }
    let cuts = word_breaks(image, region);
    if cuts.is_empty() {
        return Ok(text.to_owned());
    }
    let mut words = Vec::with_capacity(cuts.len() + 1);
    let mut left = 0.;
    for right in cuts.into_iter().chain([1.]) {
        let patch = Region {
            center: region.point((left + right) / 2., 0.5),
            width: (right - left) * region.width,
            ..region
        };
        if patch.width < region.height * 0.30 {
            return Ok(text.to_owned());
        }
        let word = recognize_region(image, patch, reader, alphabet, false)?;
        if word.trim().is_empty() || word.trim().chars().any(char::is_whitespace) {
            return Ok(text.to_owned());
        }
        words.push(word.trim().to_owned());
        left = right;
    }
    Ok(apply_word_spacing(text, &words).unwrap_or_else(|| text.to_owned()))
}

fn comparable_glyph(ch: char) -> char {
    match ch {
        'А' => 'A',
        'В' => 'B',
        'Е' => 'E',
        'К' => 'K',
        'М' => 'M',
        'Н' => 'H',
        'О' => 'O',
        'Р' => 'P',
        'С' => 'C',
        'Т' => 'T',
        'Х' => 'X',
        'а' => 'a',
        'е' => 'e',
        'о' => 'o',
        'р' => 'p',
        'с' => 'c',
        'у' => 'y',
        'х' => 'x',
        _ => ch,
    }
}

fn apply_word_spacing(text: &str, words: &[String]) -> Option<String> {
    // A standalone word can be decoded in a different script when all of its
    // glyphs look alike. Keep the exact characters picked in line context.
    let mut original = text.chars();
    let mut spaced = String::with_capacity(text.len() + words.len());
    for word in words {
        if !spaced.is_empty() {
            spaced.push(' ');
        }
        for recognized in word.chars() {
            let ch = original.next()?;
            if comparable_glyph(ch) != comparable_glyph(recognized) {
                return None;
            }
            spaced.push(ch);
        }
    }
    original.next().is_none().then_some(spaced)
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Profile {
    Pdf,
    Photo,
    Mrz,
}

fn recognize(bytes: &[u8], request: &Value) -> Result<Vec<u8>, String> {
    let image = pixels(bytes)?;
    let directory = Path::new(
        request["models"]
            .as_str()
            .ok_or("Missing OCR model directory")?,
    );
    let library = Path::new(
        request["library"]
            .as_str()
            .ok_or("Missing bundled OCR runtime")?,
    );
    let mrz_directory = request["mrzModels"]
        .as_str()
        .map(Path::new)
        .unwrap_or(directory);
    if !directory.is_absolute()
        || !mrz_directory.is_absolute()
        || !(library.is_absolute()
            || (cfg!(target_os = "android") && library == Path::new("libonnxruntime.so")))
    {
        return Err("OCR requires application-owned models and runtime".into());
    }
    let profile = match request["profile"].as_str() {
        Some("mrz") => Profile::Mrz,
        Some("photo") => Profile::Photo,
        _ => Profile::Pdf,
    };
    let mut runtime = OCR.lock().unwrap_or_else(|p| p.into_inner());
    if runtime
        .as_ref()
        .is_none_or(|models| models.directory != directory || models.mrz_directory != mrz_directory)
    {
        *runtime = Some(Models::open(directory, mrz_directory, library)?);
    }
    let models = runtime.as_mut().ok_or("OCR models unavailable")?;
    let rotation = if profile == Profile::Mrz {
        Rotation::None
    } else {
        models.rotation(&image)?
    };
    let image = rotation.apply(image);
    if profile == Profile::Photo
        && has_paper_margins(&image)
        && let Ok(flattened) = unwarp_photo(&image, directory)
        && let Ok((text, _)) = read_page(&flattened, models, Rotation::None, profile)
        && !text.trim().is_empty()
    {
        return serde_json::to_vec(&json!({"text": text, "words": []})).map_err(|e| e.to_string());
    }
    // Keep the input available in case correction produces no usable text.
    let (text, words) = read_page(&image, models, rotation, profile)?;
    serde_json::to_vec(&json!({"text": text, "words": words})).map_err(|e| e.to_string())
}

fn read_page(
    image: &Image,
    models: &mut Models,
    rotation: Rotation,
    profile: Profile,
) -> Result<(String, Vec<Value>), String> {
    let mrz = profile == Profile::Mrz;
    let mut regions = detect(image, &mut models.detector, mrz)?;
    regions.sort_by(|a, b| a.center[1].total_cmp(&b.center[1]));

    // DB may return several words on one printed line. Sort each group by x.
    let mut lines: Vec<Vec<Region>> = Vec::new();
    for region in regions {
        let same_line = lines.last_mut().filter(|line| {
            let first = line[0];
            (first.center[1] - region.center[1]).abs() < 0.45 * first.height.min(region.height)
        });
        if let Some(line) = same_line {
            line.push(region);
        } else {
            lines.push(vec![region]);
        }
    }
    let mut text = String::new();
    let mut words = Vec::new();
    if !lines.is_empty() {
        let (reader, alphabet) = models.reader(mrz)?;
        for mut line in lines {
            line.sort_by(|a, b| a.center[0].total_cmp(&b.center[0]));
            let parts: Vec<String> = line
                .into_iter()
                .map(|region| {
                    let part = recognize_region(image, region, reader, alphabet, mrz)?;
                    let part = if mrz {
                        part
                    } else {
                        restore_spaces(image, region, reader, alphabet, part)?
                    };
                    if profile == Profile::Pdf && !part.trim().is_empty() {
                        let rect = rotation.original_rect(region.rect(image));
                        words.push(json!({"text": part.trim(), "rect": rect}));
                    }
                    Ok(part.trim().to_owned())
                })
                .collect::<Result<_, String>>()?;
            let line = parts
                .iter()
                .filter(|p| !p.is_empty())
                .cloned()
                .collect::<Vec<_>>()
                .join(if mrz { "" } else { " " });
            if line.is_empty() {
                continue;
            }
            if !text.is_empty() {
                text.push(char::from(10));
            }
            text.push_str(&line);
            if text.len() > 64 * 1024 {
                return Err("Too much OCR text".into());
            }
        }
    }
    Ok((text, words))
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_image_ocr(
    data: *const u8,
    len: usize,
    request: *const u8,
    request_len: usize,
) -> AcResult {
    protect(|| {
        let image = decode(data, len, MAX_IMAGE)?;
        let options: Value = serde_json::from_slice(decode(request, request_len, 8192)?)
            .map_err(|_| "Invalid OCR options")?;
        recognize(image, &options)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn malformed_image_fails_before_loading_models() {
        assert!(
            recognize(b"not PNG", &json!({}))
                .unwrap_err()
                .contains("PNG")
        );
    }

    #[test]
    fn word_spacing_preserves_the_original_script() {
        let words = ["ПРОВЕРКА".to_owned(), "TEKCTA".to_owned()];
        assert_eq!(
            apply_word_spacing("ПРОВЕРКАТЕКСТА", &words).as_deref(),
            Some("ПРОВЕРКА ТЕКСТА"),
        );
        assert!(apply_word_spacing("ПРОВЕРКА123", &words).is_none());
    }

    #[test]
    fn android_scan_has_a_confirmable_word_boundary() {
        let image = pixels(include_bytes!("../../../test/fixtures/ocr-android.png")).unwrap();
        // The DB detector's bounds for the first line of the Android fixture.
        let region = Region {
            center: [349.3, 135.5],
            width: 582.3,
            height: 63.0,
            angle: 0.,
        };
        let cuts = word_breaks(&image, region);
        assert_eq!(cuts.len(), 1);
        assert!((cuts[0] - 0.58).abs() < 0.10);
    }

    #[test]
    fn wide_gap_is_a_word_boundary_on_plain_paper() {
        let mut image = Image {
            pixels: vec![255; 126 * 48],
            width: 126,
            height: 48,
            channels: 1,
        };
        for x in [10, 22, 34, 62, 74, 86, 98] {
            for y in 8..40 {
                image.pixels[y * image.width + x..y * image.width + x + 9].fill(12);
            }
        }
        let region = Region {
            center: [63., 24.],
            width: 126.,
            height: 48.,
            angle: 0.,
        };
        let cuts = word_breaks(&image, region);
        assert_eq!(cuts.len(), 1);
        assert!((cuts[0] - 52.5 / 126.).abs() < 0.01);
        image.pixels.fill(65);
        assert!(word_breaks(&image, region).is_empty());
    }

    #[test]
    fn ctc_keeps_repeated_characters_separated_by_blank() {
        let probs = [
            0.1, 0.8, 0.1, 0.1, 0.8, 0.1, 1., 0., 0., 0.1, 0.8, 0.1, 0.1, 0.1, 0.8,
        ];
        let (text, _) = ctc(&probs, 3, &['A', '<'], true);
        assert_eq!(text, "AA<");
    }
}
