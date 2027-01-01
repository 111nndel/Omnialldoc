//! Copy-only edits. Keep the active reader and the file it opened immutable.
use super::{
    Bookmark, Document, MAX_INPUT_BYTES, MAX_PAGES, PageLinks, TextZone, TextZoneKind, Value, parse,
};
use djvu_rs::{Rotation, TextLayer, djvm, djvu_mut::DjVuDocumentMut, text::Rect};
use std::io::{self, Write};

fn message(e: impl std::fmt::Display) -> String {
    e.to_string()
}

struct PdfBuffer(Vec<u8>);
impl Write for PdfBuffer {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if data.len() > MAX_INPUT_BYTES - self.0.len() {
            return Err(io::Error::other("PDF exceeds size limit"));
        }
        self.0.extend_from_slice(data);
        Ok(data.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

struct Trim<'a>(&'a Document);
impl djvu_rs::ExportObserver for Trim<'_> {
    fn on_progress(&mut self, _: usize, _: usize) {
        self.0.inner().enforce_cache_budget(0, &[]);
    }
}

fn range(doc: &Document, req: &Value) -> Result<std::ops::RangeInclusive<usize>, String> {
    let page = req["page"]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
        .ok_or("Missing page")?;
    crate::item_range(req, page, doc.page_count())
}

// The streaming writer accepts one target DPI for the entire selection.
// Fit even its largest colour raster inside the reader's existing pixel
// budget. Physical page size, text coordinates and native JB2 masks are
// independent of this setting. Match RenderSize::at_dpi rounding exactly.
fn print_dpi(doc: &Document, pages: &[usize]) -> Result<u32, String> {
    let mut dpi = djvu_rs::pdf::PdfOptions::default().dpi;
    for &index in pages {
        let p = doc.inner().page(index).map_err(message)?;
        if p.find_chunk(b"Sjbz").is_some() && p.find_chunk(b"BG44").is_none() {
            continue;
        }
        let native = f32::from(p.dpi().max(1));
        while dpi > 0 {
            let scale = (dpi as f32 / native).min(1.0);
            let dimension = |v: u16| ((f32::from(v) * scale).round() as u64).max(1);
            if dimension(p.width()) * dimension(p.height()) <= super::MAX_PIXELS {
                break;
            }
            dpi -= 1;
        }
        if dpi == 0 {
            return Err("Scan cannot fit the print pixel budget".into());
        }
    }
    Ok(dpi)
}

fn pdf(doc: &Document, req: &Value) -> Result<Vec<u8>, String> {
    let pages: Vec<_> = range(doc, req)?.collect();
    let count = pages.len();
    let dpi = print_dpi(doc, &pages)?;
    let opts = djvu_rs::pdf::PdfOptions::default()
        .with_dpi(dpi)
        .with_pages(Some(pages));
    let mut buffer = PdfBuffer(Vec::new());
    djvu_rs::pdf::djvu_to_pdf_writer_with_observer(doc.inner(), &opts, &mut buffer, &mut Trim(doc))
        .map_err(message)?;
    crate::office_pdf::verified(buffer.0, Some(count))
}

// Resolve names against the original directory before a merge renames components.
// Use the output directory's IDs, even when a numeric title masks a page number.
fn remap(
    items: &[Bookmark],
    links: &PageLinks,
    map: &[Option<usize>],
    ids: &[String],
) -> Vec<Bookmark> {
    let mut out = Vec::new();
    for b in items {
        let children = remap(&b.children, links, map, ids);
        let url = if let Some(index) = links.resolve(&b.url) {
            if let Some(target) = map[index] {
                format!("#{}", ids[target])
            } else {
                out.extend(children);
                continue;
            }
        } else if b.url.starts_with('#') {
            // An unresolved fragment must not start pointing at the other book.
            String::new()
        } else {
            b.url.clone()
        };
        out.push(Bookmark {
            title: b.title.clone(),
            url,
            children,
        });
    }
    out
}

// Deduplicating shared DJVI dictionaries needs extra copies in memory.
// Keep the original merge if the bundle is large or cannot be compacted.
fn compact_merge(output: Vec<u8>, count: usize) -> Vec<u8> {
    if output.len() <= 16 * 1024 * 1024
        && let Ok(reduced) = djvm::dedup_shared_components(&output)
        && !reduced.merged.is_empty()
        && reduced.document.len() < output.len()
        && parse(&reduced.document).is_ok_and(|doc| doc.page_count() == count)
    {
        return reduced.document;
    }
    output
}

