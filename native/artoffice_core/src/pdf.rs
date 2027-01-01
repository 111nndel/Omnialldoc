//! Pinned PDFCraft page structure, annotations and text edits.
//! Navigation reads the upstream outline without executing bookmark actions.
mod forms;
mod page_labels;
mod marks;
mod pictures;
mod security;
use std::{fmt::Write as _, sync::Arc};
use pdfcraft_annot::{
    Meta, NewAnnotation, NoteIcon, Shape, Style, add_annotation, delete_annotation, set_contents,
};
use pdfcraft_cos::{Document,Dict,Object,SaveOptions,write_full};
use pdfcraft_edit::{BlockStyle, TextBlock, TextSession, reading_blocks_checked, stamp, text::register_text_font, text_blocks};
use pdfcraft_fonts::{document_latin_fonts, embedding::covers, pdf::Metrics, wrap_with};
use pdfcraft_model::{pages,Page};
use serde_json::{json,Value as J};
use super::{AcResult,decode,protect,MAX_INPUT_BYTES,MAX_TEXT_BYTES};

fn parse(data:&[u8])->Result<Document,String>{
    if !data.starts_with(b"%PDF-"){return Err("Expected PDF header %PDF-".into());}
    open_pdf(Arc::new(data.to_vec()))
}
fn open_pdf(data: Arc<Vec<u8>>) -> Result<Document, String> {
    Document::open(data).map_err(|e| format!("PDFCraft open: {e}"))
}
fn save(doc:&Document)->Result<Vec<u8>,String>{
    let out=write_full(doc,&SaveOptions::default())
        .map_err(|e|format!("PDFCraft write: {e}"))?;
    if out.len()>MAX_INPUT_BYTES{return Err("PDF output larger than 64 MiB".into());}
    let out = Arc::new(out);
    let reread = open_pdf(Arc::clone(&out))?;
    if pages(&reread).is_empty(){return Err("Saved PDF has no readable pages".into());}
    drop(reread);
    Ok(Arc::unwrap_or_clone(out))
}
/// Replace a possibly nested page tree with a flat tree, preserving effective
/// inherited attributes on every page. No attempt to fix complex form/bookmark
/// semantics; do not assume full fidelity for such files.
fn set_order(doc:&mut Document,sequence:&[Page])->Result<(),String>{
    if sequence.is_empty(){return Err("Cannot remove all PDF pages".into());}
    let catalog=doc.root().ok_or("No PDF Catalog")?;
    let root=doc.get(catalog).as_dict()
        .and_then(|d|d.reference(b"Pages")).ok_or("No PDF page-tree root")?;
    for page in sequence {
        doc.update_dict(page.obj,|d|{
            for k in [b"Resources".as_slice(),b"MediaBox",b"CropBox",b"Rotate"] {
                if !d.contains(k) {
                    if let Some(value)=page.dict.get(k) {d.set(k.to_vec(),value.clone());}
                }
            }
            d.set(b"Parent".to_vec(),Object::Ref(root));
        }).map_err(|e|format!("Cannot update PDF page: {e}"))?;
    }
    doc.update_dict(root,|d|{
        d.set(b"Type".to_vec(),Object::name("Pages"));
        d.set(b"Kids".to_vec(),Object::Array(sequence.iter().map(|p|Object::Ref(p.obj)).collect()));
        d.set(b"Count".to_vec(),Object::Int(sequence.len() as i64));
        for key in [b"Resources".as_slice(),b"MediaBox",b"CropBox",b"Rotate",b"Parent"]{d.remove(key);}
    }).map_err(|e|format!("Cannot update PDF page tree: {e}"))?;
    Ok(())
}
fn blank_page(doc:&mut Document,width:f64,height:f64)->Page{
    let mut d=Dict::new();
    d.set(b"Type".to_vec(),Object::name("Page"));
    d.set(b"MediaBox".to_vec(),Object::Array(vec![
        Object::Int(0),Object::Int(0),Object::Real(width),Object::Real(height)
    ]));
    d.set(b"Resources".to_vec(),Object::Dict(Dict::new()));
    let obj=doc.add(d.clone());
    Page{obj,dict:d}
}

// PDF annotation /F flags. Locked protects placement/deletion; LockedContents
// protects the text. ReadOnly protects both.
const NOTE_READ_ONLY: i64 = 1 << 6;
const NOTE_LOCKED: i64 = 1 << 7;
const NOTE_LOCKED_CONTENTS: i64 = 1 << 9;
const NOTE_EDIT_FORBIDDEN: i64 = NOTE_READ_ONLY | NOTE_LOCKED_CONTENTS;
const NOTE_DELETE_FORBIDDEN: i64 = NOTE_READ_ONLY | NOTE_LOCKED;

fn can_annotate(doc: &Document) -> bool {
    doc.permissions().is_none_or(|permissions| permissions.annotate())
}

fn note_text_and_flags(doc: &Document, entry: &Object) -> Option<(String, i64)> {
    let item = doc.resolve(entry);
    let dict = item.as_dict()?;
    if dict.name(b"Subtype") != Some(b"Text") { return None; }
    let contents = doc.resolve(dict.get(b"Contents")?);
    let text = contents.as_string().filter(|text| text.bytes.len() <= 16 * 1024)?;
    let flags = dict.get(b"F").and_then(|value| doc.resolve(value).as_int()).unwrap_or(0);
    Some((text.to_text(), flags))
}

fn requested_note_text(request: &J) -> Result<&str, String> {
    request["text"].as_str().map(str::trim)
        .filter(|text| !text.is_empty() && text.len() <= 4096 && !text.contains('\0'))
        .ok_or_else(|| "Expected a non-empty PDF note up to 4096 bytes".into())
}

fn text_notes(doc: &Document, all: &[Page]) -> Vec<J> {
    let mut notes = Vec::new();
    let allowed = can_annotate(doc);
    for (page, source) in all.iter().enumerate() {
        let Some(entries) = source.dict.get(b"Annots").map(|value| doc.resolve(value)) else { continue };
        let Some(entries) = entries.as_array() else { continue };
        for (annotation, entry) in entries.iter().take(4096).enumerate() {
            let Some((text, flags)) = note_text_and_flags(doc, entry) else { continue };
            notes.push(json!({
                "page": page, "text": text, "annotation": annotation,
                "editable": allowed && flags & NOTE_EDIT_FORBIDDEN == 0,
                "removable": allowed && flags & NOTE_DELETE_FORBIDDEN == 0,
            }));
            if notes.len() == 1024 { return notes; }
        }
    }
    notes
}

const MAX_TEXT_BLOCKS: usize = 256;
const MAX_BLOCK_BYTES: usize = 16 * 1024;

fn editable_block(block: &TextBlock) -> bool {
    !block.invisible
        && !block.editor_text.trim().is_empty()
        && block.editor_text.len() <= MAX_BLOCK_BYTES
        && block.editor_text.chars().count() <= 4096
        && !block.editor_text.contains('\u{fffd}')
}

