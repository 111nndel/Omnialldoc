//! One bounded raster contract for OCR and editor image insertion.
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::Value;
use std::io::Cursor;

pub(crate) struct Raster {
    pub w: u32,
    pub h: u32,
    pub channels: usize,
    pub buffer: Vec<u8>,
}

pub(crate) fn decode_png(bytes: &[u8]) -> Result<Raster, String> {
    if !bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Err("Expected PNG".into());
    }
    let mut decoder = png::Decoder::new_with_limits(
        Cursor::new(bytes),
        png::Limits {
            bytes: 32 * 1024 * 1024,
        },
    );
    decoder.set_ignore_text_chunk(true);
    decoder.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
    let mut reader = decoder
        .read_info()
        .map_err(|e| format!("Invalid PNG: {e}"))?;
    let (w, h) = (reader.info().width, reader.info().height);
    if w == 0 || h == 0 || w > 2880 || h > 2880 || u64::from(w) * u64::from(h) > 4_200_000 {
        return Err("PNG image exceeds memory limit".into());
    }
    let size = reader
        .output_buffer_size()
        .filter(|s| *s <= 4_200_000 * 4)
        .ok_or("PNG image exceeds memory limit")?;
    let mut buffer = vec![0; size];
    let info = reader
        .next_frame(&mut buffer)
        .map_err(|e| format!("Invalid PNG pixels: {e}"))?;
    buffer.truncate(info.buffer_size());
    let channels = match info.color_type {
        png::ColorType::Grayscale => 1,
        png::ColorType::Rgb => 3,
        png::ColorType::GrayscaleAlpha => 2,
        png::ColorType::Rgba => 4,
        _ => return Err("Unsupported PNG colour".into()),
    };
    if info.width != w
        || info.height != h
        || info.bit_depth != png::BitDepth::Eight
        || buffer.len() != w as usize * h as usize * channels
    {
        return Err("PNG frame geometry does not match its pixel buffer".into());
    }
    Ok(Raster {
        w,
        h,
        channels,
        buffer,
    })
}

pub(crate) struct Picture {
    pub data: Vec<u8>,
    pub raster: Raster,
    fraction: f64,
}

impl Picture {
    pub fn from_request(request: &Value) -> Result<Self, String> {
        let percent = request["widthPercent"]
            .as_u64()
            .filter(|v| (10..=100).contains(v))
            .ok_or("Invalid image width")?;
        let encoded = request["png"]
            .as_str()
            .filter(|s| s.len() <= 4_000_000)
            .ok_or("Missing or oversized picture")?;
        let data = STANDARD
            .decode(encoded)
            .map_err(|_| "Invalid picture data")?;
        let raster = decode_png(&data)?;
        Ok(Self {
            data,
            raster,
            fraction: percent as f64 / 100.0,
        })
    }

    pub fn fit(&self, width: f64, height: f64) -> Result<(f64, f64), String> {
        if !width.is_finite() || !height.is_finite() || width < 1.0 || height < 1.0 {
            return Err("Invalid picture area".into());
        }
        let (w, h) = (self.raster.w as f64, self.raster.h as f64);
        let k = (width * self.fraction / w).min(height / h);
        Ok((w * k, h * k))
    }
}

#[cfg(test)]
pub(crate) fn sample() -> Value {
    let mut png = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut png, 2, 1);
        encoder.set_color(png::ColorType::Rgba);
        let mut writer = encoder.write_header().unwrap();
        writer
            .write_image_data(&[220, 20, 20, 255, 0, 0, 0, 130])
            .unwrap();
    }
    serde_json::json!({"action":"insert_picture","png":STANDARD.encode(png),"widthPercent":50})
}