fn organize(
    doc: &Document,
    first: &[u8],
    extra: &[u8],
    op: &str,
    req: &Value,
) -> Result<Vec<u8>, String> {
    let total = doc.page_count();
    let mut map: Vec<_> = (0..total).map(Some).collect();
    let mut second = None;
    let (mut output, count) = match op {
        "merge" => {
            let other = parse(extra)?;
            let n = total + other.page_count();
            if n > MAX_PAGES {
                return Err("Too many pages".into());
            }
            second = Some(other);
            let merged = djvm::merge(&[first, extra]).map_err(message)?;
            (compact_merge(merged, n), n)
        }
        "extract" | "remove" => {
            let selection = range(doc, req)?;
            let keep = op == "extract";
            let mut n = 0;
            for (p, to) in map.iter_mut().enumerate() {
                *to = if selection.contains(&p) == keep {
                    n += 1;
                    Some(n - 1)
                } else {
                    None
                };
            }
            if n == 0 {
                return Err("Cannot remove every page".into());
            }
            let data = if keep {
                djvm::split(first, *selection.start(), *selection.end() + 1).map_err(message)?
            } else {
                djvm::remove_pages(
                    first,
                    &selection.collect::<Vec<_>>(),
                    djvm::UnreachablePolicy::GarbageCollect,
                )
                .map_err(message)?
                .document
            };
            (data, n)
        }
        _ => return Err("Unknown edit".into()),
    };
    let has_outline = !doc.inner().bookmarks().is_empty()
        || second
            .as_ref()
            .is_some_and(|s| !s.inner().bookmarks().is_empty());
    if has_outline {
        // NAVM belongs to a bundle. Wrap a standalone page when it needs an outline.
        if output.get(12..16) != Some(b"DJVM") {
            output = djvm::merge(&[&output]).map_err(message)?;
        }
        let dest = parse(&output)?;
        let ids: Vec<_> = dest
            .inner()
            .component_directory()
            .map_err(message)?
            .into_iter()
            .filter(|e| e.kind == 'P')
            .map(|e| e.id)
            .collect();
        if ids.len() != count || ids.iter().any(|id| id.is_empty()) {
            return Err("Invalid component directory".into());
        }
        drop(dest);
        let mut outline = remap(doc.inner().bookmarks(), &PageLinks::new(doc), &map, &ids);
        if let Some(other) = second {
            let offsets: Vec<_> = (total..count).map(Some).collect();
            outline.extend(remap(
                other.inner().bookmarks(),
                &PageLinks::new(&other),
                &offsets,
                &ids,
            ));
        }
        let mut edit = DjVuDocumentMut::from_bytes(&output).map_err(message)?;
        drop(output);
        edit.set_bookmarks(&outline).map_err(message)?;
        output = edit.try_into_bytes().map_err(message)?;
    }
    if parse(&output)?.page_count() != count {
        return Err("Incomplete DjVu edit".into());
    }
    Ok(output)
}

fn layer(page: &djvu_rs::Page<'_>, req: &Value) -> Result<TextLayer, String> {
    if page
        .text()
        .map_err(message)?
        .is_some_and(|s| !s.trim().is_empty())
    {
        return Err("Page already contains text".into());
    }
    let words = req["words"]
        .as_array()
        .filter(|w| !w.is_empty() && w.len() <= 4096)
        .ok_or("Invalid OCR result")?;
    let (w, h) = (page.display_width(), page.display_height());
    if w.max(h) > 32767 {
        return Err("DjVu text coordinates out of range".into());
    }
    let inverse = match page.rotation() {
        Rotation::Cw90 => Rotation::Ccw90,
        Rotation::Ccw90 => Rotation::Cw90,
        r => r,
    };
    let mut text = String::new();
    let mut children = Vec::with_capacity(words.len());
    for word in words {
        let [l, t, r, b]: [f64; 4] =
            serde_json::from_value(word["rect"].clone()).map_err(message)?;
        if !(0. <= l && l < r && r <= 1. && 0. <= t && t < b && b <= 1.) {
            return Err("Invalid OCR bounds".into());
        }
        let x = (l * w as f64).floor() as u32;
        let y = (t * h as f64).floor() as u32;
        let rect = Rect {
            x,
            y,
            width: (r * w as f64).ceil() as u32 - x,
            height: (b * h as f64).ceil() as u32 - y,
        }
        .rotate(w, h, inverse);
        let value = word["text"]
            .as_str()
            .map(str::trim)
            .filter(|s| !s.is_empty() && s.len() <= 4096)
            .ok_or("Invalid OCR word")?;
        if !text.is_empty() {
            text.push(' ');
        }
        text.push_str(value);
        children.push(TextZone {
            kind: TextZoneKind::Word,
            rect,
            text: value.to_owned(),
            children: vec![],
        });
    }
    let rect = Rect {
        x: 0,
        y: 0,
        width: page.width(),
        height: page.height(),
    };
    Ok(TextLayer {
        zones: vec![TextZone {
            kind: TextZoneKind::Page,
            rect,
            text: text.clone(),
            children,
        }],
        text,
    })
}