fn embedded_text_font(doc: &mut Document, page: &Page, index: usize, bytes: &[u8]) -> Result<(String, Dict, Metrics), String> {
    let name = register_text_font(doc, index, bytes).map_err(|err| err.to_string())?;
    let installed = doc.get(page.obj);
    let resources = installed.as_dict().and_then(|d| d.get(b"Resources"))
        .and_then(|o| doc.dict(o)).ok_or("Missing PDF page resources")?;
    let fonts = resources.get(b"Font").and_then(|o| doc.dict(o))
        .ok_or("Missing PDF page fonts")?;
    let font = fonts.get(name.as_bytes()).and_then(|o| doc.dict(o))
        .ok_or("Missing embedded PDF text font")?;
    Ok((name, resources, Metrics::from_dict(doc, &font)))
}

fn stamp_text(doc: &mut Document, page: &Page, index: usize, tag: &str, content: String, resources: Dict) -> Result<(), String> {
    stamp(doc, index, tag, content.into_bytes()).map_err(|err| err.to_string())?;
    // stamp adds Helvetica for its own marks. Our text streams already have a
    // font, so preserve their resource dictionary and any existing PCHelv.
    doc.update_dict(page.obj, |d| d.set(b"Resources".to_vec(), Object::Dict(resources)))
        .map_err(|err| err.to_string())
}

fn write_text_hex(content: &mut String, bytes: &[u8]) -> std::fmt::Result {
    content.push('<');
    for byte in bytes {
        write!(content, "{byte:02X}")?;
    }
    content.push_str("> Tj\n");
    Ok(())
}

fn add_ocr_layer(doc: &mut Document, page: &Page, index: usize, request: &J) -> Result<(), String> {
    if doc.permissions().is_some_and(|permission| !permission.modify()) {
        return Err("This PDF restricts content editing".into());
    }
    let words = request["words"].as_array().filter(|words| (1..=4096).contains(&words.len()))
        .ok_or("Expected recognized words with positions")?;
    let source = reading_blocks_checked(doc, index).map_err(|err| err.to_string())?;
    if source.truncated {
        return Err("Could not check all existing text on this PDF page".into());
    }
    if source.blocks.iter().any(|block| !block.text.trim().is_empty()) {
        return Err("This PDF page already contains searchable text".into());
    }
    let (width, height) = page.display_size(doc);
    if ![width, height].iter().all(|n| n.is_finite() && *n > 0.0 && *n <= 10_000_000.0) {
        return Err("Invalid PDF page dimensions".into());
    }
    let face = document_latin_fonts(false).into_iter().next().ok_or("PDF OCR font unavailable")?;
    let (name, resources, metrics) = embedded_text_font(doc, page, index, face.bytes)?;
    let matrix = page.view_matrix(doc).map(|n| format!("{n:.9}")).join(" ");
    let mut content = format!("q\n{matrix} cm\n/OCR BMC\nBT\n3 Tr\n/{name} 1 Tf\n0 Tc 0 Tw 100 Tz 0 Ts\n");
    let mut text_bytes = 0;
    for word in words {
        let text = word["text"].as_str()
            .filter(|text| !text.trim().is_empty() && text.len() <= 1024 && !text.chars().any(char::is_control))
            .ok_or("Invalid OCR word")?;
        text_bytes += text.len();
        if text_bytes > 256 * 1024 {
            return Err("Too much OCR text on this PDF page".into());
        }
        let coords = word["rect"].as_array().filter(|rect| rect.len() == 4)
            .ok_or("Missing OCR word bounds")?;
        let mut rect = [0.0; 4];
        for (index, value) in coords.iter().enumerate() {
            rect[index] = value.as_f64().filter(|n| (0.0..=1.0).contains(n))
                .ok_or("OCR bounds must be inside the PDF page")?;
        }
        let [left, top, right, bottom] = rect;
        if left >= right || top >= bottom {
            return Err("Empty OCR word bounds".into());
        }
        let encoded = metrics.encode(text).ok_or("The PDF OCR font does not support all recognized characters")?;
        let advance = metrics.codes(&encoded).into_iter().map(|(code, _)| metrics.width(code)).sum::<f64>();
        if advance <= 0.0 {
            return Err("Invalid OCR word advance".into());
        }
        let x_scale = (right - left) * width / advance;
        let y_scale = (bottom - top) * height / (metrics.ascent - metrics.descent);
        let x = left * width;
        let y = (1.0 - bottom) * height - metrics.descent * y_scale;
        writeln!(content, "{x_scale:.8} 0 0 {y_scale:.8} {x:.6} {y:.6} Tm").map_err(|e| e.to_string())?;
        write_text_hex(&mut content, &encoded).map_err(|e| e.to_string())?;
    }
    content.push_str("ET\nEMC\nQ\n");
    stamp_text(doc, page, index, "AOCOcr", content, resources)
}

fn insert_text(doc: &mut Document, page: &Page, index: usize, request: &J) -> Result<(), String> {
    if doc.permissions().is_some_and(|permission| !permission.modify()) {
        return Err("This PDF restricts content editing".into());
    }
    let text = request["text"].as_str().map(str::trim)
        .filter(|text| !text.is_empty() && text.len() <= 4000 && text.chars().count() <= 1000
            && !text.chars().any(|c| c.is_control() && !matches!(c, '\n' | '\r')))
        .ok_or("Expected text up to 1000 characters")?;
    let coordinate = |key| request[key].as_f64().filter(|n| (0.0..=1.0).contains(n))
        .ok_or("Choose a position inside the PDF page");
    let size = request["size"].as_f64().filter(|n| (8.0..=72.0).contains(n))
        .ok_or("Invalid PDF text size")?;
    let (width, height) = page.display_size(doc);
    if ![width, height].iter().all(|n| n.is_finite() && *n > 0.0 && *n <= 10_000_000.0) {
        return Err("Invalid PDF page dimensions".into());
    }
    let left = coordinate("x")? * width;
    let top = (1.0 - coordinate("y")?) * height;
    let available = width - left - 2.0;
    let no_room = "The text does not fit here. Choose another position or a smaller size.";
    if available < size || top < size {
        return Err(no_room.into());
    }
    let face = document_latin_fonts(false).into_iter().find(|face| covers(face.bytes, text))
        .ok_or("The PDF insertion font does not support all characters in this text")?;
    let (name, resources, metrics) = embedded_text_font(doc, page, index, face.bytes)?;
    let advance = |bytes: &[u8]| metrics.codes(bytes).into_iter()
        .map(|(code, _)| metrics.width(code) * size).sum::<f64>();
    let lines = wrap_with(text, size, available, |s, _| {
        metrics.encode(s).map_or(f64::INFINITY, |bytes| advance(&bytes))
    });
    let leading = size * 1.25;
    let first_baseline = top - metrics.ascent * size;
    if first_baseline - leading * lines.len().saturating_sub(1) as f64 + metrics.descent * size < 1.0 {
        return Err(no_room.into());
    }
    let matrix = page.view_matrix(doc).map(|n| format!("{n:.9}")).join(" ");
    let mut content = format!("q\n{matrix} cm\n0 g\nBT /{name} {size:.4} Tf\n");
    for (i, line) in lines.iter().enumerate() {
        let bytes = metrics.encode(line).ok_or("Could not encode the inserted PDF text")?;
        if advance(&bytes) > available + 0.001 {
            return Err(no_room.into());
        }
        let baseline = first_baseline - leading * i as f64;
        writeln!(content, "1 0 0 1 {left:.6} {baseline:.6} Tm").map_err(|e| e.to_string())?;
        write_text_hex(&mut content, &bytes).map_err(|e| e.to_string())?;
    }
    content.push_str("ET\nQ\n");
    stamp_text(doc, page, index, "AOCText", content, resources)
}

