//! Only process the print stream just produced by GridCraft. It uses a
//! predefined, unembedded UniGB font for all text outside its Latin fonts.
//! Give Cyrillic runs a real embedded face and ToUnicode, sharing it between
//! sheets. Keep unrelated scripts and graphics in their original resources.
use super::MAX_INPUT_BYTES;
use pdfcraft_cos::{
    Dict, Document, Object, PdfString, SaveOptions, Stream,
    content::{self, Op},
    write_full,
};
use pdfcraft_fonts::{document_latin_fonts, embedding, pdf::Metrics};
use std::sync::Arc;

// The last used column is normally the edge of GridCraft's clip rectangle.
// Give text the same overflow room it gets inside a sheet, but only on the
// existing last horizontal page, and never outside an explicit print area.
pub(super) fn allow_overflow(
    book: &gridcraft_model::Workbook,
    plan: &mut gridcraft_engine::cmd::print::SheetLayout,
) {
    let Some(sh) = book.sheet(plan.sheet) else {
        return;
    };
    let st = &plan.settings;
    if st.print_area.is_some()
        || st.center_h
        || st.gridlines
        || st.headings
        || sh.right_to_left
        || plan.title_cols.is_some()
    {
        return;
    }
    let Some((start, end)) = plan.col_bands.last_mut() else {
        return;
    };
    if *end != plan.area.end.col {
        return;
    }
    let free = (plan.page_w - plan.margins[0] - plan.margins[1]) / (0.75 * plan.scale);
    let mut left = free - (*start..=*end).map(|c| sh.col_width(c)).sum::<f32>();
    // Keep sparse sheets sparse, even if a file sets extremely narrow columns.
    for col in *end + 1..gridcraft_core::MAX_COLS.min(*end + 17) {
        let width = sh.col_width(col);
        if width <= 0.0 || width > left || st.col_breaks.contains(&col) {
            break;
        }
        left -= width;
        *end = col;
    }
    plan.area.end.col = *end;
}

struct Face {
    reference: Object,
    metrics: Metrics,
}

impl Face {
    fn new(doc: &mut Document) -> Result<Self, String> {
        let face = document_latin_fonts(false)
            .into_iter()
            .next()
            .ok_or("Missing print font")?;
        let mut fonts = Dict::default();
        let name = embedding::embed(doc, &mut fonts, face.bytes, "Inter")?;
        let reference = fonts
            .get(name.as_bytes())
            .cloned()
            .ok_or("Missing font resource")?;
        let font = doc.dict(&reference).ok_or("Invalid embedded print font")?;
        Ok(Self {
            reference,
            metrics: Metrics::from_dict(doc, &font),
        })
    }
}
const FONT: &[u8] = b"AocInter";
fn cyrillic(c: char) -> bool {
    matches!(c, '\u{400}'..='\u{52f}')
}
fn replace_runs(raw: &[u8], cid: &[u8], face: &Face) -> Result<Option<Vec<u8>>, String> {
    let mut font = None;
    let mut output = Vec::new();
    let mut copied = 0;
    for op in content::ops(raw) {
        if op.is("Tf") {
            font = (op.name(0) == Some(cid)).then_some(op);
            continue;
        }
        let Some(tf) = &font else { continue };
        if !op.is("Tj") {
            continue;
        }
        let bytes = &op
            .back(0)
            .and_then(Object::as_string)
            .ok_or("Invalid print string")?
            .bytes;
        if bytes.len() % 2 != 0 {
            return Err("Invalid UTF-16 print string".into());
        }
        let units: Vec<_> = bytes
            .chunks_exact(2)
            .map(|p| u16::from_be_bytes([p[0], p[1]]))
            .collect();
        let text = String::from_utf16(&units).map_err(|e| e.to_string())?;
        if !text.chars().any(cyrillic) {
            continue;
        }
        output.extend_from_slice(&raw[copied..op.span.start]);
        let mut local = tf.clone();
        local.operands[0] = Object::Name(FONT.to_vec());
        let mut remaining = text.as_str();
        while let Some(first) = remaining.chars().next() {
            let use_face = cyrillic(first);
            let end = remaining
                .find(|c| cyrillic(c) != use_face)
                .unwrap_or(remaining.len());
            let (part, tail) = remaining.split_at(end);
            remaining = tail;
            let encoded = if use_face {
                face.metrics
                    .encode(part)
                    .ok_or("Unsupported Cyrillic print glyph")?
            } else {
                part.encode_utf16().flat_map(u16::to_be_bytes).collect()
            };
            content::write_op(if use_face { &local } else { tf }, &mut output);
            content::write_op(
                &Op::new(
                    "Tj",
                    vec![Object::String(PdfString {
                        bytes: encoded,
                        hex: true,
                    })],
                ),
                &mut output,
            );
        }
        content::write_op(tf, &mut output);
        copied = op.span.end;
        if output.len() > MAX_INPUT_BYTES {
            return Err("Oversized sheet text".into());
        }
    }
    if copied == 0 {
        return Ok(None);
    }
    output.extend_from_slice(&raw[copied..]);
    Ok(Some(output))
}

pub(super) fn embed_cyrillic(bytes: Vec<u8>) -> Result<Vec<u8>, String> {
    if bytes.len() > MAX_INPUT_BYTES {
        return Err("Oversized PDF".into());
    }
    if !bytes
        .windows(b"/UniGB-UTF16-H".len())
        .any(|s| s == b"/UniGB-UTF16-H")
    {
        return Ok(bytes);
    }
    let bytes = Arc::new(bytes);
    let mut doc = Document::open(bytes.clone()).map_err(|e| e.to_string())?;
    let mut face = None;
    let mut changed = false;
    for page in pdfcraft_model::pages(&doc) {
        let Some(mut resources) = page.dict.get(b"Resources").and_then(|o| doc.dict(o)) else {
            continue;
        };
        let Some(mut fonts) = resources.get(b"Font").and_then(|o| doc.dict(o)) else {
            continue;
        };
        let Some(cid) = fonts.iter().find_map(|(name, item)| {
            let font = doc.dict(item)?;
            (font.name(b"Encoding") == Some(b"UniGB-UTF16-H")).then(|| name.clone())
        }) else {
            continue;
        };
        let id = page
            .dict
            .reference(b"Contents")
            .ok_or("Missing print content")?;
        let raw = match &*doc.get(id) {
            Object::Stream(stream) => stream
                .decoded_within(MAX_INPUT_BYTES)
                .map_err(|e| e.to_string())?,
            _ => return Err("Invalid print content".into()),
        };
        let face = match &face {
            Some(f) => f,
            None => face.insert(Face::new(&mut doc)?),
        };
        let Some(content) = replace_runs(&raw, &cid, face)? else {
            continue;
        };
        fonts.set(FONT.to_vec(), face.reference.clone());
        resources.set(b"Font".to_vec(), Object::Dict(fonts));
        doc.set(id, Object::Stream(Stream::flate(Dict::default(), &content)));
        doc.update_dict(page.obj, |d| {
            d.set(b"Resources".to_vec(), Object::Dict(resources))
        })
        .map_err(|e| e.to_string())?;
        changed = true;
    }
    if changed {
        return write_full(&doc, &SaveOptions::default()).map_err(|e| e.to_string());
    }
    drop(doc);
    Ok(Arc::unwrap_or_clone(bytes))
}