// Only change the three orientation bits of a validated INFO chunk. No
// raster recompression or rewriting of shared dictionaries, outlines or text.
fn turn(doc: &Document, data: &[u8], req: &Value, op: &str) -> Result<Vec<u8>, String> {
    let mut copy = data.to_vec();
    let pages = range(doc, req)?;
    let angle = match op {
        "rotate_cw" => 1,
        "rotate_ccw" => 3,
        _ => 2,
    };
    let flags = [1, 5, 2, 6];
    let mut expected = Vec::new();
    for i in pages.clone() {
        let r = doc.inner().page_byte_range(i).ok_or("Missing page range")?;
        let raw = data
            .get(r.start as usize..r.end as usize)
            .ok_or("Invalid page range")?;
        let form = raw.strip_prefix(b"AT&T").unwrap_or(raw);
        let page = doc.inner().page(i).map_err(message)?;
        let info = page
            .raw_chunk(b"INFO")
            .filter(|v| v.len() >= 10)
            .ok_or("Missing DjVu orientation")?;
        if !form.starts_with(b"FORM")
            || form.get(8..16) != Some(b"DJVUINFO")
            || form.get(20..30) != info.get(..10)
        {
            return Err("Unsupported DjVu page layout".into());
        }
        let old = match page.rotation() {
            Rotation::None => 0,
            Rotation::Cw90 => 1,
            Rotation::Rot180 => 2,
            Rotation::Ccw90 => 3,
        };
        let next = (old + angle) % 4;
        copy[r.end as usize - form.len() + 29] = (info[9] & !7) | flags[next];
        expected.push(
            [
                Rotation::None,
                Rotation::Cw90,
                Rotation::Rot180,
                Rotation::Ccw90,
            ][next],
        );
    }
    let saved = parse(&copy)?;
    for (i, orientation) in pages.zip(expected) {
        if saved.inner().page(i).map_err(message)?.rotation() != orientation {
            return Err("Invalid DjVu rotation".into());
        }
    }
    Ok(copy)
}

pub(super) fn create(doc: &Document, input: &[u8], req: &Value) -> Result<Vec<u8>, String> {
    if req["op"] == "exportPdf" {
        return pdf(doc, req);
    }
    let op = req["action"].as_str().ok_or("Missing action")?;
    let size = req["size"]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
        .filter(|&n| n > 0 && n <= input.len())
        .ok_or("Invalid document size")?;
    let (data, extra) = input.split_at(size);
    if op != "merge" && !extra.is_empty() {
        return Err("Unexpected second document".into());
    }
    if matches!(op, "rotate_cw" | "rotate_ccw" | "rotate_180") {
        return turn(doc, data, req, op);
    }
    if matches!(op, "merge" | "remove" | "extract") {
        return organize(doc, data, extra, op, req);
    }
    let mut edit = DjVuDocumentMut::from_bytes(data).map_err(message)?;
    let mut checks = vec![];
    match op {
        "ocr" | "ocr_batch" => {
            let changes = if op == "ocr" {
                std::slice::from_ref(req)
            } else {
                req["changes"]
                    .as_array()
                    .filter(|v| (1..=16).contains(&v.len()))
                    .ok_or("Invalid OCR batch")?
                    .as_slice()
            };
            let mut seen = std::collections::BTreeSet::new();
            for change in changes {
                let index = *range(doc, change)?.start();
                if !seen.insert(index) {
                    return Err("Repeated OCR page".into());
                }
                let text = layer(&doc.page(index).map_err(message)?, change)?;
                edit.page_mut(index)
                    .map_err(message)?
                    .set_text_layer(&text)
                    .map_err(message)?;
                checks.push((index, text.text));
            }
        }
        "metadata" => {
            let mut meta = doc.inner().metadata().map_err(message)?.unwrap_or_default();
            let field = |key: &str| -> Result<Option<String>, String> {
                let value = req[key]
                    .as_str()
                    .map(str::trim)
                    .filter(|s| s.len() <= 4096 && !s.contains('\0'))
                    .ok_or("Invalid metadata")?;
                Ok((!value.is_empty()).then(|| value.to_owned()))
            };
            meta.title = field("title")?;
            meta.author = field("author")?;
            edit.set_metadata(&meta).map_err(message)?;
        }
        _ => return Err("Invalid DjVu action".into()),
    }
    let output = edit.try_into_bytes().map_err(message)?;
    let saved = parse(&output)?;
    if saved.page_count() != doc.page_count() {
        return Err("Missing pages".into());
    }
    for (index, text) in checks {
        if saved
            .page(index)
            .map_err(message)?
            .text()
            .map_err(message)?
            .as_deref()
            != Some(&text)
        {
            return Err("Missing OCR text".into());
        }
    }
    Ok(output)
}