// PDFCraft reading blocks include forms and OCR text. Return a paragraph
// rectangle rather than estimating individual character positions.
fn search_rect(doc: &Document, page: &Page, [x0, y0, x1, y1]: [f64; 4]) -> Option<[f64; 4]> {
    let [a, b, c, d, e, f] = page.view_matrix(doc);
    let (width, height) = page.display_size(doc);
    let det = a * d - b * c;
    let point = |x: f64, y: f64| [
        ((d * (x - e) - c * (y - f)) / det / width).clamp(0.0, 1.0),
        (1.0 - (a * (y - f) - b * (x - e)) / det / height).clamp(0.0, 1.0),
    ];
    let [ax, ay] = point(x0, y0);
    let [bx, by] = point(x1, y1);
    let rect = [ax.min(bx), ay.min(by), ax.max(bx), ay.max(by)];
    (rect.iter().all(|n| n.is_finite()) && rect[0] < rect[2] && rect[1] < rect[3])
        .then_some(rect)
}

fn search_pages(doc: &Document, request: &J) -> Result<Vec<u8>, String> {
    let needle = request["query"].as_str().filter(|text| text.len() <= 1024)
        .ok_or("Invalid PDF search query")?;
    let needle = needle.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase();
    if needle.is_empty() { return Err("Empty PDF search query".into()); }
    let all = pages(doc);
    if !(1..=10000).contains(&all.len()) { return Err("PDF page count out of bounds".into()); }
    let start = request["start"].as_u64().filter(|n| *n < all.len() as u64)
        .ok_or("Invalid PDF search start page")? as usize;
    let limit = request["limit"].as_u64().filter(|n| (1..=512).contains(n))
        .ok_or("Invalid PDF search result limit")? as usize;
    let mut hits = Vec::new();
    let mut incomplete = false;
    let mut next = start;
    let timer = std::time::Instant::now();
    for (index, page) in all.iter().enumerate().skip(start).take(24) {
        next = index + 1;
        match reading_blocks_checked(doc, index) {
            Ok(result) => {
                incomplete |= result.truncated;
                for block in result.blocks {
                    if !block.text.split_whitespace().collect::<Vec<_>>().join(" ")
                        .to_lowercase().contains(&needle) { continue; }
                    let Some(rect) = search_rect(doc, page, block.rect) else { continue; };
                    if hits.len() == limit {
                        return serde_json::to_vec(&json!({
                            "hits":hits, "next":next, "incomplete":true, "capped":true
                        })).map_err(|err| err.to_string());
                    }
                    hits.push(json!({"page":index,"rect":rect}));
                }
            }
            Err(_) => incomplete = true,
        }
        // Yield between batches so navigation and edits can use the same worker.
        if timer.elapsed().as_millis() >= 150 { break; }
    }
    serde_json::to_vec(&json!({
        "hits":hits,"next":next,"incomplete":incomplete,"capped":false
    })).map_err(|err| err.to_string())
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_pdf_find(data: *const u8, len: usize, query: *const u8, query_len: usize) -> AcResult {
    protect(|| {
        let doc = parse(decode(data, len, MAX_INPUT_BYTES)?)?;
        let request = serde_json::from_slice(decode(query, query_len, 4096)?)
            .map_err(|err| err.to_string())?;
        search_pages(&doc, &request)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_pdf_page_images(data: *const u8, len: usize, page: usize) -> AcResult {
    protect(|| {
        let doc = parse(decode(data, len, MAX_INPUT_BYTES)?)?;
        pictures::list(&doc, page)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_pdf_text_blocks(data: *const u8, len: usize, page: usize) -> AcResult {
    protect(|| {
        let doc = parse(decode(data, len, MAX_INPUT_BYTES)?)?;
        if doc.permissions().is_some_and(|permission| !permission.modify()) {
            return Err("This PDF restricts content editing".into());
        }
        let blocks = text_blocks(&doc, page).map_err(|err| err.to_string())?;
        let mut visible = blocks.iter().enumerate().filter(|(_, block)| editable_block(block));
        let items: Vec<J> = visible.by_ref().take(MAX_TEXT_BLOCKS)
            .map(|(id, block)| json!({"id":id,"text":block.editor_text}))
            .collect();
        serde_json::to_vec(&json!({"blocks":items,"limited":visible.next().is_some()}))
            .map_err(|err| err.to_string())
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_pdf_create(_: *const u8,_:usize)->AcResult{
    protect(||{
        let mut doc=Document::new_empty();
        let page=blank_page(&mut doc,595.0,842.0);
        set_order(&mut doc,&[page])?;
        save(&doc)
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn ac_pdf_inspect(data:*const u8,n:usize)->AcResult{
    protect(||{
        let doc=parse(decode(data,n,MAX_INPUT_BYTES)?)?;
        let all=pages(&doc);
        if all.is_empty(){return Err("PDF contains no accessible pages".into());}
        if all.len()>10000 {return Err("PDF preview limited to 10000 pages".into());}
        serde_json::to_vec(&summary(&doc, &all)).map_err(|e|e.to_string())
    })
}

pub(super) fn summary(doc: &Document, all: &[Page]) -> J {
    let meta: Vec<J> = all.iter().enumerate().map(|(i, page)| {
        let (width, height) = page.display_size(doc);
        json!({"index": i, "width": width, "height": height, "rotation": page.rotation(doc)})
    }).collect();
    let outline = pdfcraft_organize::bookmark_page(doc, 0, 4096);
    let bookmarks: Vec<J> = outline.bookmarks.into_iter().map(|entry| json!({
        "title": entry.title.chars().take(512).collect::<String>(),
        "page": entry.page.filter(|&page| page < all.len()),
        "depth": entry.path.len().saturating_sub(1),
    })).collect();
    json!({
        "type": "pdf", "engine": "pdfcraft-cos-model", "pageCount": meta.len(),
        "signed": pdfcraft_sign::has_signatures(doc),
        "encrypted": doc.security().is_some(),
        "canModify": doc.permissions().is_none_or(|permission| permission.modify()),
        "canAnnotate": can_annotate(doc),
        "canCopy": doc.permissions().is_none_or(|permissions| permissions.copy()),
        "pages": meta,
        "bookmarks": bookmarks,
        "form": forms::preview(doc),
        "notes": text_notes(doc, all),
        "outlineLimited": outline.next.is_some(),
        "warnings": [
            "Page contents are not rendered in this preview.",
            "Structure edits to complex PDF may alter forms, bookmarks, annotations or metadata.",
            "Digital signatures are invalidated by editing and re-saving."
        ]
    })
}

/// Combine two PDFs in the supplied order, preserving the inputs.
#[unsafe(no_mangle)]
pub extern "C" fn ac_pdf_merge(
    first: *const u8,
    first_len: usize,
    second: *const u8,
    second_len: usize,
    request: *const u8,
    request_len: usize,
) -> AcResult {
    protect(|| {
        if first_len.checked_add(second_len).is_none_or(|total| total > MAX_INPUT_BYTES) {
            return Err("PDF merge inputs larger than 64 MiB".into());
        }
        let input = [
            decode(first, first_len, MAX_INPUT_BYTES)?,
            decode(second, second_len, MAX_INPUT_BYTES)?,
        ];
        let names: [String; 2] = serde_json::from_slice(decode(request, request_len, 8192)?)
            .map_err(|e| format!("Invalid PDF merge titles: {e}"))?;
        let mut count = 0;
        let mut combiner = pdfcraft_organize::Combiner::new();
        for (bytes, name) in input.into_iter().zip(&names) {
            let doc = parse(bytes)?;
            if doc.permissions().is_some_and(|permission| !permission.extract_pages()) {
                return Err("A source PDF restricts page extraction".into());
            }
            let pages = pages(&doc).len();
            if pages == 0 {
                return Err("PDF contains no accessible pages".into());
            }
            count += pages;
            if count > 10000 {
                return Err("Merged PDF exceeds 10000 pages".into());
            }
            let title: String = name.chars().filter(|c| !c.is_control()).take(200).collect();
            let title = if title.trim().is_empty() { "PDF" } else { title.trim() };
            combiner.add(title, &doc, None).map_err(|e| e.to_string())?;
        }
        let merged = combiner.finish().map_err(|e| e.to_string())?;
        save(&merged)
    })
}

fn page_selection(j: &J, index: usize, count: usize) -> Result<Vec<usize>, String> {
    let indices = if let Some(selection) = j.get("pages") {
        let list = selection.as_array().filter(|a| !a.is_empty() && a.len() <= count)
            .ok_or("Invalid PDF page list")?;
        if j.get("through").is_some() || j.get("subset").is_some() {
            return Err("Conflicting PDF page selections".into());
        }
        let mut seen = vec![false; count];
        let mut order = Vec::with_capacity(list.len());
        for page in list {
            let at = page.as_u64().and_then(|n| usize::try_from(n).ok())
                .filter(|&n| n < count).ok_or("Invalid PDF page list")?;
            if seen[at] { return Err("Duplicate PDF page".into()); }
            seen[at] = true;
            order.push(at);
        }
        order
    } else {
        super::item_range(&j, index, count)?.collect::<Vec<_>>()
    };
    Ok(indices)
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_pdf_edit(data:*const u8,n:usize,req:*const u8,req_len:usize)->AcResult{
    protect(||{
        let input=decode(data,n,MAX_INPUT_BYTES)?;
        let text=std::str::from_utf8(decode(req,req_len,MAX_TEXT_BYTES)?)
            .map_err(|_|"Invalid PDF request encoding")?;
        let j:J=serde_json::from_str(text).map_err(|e|format!("Invalid PDF JSON: {e}"))?;
        let action=j.get("action").and_then(J::as_str).ok_or("Missing action")?;
        let index=j.get("page").and_then(J::as_u64)
            .and_then(|n|usize::try_from(n).ok()).ok_or("Missing or invalid page")?;
        let mut doc=parse(input)?;
        let mut all=pages(&doc);
        if all.len()>10000{return Err("PDF too many pages".into());}
        if index>=all.len(){return Err("PDF page out of range".into());}
        if matches!(action, "encrypt_pdf" | "sign_pdf" | "redact_pdf") {
            return security::export(&mut doc, &all[index], index, &j, action);
        }
        if matches!(action, "draw" | "add_note" | "edit_note" | "delete_note") && !can_annotate(&doc) {
            return Err("This PDF restricts annotation editing".into());
        }
        if matches!(action, "rotate_cw" | "rotate_ccw" | "rotate_180" | "insert_blank" |
            "duplicate" | "delete" | "reverse_pages" | "move_to" | "move_up" | "move_down" | "collate_scans")
            && doc.permissions().is_some_and(|p| !p.modify() && !p.assemble()) {
            return Err("This PDF restricts page organization".into());
        }
        match action {
            "insert_picture" | "edit_picture" => pictures::edit(&mut doc, &all[index], index, &j)?,
            "number_pages" | "watermark" => page_labels::apply(&mut doc, &all, index, action, &j)?,
            "fill_form" => forms::fill(&mut doc, &j)?,
            "draw" => marks::draw(&mut doc, &all[index], index, &j["drawing"])?,
            "ocr_batch" => {
                let changes = j["changes"].as_array().filter(|v| (1..=16).contains(&v.len()))
                    .ok_or("Invalid OCR batch")?;
                let mut seen = std::collections::BTreeSet::new();
                for change in changes {
                    let i = change["page"].as_u64().and_then(|v|usize::try_from(v).ok())
                        .filter(|&i| i < all.len() && seen.insert(i)).ok_or("Invalid OCR page")?;
                    add_ocr_layer(&mut doc, &all[i], i, change)?;
                }
            }
            "add_ocr_layer" => add_ocr_layer(&mut doc, &all[index], index, &j)?,
            "insert_text" => insert_text(&mut doc, &all[index], index, &j)?,
            "replace_text_block" => {
                if doc.permissions().is_some_and(|permission| !permission.modify()) {
                    return Err("This PDF restricts content editing".into());
                }
                let id = j["block"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .ok_or("Missing PDF text block")?;
                let text = j["text"].as_str().filter(|text| {
                    !text.trim().is_empty() && text.len() <= MAX_BLOCK_BYTES
                        && text.chars().count() <= 4096
                        && !text.chars().any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
                }).ok_or("Expected PDF text up to 4096 characters")?;
                let session = TextSession::open(&doc, index, id).map_err(|err| err.to_string())?;
                let source = session.source();
                if !editable_block(source) || j["original"].as_str() != Some(&source.editor_text) {
                    return Err("The selected PDF text is unavailable or has changed".into());
                }
                if source.editor_text == text {
                    return Ok(input.to_vec());
                }
                session.commit(&mut doc, Some(text), &BlockStyle::default())
                    .map_err(|err| err.to_string())?;
            },
            "add_note" => {
                let text = requested_note_text(&j)?;
                let [left, bottom, right, top] = all[index].crop(&doc);
                let margin = 12.0_f64.min((right-left).abs()/4.0).min((top-bottom).abs()/4.0);
                let shape = Shape::Note { at: [left+margin, top-margin], icon: NoteIcon::Comment };
                let note = NewAnnotation {
                    page: index,
                    style: Style::default_for(&shape),
                    shape,
                    contents: text.to_owned(),
                    author: String::new(),
                };
                add_annotation(&mut doc, &note, &Meta::default()).map_err(|err| err.to_string())?;
            },
            "edit_note" | "delete_note" => {
                let annotation = j["annotation"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .filter(|&slot| slot < 4096).ok_or("Missing PDF note identifier")?;
                let note = all[index].dict.get(b"Annots").map(|value| doc.resolve(value))
                    .and_then(|value| note_text_and_flags(&doc, value.as_array()?.get(annotation)?));
                let (original, flags) = note.ok_or("The selected PDF note is unavailable or has changed")?;
                if j["original"].as_str() != Some(original.as_str()) {
                    return Err("The selected PDF note is unavailable or has changed".into());
                }
                if action == "edit_note" {
                    if flags & NOTE_EDIT_FORBIDDEN != 0 {
                        return Err("This PDF note is protected".into());
                    }
                    let text = requested_note_text(&j)?;
                    if original == text { return Ok(input.to_vec()); }
                    set_contents(&mut doc, index, annotation, text, &Meta::default())
                        .map_err(|err| err.to_string())?;
                } else {
                    if flags & NOTE_DELETE_FORBIDDEN != 0 {
                        return Err("This PDF note is protected".into());
                    }
                    delete_annotation(&mut doc, index, annotation).map_err(|err| err.to_string())?;
                }
            },
            "extract_pages" => {
                if doc.permissions().is_some_and(|p| !p.extract_pages()) {
                    return Err("This PDF restricts page extraction".into());
                }
                let mut range = page_selection(&j, index, all.len())?;
                match j.get("subset") {
                    None => (),
                    Some(J::String(s)) if s == "odd" => range.retain(|i| i % 2 == 0),
                    Some(J::String(s)) if s == "even" => range.retain(|i| i % 2 == 1),
                    Some(J::String(s)) if s == "reverse" => range.reverse(),
                    _ => return Err("Unknown PDF page selection".into()),
                }
                if range.is_empty() { return Err("No matching PDF pages".into()); }
                let output = pdfcraft_organize::extract_pages(&doc, &range)
                    .map_err(|error| error.to_string())?;
                return save(&output);
            },
            "rotate_cw" | "rotate_ccw" | "rotate_180" => {
                let selected = page_selection(&j, index, all.len())?;
                let offset = match action { "rotate_cw" => 90, "rotate_ccw" => -90, _ => 180 };
                for at in selected {
                    let page = &all[at];
                    let rotation = (page.rotation(&doc).rem_euclid(360) + offset).rem_euclid(360);
                    doc.update_dict(page.obj, |dict| {
                        dict.set(b"Rotate".to_vec(), Object::Int(rotation))
                    }).map_err(|e| format!("Page rotation failed: {e}"))?;
                }
            },
            "insert_blank"=>{
                if all.len()>=10000{return Err("Page limit reached".into());}
                let page=blank_page(&mut doc,595.0,842.0);
                all.insert(index+1,page);
                set_order(&mut doc,&all)?;
            },
            "duplicate" => {
                let range = super::item_range(&j, index, all.len())?;
                if all.len() + range.clone().count() > 10000 {
                    return Err("Page limit reached".into());
                }
                let insertion = range.end() + 1;
                let selected = &all[range];
                // Annotations and tags can refer back to the original page.
                if selected.iter().any(|page| {
                    [b"Annots".as_slice(), b"StructParents", b"Tabs", b"AA"]
                        .iter().any(|key| page.dict.contains(key))
                }) {
                    return Err("Complex page duplication unsupported (annotations or tagging)".into());
                }
                let copies: Vec<_> = selected.iter().map(|page| {
                    let mut dict = page.dict.clone();
                    dict.remove(b"Parent");
                    let obj = doc.add(dict.clone());
                    Page { obj, dict }
                }).collect();
                all.splice(insertion..insertion, copies);
                set_order(&mut doc, &all)?;
            },
            "delete"=>{
                let mut indices = page_selection(&j, index, all.len())?;
                indices.sort_unstable();
                if indices.len() == all.len() {
                    return Err("Cannot delete all PDF pages".into());
                }
                pdfcraft_organize::delete_pages(&mut doc, &indices).map_err(|error| error.to_string())?;
            },
            "reverse_pages" => {
                let range = super::item_range(&j, index, all.len())?;
                if range.start() == range.end() { return Err("Select at least two pages".into()); }
                all[range].reverse();
                set_order(&mut doc, &all)?;
            },
            "move_to" => {
                super::move_items(&mut all, &j, index)?;
                set_order(&mut doc, &all)?;
            },
            "collate_scans" => {
                let range = super::item_range(&j, index, all.len())?;
                let count = range.end() - index + 1;
                if count < 4 || count % 2 != 0 {
                    return Err("Select an even number of pages, at least four".into());
                }
                let reverse = j["reverseBacks"].as_bool().ok_or("Missing back page order")?;
                let mut fronts = all.drain(range).collect::<Vec<_>>();
                let mut backs = fronts.split_off(count / 2);
                if reverse { backs.reverse(); }
                let pairs = fronts.into_iter().zip(backs).flat_map(|(front, back)| [front, back]);
                all.splice(index..index, pairs);
                set_order(&mut doc, &all)?;
            },
            "move_up"=>{
                if index==0{return Err("Page already first".into());}
                all.swap(index,index-1);set_order(&mut doc,&all)?;
            },
            "move_down"=>{
                if index+1>=all.len(){return Err("Page already last".into());}
                all.swap(index,index+1);set_order(&mut doc,&all)?;
            },
            _=>return Err(format!("Unsupported PDF action: {action}")),
        }
        save(&doc)
    })
}
#[cfg(test)]
mod tests{
    use super::*;
    fn result(r:AcResult)->Result<Vec<u8>,String>{
        let data=if r.len==0 {Vec::new()}else{unsafe{std::slice::from_raw_parts(r.ptr,r.len).to_vec()}};
        let code=r.status;
        super::super::ac_result_free(r);
        if code==0{Ok(data)}else{Err(String::from_utf8_lossy(&data).into_owned())}
    }
    pub(super) fn apply(input: &[u8], request: J) -> Result<Vec<u8>, String> {
        let request = request.to_string();
        result(ac_pdf_edit(input.as_ptr(), input.len(), request.as_ptr(), request.len()))
    }
    fn edit(input:&[u8],action:&str,page:usize)->Vec<u8>{
        apply(input, json!({"action":action,"page":page})).unwrap()
    }
    #[test]
    fn page_numbers_follow_physical_positions_and_leave_the_cover_untouched(){
        let one=result(ac_pdf_create(std::ptr::null(),0)).unwrap();
        let original=edit(&edit(&one,"insert_blank",0),"insert_blank",1);
        let numbered=apply(&original,json!({"action":"number_pages","page":1,"through":2})).unwrap();
        let doc=parse(&numbered).unwrap();
        let text=|i| reading_blocks_checked(&doc,i).unwrap().blocks.into_iter().map(|b|b.text).collect::<String>();
        assert!(text(0).is_empty());
        assert_eq!(text(1),"2");
        assert_eq!(text(2),"3");
        assert!(apply(&original,json!({"action":"number_pages","page":1,"through":3})).is_err());
    }
    #[test]
    fn placed_image_can_be_turned_replaced_and_removed_on_a_rotated_page() {
        let raw = result(ac_pdf_create(std::ptr::null(),0)).unwrap();
        let mut request = crate::pictures::sample();
        request["page"] = json!(0);
        let mut bytes = apply(&edit(&raw,"rotate_cw",0), request.clone()).unwrap();
        let list = |input: &[u8]| -> J {
            let bytes = result(ac_pdf_page_images(input.as_ptr(),input.len(),0)).unwrap();
            serde_json::from_slice(&bytes).unwrap()
        };
        assert_eq!(list(&bytes)["images"][0]["width"], 2);
        request["image"] = json!(0);
        request["action"] = json!("edit_picture");
        for operation in ["turn","replace","delete"] {
            request["operation"] = json!(operation);
            bytes = apply(&bytes,request.clone()).unwrap();
        }
        assert_eq!(list(&bytes)["images"],json!([]));
        assert!(apply(&bytes,request).is_err());
    }
    #[test]
    fn ink_on_rotated_pages_is_saved_with_appearance_and_bounds_checked() {
        let raw = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let mut input = edit(&raw, "rotate_cw", 0);
        let mut count = 0;
        for pen in ["ink", "highlight", "signature", "mark"] {
            let mut j = json!({"action":"draw","page":0,"drawing":{"pen":pen,
                "strokes":[[[0.25,0.3],[0.4,0.6],[0.5,0.4]]]}});
            input = apply(&input, j.clone()).unwrap();
            let doc = parse(&input).unwrap();
            let all = pages(&doc);
            let annots = doc.resolve(all[0].dict.get(b"Annots").unwrap());
            let items = annots.as_array().unwrap();
            assert!(items.len() > count);
            let ink = doc.resolve(&items[count]);
            let ink = ink.as_dict().unwrap();
            assert!(ink.get(b"AP").is_some());
            let points = ink.get(b"InkList").unwrap().as_array().unwrap()[0].as_array().unwrap();
            let (w,h) = all[0].display_size(&doc);
            assert!((points[0].as_f64().unwrap() - h * 0.3).abs() < 0.1);
            assert!((points[1].as_f64().unwrap() - w * 0.25).abs() < 0.1);
            count = items.len();
            j["drawing"]["strokes"][0][0][0] = json!(1.2);
            assert!(apply(&input, j).is_err());
        }
    }
    #[test]
    fn page_lists_rotate_and_delete_only_selected_pages() {
        let mut raw = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        for i in 0..4 { raw = edit(&raw, "insert_blank", i); }
        let turned = apply(&raw, json!({"action":"rotate_ccw","page":4,"pages":[4,0,2]})).unwrap();
        let doc = parse(&turned).unwrap();
        assert_eq!(pages(&doc).iter().map(|p| p.rotation(&doc)).collect::<Vec<_>>(), [270,0,270,0,270]);
        let cut = apply(&turned, json!({"action":"delete","page":3,"pages":[3,0]})).unwrap();
        let doc = parse(&cut).unwrap();
        assert_eq!(pages(&doc).iter().map(|p| p.rotation(&doc)).collect::<Vec<_>>(), [0,270,270]);
        for action in ["rotate_cw", "delete"] {
            for list in [json!([]), json!([0,0]), json!([2,5]), json!([-1])] {
                assert!(apply(&raw, json!({"action":action,"page":0,"pages":list})).is_err());
            }
        }
        assert!(apply(&cut, json!({"action":"delete","page":0,"pages":[2,0,1]})).is_err());
    }
    #[test]
    fn deleting_a_range_keeps_the_other_pages_and_their_annotations() {
        let mut data = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        for page in 0..3 {
            data = edit(&data, "insert_blank", page);
        }
        data = edit(&data, "rotate_cw", 3);
        data = apply(&data, json!({"action":"add_note","page":1,"text":"Remove me"})).unwrap();
        data = apply(&data, json!({"action":"add_note","page":3,"text":"Keep me"})).unwrap();

        assert!(apply(&data, json!({"action":"delete","page":0,"through":3})).is_err());
        assert!(apply(&data, json!({"action":"delete","page":2,"through":1})).is_err());
        let shortened = apply(&data, json!({"action":"delete","page":1,"through":2})).unwrap();
        let reopened = parse(&shortened).unwrap();
        let pages = pages(&reopened);
        assert_eq!(pages.len(), 2);
        assert_eq!(pages[0].rotation(&reopened), 0);
        assert_eq!(pages[1].rotation(&reopened), 90);
        let preview = summary(&reopened, &pages);
        assert_eq!(preview["notes"][0]["page"], 1);
        assert_eq!(preview["notes"][0]["text"], "Keep me");
        assert_eq!(preview["notes"].as_array().unwrap().len(), 1);
    }
    #[test]
    fn edits_the_addressed_note_and_keeps_other_notes_and_locks() {
        let mut input = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        for _ in 0..2 {
            input = apply(&input, json!({"action":"add_note","page":0,"text":"Одинаковый текст"})).unwrap();
        }
        let before = parse(&input).unwrap();
        let slot = text_notes(&before, &pages(&before))[1]["annotation"].as_u64().unwrap();
        assert!(slot > 1, "the first note's pop-up also occupies an annotation slot");
        let mut edit = json!({"action":"edit_note","page":0,"annotation":slot,
            "original":"Одинаковый текст","text":"Исправлено ✓"});
        let changed = apply(&input, edit.clone()).unwrap();
        assert!(apply(&changed, edit.clone()).is_err());
        let mut reopened = parse(&changed).unwrap();
        let all = pages(&reopened);
        let list = text_notes(&reopened, &all);
        assert_eq!(list[0]["text"], "Одинаковый текст");
        assert_eq!(list[1]["text"], "Исправлено ✓");
        edit["action"] = json!("delete_note");
        edit["original"] = json!("Исправлено ✓");
        let deleted = parse(&apply(&changed, edit.clone()).unwrap()).unwrap();
        assert_eq!(text_notes(&deleted, &pages(&deleted)), list[..1]);

        let entries = reopened.resolve(all[0].dict.get(b"Annots").unwrap());
        let target = entries.as_array().unwrap()[slot as usize].as_ref().unwrap();
        reopened.update_dict(target, |dict| {
            dict.set(b"F".to_vec(), Object::Int(NOTE_READ_ONLY));
        }).unwrap();
        let locked = save(&reopened).unwrap();
        assert_eq!(text_notes(&reopened, &all)[1]["editable"], false);
        assert_eq!(text_notes(&reopened, &all)[1]["removable"], false);
        assert_eq!(apply(&locked, edit.clone()).unwrap_err(), "This PDF note is protected");
        edit["action"] = json!("edit_note");
        assert_eq!(apply(&locked, edit).unwrap_err(), "This PDF note is protected");
    }
    #[test]
    fn merge_keeps_source_order_orientation_and_bookmarks() {
        let first = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let mut second = parse(&edit(&first, "rotate_cw", 0)).unwrap();
        pdfcraft_organize::add_bookmark(&mut second, &[], 0, "Inside", 0).unwrap();
        let second = save(&second).unwrap();
        let request = br#"["First","Second"]"#;
        let merged = result(ac_pdf_merge(
            first.as_ptr(), first.len(), second.as_ptr(), second.len(),
            request.as_ptr(), request.len(),
        )).unwrap();
        let merged = parse(&merged).unwrap();
        let pages = pages(&merged);
        assert_eq!(pages.len(), 2);
        assert_eq!(pages[0].rotation(&merged), 0);
        assert_eq!(pages[1].rotation(&merged), 90);
        let bookmarks = &summary(&merged, &pages)["bookmarks"];
        assert_eq!(bookmarks, &json!([
            {"title": "First", "page": 0, "depth": 0},
            {"title": "Second", "page": 1, "depth": 0},
            {"title": "Inside", "page": 1, "depth": 1},
        ]));
        let invalid = b"not a PDF";
        assert!(result(ac_pdf_merge(
            first.as_ptr(), first.len(), invalid.as_ptr(), invalid.len(),
            request.as_ptr(), request.len(),
        )).is_err());
        assert_eq!(
            result(ac_pdf_merge(
                std::ptr::null(), MAX_INPUT_BYTES, second.as_ptr(), second.len(),
                request.as_ptr(), request.len(),
            )).unwrap_err(),
            "PDF merge inputs larger than 64 MiB",
        );
    }

    #[test]
    fn exports_noncontiguous_pages_in_requested_order_and_rejects_invalid_lists() {
        let source = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let source = edit(&edit(&source, "insert_blank", 0), "insert_blank", 1);
        let source = edit(&source, "rotate_180", 2);
        let export = |list: J| apply(&source, json!({"action":"extract_pages","page":2,"pages":list}));
        let exported = parse(&export(json!([2, 0])).unwrap()).unwrap();
        assert_eq!(pages(&exported).iter().map(|p| p.rotation(&exported)).collect::<Vec<_>>(), [180,0]);
        for invalid in [json!([]), json!([3]), json!([-1]), json!([2,2]), json!(["2"]), json!(null)] {
            assert!(export(invalid).is_err());
        }
        assert!(apply(&source, json!({"action":"extract_pages","page":0,"pages":[1],"subset":"odd"})).is_err());
    }

    #[test]
    fn extracts_inclusive_page_range_as_a_separate_document() {
        let source = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let source = edit(&source, "insert_blank", 0);
        let source = edit(&source, "insert_blank", 1);
        let source = edit(&source, "rotate_cw", 1);
        let extract = |first, last| {
            let request = json!({"action": "extract_pages", "page": first, "through": last}).to_string();
            result(ac_pdf_edit(source.as_ptr(), source.len(), request.as_ptr(), request.len()))
        };
        assert!(extract(1, 3).is_err());
        assert!(extract(2, 1).is_err());
        let extracted = parse(&extract(1, 2).unwrap()).unwrap();
        let result_pages = pages(&extracted);
        assert_eq!(result_pages.len(), 2);
        assert_eq!(result_pages[0].rotation(&extracted), 90);
        assert_eq!(result_pages[1].rotation(&extracted), 0);
        let subset = |mode, first, last| {
            let request = json!({"action":"extract_pages","page":first,"through":last,"subset":mode}).to_string();
            result(ac_pdf_edit(source.as_ptr(), source.len(), request.as_ptr(), request.len()))
        };
        for (mode, first, rotations) in [
            ("even", 1, vec![90]), ("odd", 1, vec![0]), ("odd", 0, vec![0,0]),
            ("reverse", 1, vec![0,90]),
        ] {
            let out = parse(&subset(mode, first, 2).unwrap()).unwrap();
            assert_eq!(pages(&out).iter().map(|p| p.rotation(&out)).collect::<Vec<_>>(), rotations);
        }
        assert!(subset("odd", 1, 1).is_err());
        assert!(subset("unknown", 0, 2).is_err());
        assert_eq!(pages(&parse(&source).unwrap()).len(), 3);
    }

    #[test]
    fn ocr_batch_skips_gaps_and_rejects_repeated_pages() {
        let one = result(ac_pdf_create(std::ptr::null(),0)).unwrap();
        let data = edit(&edit(&one,"insert_blank",0),"insert_blank",1);
        let change = |i|json!({"page":i,"words":[{"text":"Scan","rect":[0.1,0.1,0.4,0.2]}]});
        let batch = |i|json!({"action":"ocr_batch","page":0,"changes":[change(0),change(i)]});
        let updated=apply(&data,batch(2)).unwrap();
        let doc=parse(&updated).unwrap();
        for i in 0..3 {
            assert_eq!(reading_blocks_checked(&doc,i).unwrap().blocks.is_empty(), i==1);
        }
        assert!(apply(&data,batch(0)).is_err());
        assert!(apply(&data,batch(3)).is_err());
        assert!(apply(&updated,batch(2)).is_err());
    }

    #[test]
    fn ocr_layer_reopens_as_invisible_unicode_and_refuses_duplicate_text() {
        let source = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let mutate = |bytes: &[u8], request: &J| {
            let s = request.to_string();
            result(ac_pdf_edit(bytes.as_ptr(), bytes.len(), s.as_ptr(), s.len()))
        };
        let request = json!({
            "action":"add_ocr_layer", "page":0, "words":[
                {"text":"Кириллица","rect":[0.15,0.1,0.28,0.14]},
                {"text":"English","rect":[0.31,0.1,0.4,0.14]},
            ]
        });
        let mut invalid = request.clone();
        invalid["words"][1]["rect"][2] = json!(0.29);
        assert!(mutate(&source, &invalid).is_err());
        let saved = mutate(&source, &request).unwrap();
        let pdf = parse(&saved).unwrap();
        let blocks = reading_blocks_checked(&pdf, 0).unwrap().blocks;
        let text = blocks.iter().map(|b| b.text.as_str()).collect::<Vec<_>>().join(" ");
        assert!(text.contains("Кириллица") && text.contains("English"));
        assert!(blocks.iter().all(|block| block.invisible));
        let found: J = serde_json::from_slice(&search_pages(&pdf, &json!({
            "query":"КИРИЛЛИЦА English", "start":0, "limit":10
        })).unwrap()).unwrap();
        assert_eq!(found["hits"].as_array().unwrap().len(), 1, "{text}");
        assert_eq!(found["hits"][0]["page"], 0);
        let bounds = found["hits"][0]["rect"].as_array().unwrap();
        assert!((bounds[0].as_f64().unwrap() - 0.15).abs() < 0.02);
        assert!((bounds[2].as_f64().unwrap() - 0.4).abs() < 0.02);

        assert_eq!(mutate(&saved, &request).unwrap_err(), "This PDF page already contains searchable text");
        let visible = mutate(&source, &json!({
            "action":"insert_text", "page":0, "text":"Existing PDF text", "x":0.1, "y":0.1, "size":16
        })).unwrap();
        assert_eq!(mutate(&visible, &request).unwrap_err(), "This PDF page already contains searchable text");
    }
    #[test]
    fn pdf_create_duplicate_rotate_move_insert_delete(){
        let a=result(ac_pdf_create(std::ptr::null(),0)).unwrap();
        assert!(a.starts_with(b"%PDF-"));
        let b=edit(&a,"duplicate",0);
        assert_eq!(pages(&parse(&b).unwrap()).len(),2);
        let c=edit(&b,"rotate_cw",0);
        let doc=parse(&c).unwrap();
        assert_eq!(pages(&doc)[0].rotation(&doc),90);
        let e=edit(&c,"move_down",0);
        let d=parse(&e).unwrap();
        assert_eq!(pages(&d)[1].rotation(&d),90);
        let f=edit(&e,"insert_blank",1);
        assert_eq!(pages(&parse(&f).unwrap()).len(),3);
        let g=edit(&f,"delete",2);
        let info=result(ac_pdf_inspect(g.as_ptr(),g.len())).unwrap();
        let value:J=serde_json::from_slice(&info).unwrap();
        assert_eq!(value["pageCount"],2);
    }
    #[test]
    fn duplicate_page_range_preserves_order_and_rejects_complex_pages() {
        let one = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let two = edit(&edit(&one, "insert_blank", 0), "rotate_cw", 0);
        let original = edit(&two, "insert_blank", 1);
        let duplicate = |bytes: &[u8], through| {
            let request = json!({"action": "duplicate", "page": 0, "through": through}).to_string();
            result(ac_pdf_edit(bytes.as_ptr(), bytes.len(), request.as_ptr(), request.len()))
        };
        let doc = parse(&duplicate(&original, 1).unwrap()).unwrap();
        let copies = pages(&doc);
        assert_eq!(copies.iter().map(|p| p.rotation(&doc)).collect::<Vec<_>>(),
                   [90, 0, 90, 0, 0]);
        assert_ne!(copies[0].obj, copies[2].obj);
        assert_ne!(copies[1].obj, copies[3].obj);
        assert!(duplicate(&original, 3).is_err());
        let noted = apply(&original, json!({"action":"add_note","page":1,"text":"Keep this note"})).unwrap();
        assert!(duplicate(&noted, 1).unwrap_err().contains("Complex page duplication"));
    }

    #[test]
    fn reject_invalid_and_last_page_removal(){
        assert!(result(ac_pdf_inspect(b"garbage".as_ptr(),7)).is_err());
        let one=result(ac_pdf_create(std::ptr::null(),0)).unwrap();
        let s=json!({"action":"delete","page":0}).to_string();
        assert!(result(ac_pdf_edit(one.as_ptr(),one.len(),s.as_ptr(),s.len())).is_err());
    }

    #[test]
    fn reverse_page_range_keeps_other_pages_and_checks_bounds() {
        let one = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let two = edit(&one, "insert_blank", 0);
        let three = edit(&two, "insert_blank", 1);
        let source = edit(&edit(&three, "rotate_cw", 0), "rotate_ccw", 1);
        let reverse = |first: usize, through: usize| {
            let request = json!({"action":"reverse_pages","page":first,"through":through}).to_string();
            result(ac_pdf_edit(source.as_ptr(), source.len(), request.as_ptr(), request.len()))
        };
        let doc = parse(&reverse(1, 2).unwrap()).unwrap();
        let angles: Vec<_> = pages(&doc).iter().map(|page| page.rotation(&doc)).collect();
        assert_eq!(angles, [90, 0, 270]);
        assert!(reverse(0, 3).is_err());
        assert!(reverse(1, 1).is_err());
        assert!(reverse(2, 1).is_err());
        let relocate = |first: usize, through: usize, to: usize| {
            let request = json!({"action":"move_to","page":first,"through":through,"to":to}).to_string();
            result(ac_pdf_edit(source.as_ptr(), source.len(), request.as_ptr(), request.len()))
        };
        for (first,to,expected) in [(1,0,[270,0,90]),(0,1,[0,90,270])] {
            let doc = parse(&relocate(first,first+1,to).unwrap()).unwrap();
            assert_eq!(pages(&doc).iter().map(|page|page.rotation(&doc)).collect::<Vec<_>>(),expected);
        }
        assert!(relocate(0,1,2).is_err());
        assert!(relocate(2,1,0).is_err());
    }

    #[test]
    fn rotate_range_preserves_each_page_rotation_and_checks_all_bounds() {
        let one = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let two = edit(&one, "insert_blank", 0);
        let three = edit(&two, "insert_blank", 1);
        let source = edit(&three, "rotate_cw", 1);
        let rotate = |first: usize, through: J| {
            let request = json!({"action":"rotate_ccw","page":first,"through":through}).to_string();
            result(ac_pdf_edit(source.as_ptr(), source.len(), request.as_ptr(), request.len()))
        };
        let rotated = rotate(0, json!(1)).unwrap();
        let doc = parse(&rotated).unwrap();
        let angles: Vec<_> = pages(&doc).iter().map(|page| page.rotation(&doc)).collect();
        assert_eq!(angles, [270, 0, 0]);
        let request = json!({"action":"rotate_180","page":1,"through":2}).to_string();
        let flipped = result(ac_pdf_edit(source.as_ptr(), source.len(), request.as_ptr(), request.len())).unwrap();
        let doc = parse(&flipped).unwrap();
        let angles: Vec<_> = pages(&doc).iter().map(|page| page.rotation(&doc)).collect();
        assert_eq!(angles, [0, 270, 180]);
        assert!(rotate(1, json!(0)).is_err());
        assert!(rotate(0, json!(3)).is_err());
        assert!(rotate(0, json!("2")).is_err());
    }

    #[test]
    fn collates_duplex_scans_in_both_back_orders_within_a_range() {
        let mut raw = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        for i in 0..5 { raw = edit(&raw, "insert_blank", i); }
        raw = edit(&raw, "rotate_cw", 2);
        raw = edit(&raw, "rotate_180", 3);
        raw = edit(&raw, "rotate_ccw", 4);
        for (reverse, expected) in [(true, [0,0,270,90,180,0]), (false, [0,0,180,90,270,0])] {
            let out = apply(&raw, json!({"action":"collate_scans","page":1,"through":4,"reverseBacks":reverse})).unwrap();
            let doc = parse(&out).unwrap();
            assert_eq!(pages(&doc).iter().map(|p| p.rotation(&doc)).collect::<Vec<_>>(), expected);
        }
        for last in [1, 2, 4, 6] {
            assert!(apply(&raw, json!({"action":"collate_scans","page":0,"through":last,"reverseBacks":false})).is_err());
        }
    }

    #[test]
    fn direct_page_move_keeps_rotation_and_geometry() {
        let one=result(ac_pdf_create(std::ptr::null(),0)).unwrap();
        let two=edit(&one,"insert_blank",0);
        let three=edit(&two,"insert_blank",1);
        let rotated=edit(&three,"rotate_cw",0);
        let request=json!({"action":"move_to","page":0,"to":2}).to_string();
        let moved=result(ac_pdf_edit(rotated.as_ptr(),rotated.len(),request.as_ptr(),request.len())).unwrap();
        let doc=parse(&moved).unwrap();let all=pages(&doc);
        assert_eq!(all.len(),3);assert_eq!(all[2].rotation(&doc),90);assert_eq!(all[0].rotation(&doc),0);
        let request=json!({"action":"move_to","page":0,"to":3}).to_string();
        assert!(result(ac_pdf_edit(rotated.as_ptr(),rotated.len(),request.as_ptr(),request.len())).is_err());
        let original=parse(&rotated).unwrap();assert_eq!(pages(&original)[0].rotation(&original),90);
    }

    #[test]
    fn inspection_reports_local_bookmark_destinations_in_page_order() {
        let initial = result(ac_pdf_create(std::ptr::null(), 0)).unwrap();
        let two = edit(&initial, "insert_blank", 0);
        let mut doc = parse(&two).unwrap();
        pdfcraft_organize::add_bookmark(&mut doc, &[], 0, "Вторая страница", 1).unwrap();
        let bytes = save(&doc).unwrap();
        let info = result(ac_pdf_inspect(bytes.as_ptr(), bytes.len())).unwrap();
        let value: J = serde_json::from_slice(&info).unwrap();
        assert_eq!(value["bookmarks"], json!([
            {"title":"Вторая страница","page":1,"depth":0}
        ]));
    }
}
