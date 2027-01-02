//! ArtOfficeCraft Mobile native bridge (alpha).
//! FFI is deliberately limited to tested document operations.
//! Source engines: exact reviewed commits in upstream/engines.lock.json.
use std::{panic::{catch_unwind, AssertUnwindSafe}, sync::Arc};
#[cfg(test)]
use std::ptr;
use serde_json::json;
mod text_edit;
mod office_import;
mod office_export;
mod office_pdf;
mod statistics;
mod djvu;
mod ebook;
mod word_edit;
mod word_pages;
mod grid;
mod grid_clipboard;
mod grid_filter;
mod grid_find;
mod grid_fill;
mod grid_merge;
mod grid_sort;
mod grid_sheets;
mod grid_structure;
mod deck;
mod pdf;
mod pdf_render;
mod image_ocr;
mod pictures;
use wordcraft_doc::{Block, CharProps, Document, Paragraph};
const MAX_INPUT_BYTES: usize = 64 * 1024 * 1024;
const MAX_TEXT_BYTES: usize = 4 * 1024 * 1024;

fn item_range(request: &serde_json::Value, first: usize, count: usize) -> Result<std::ops::RangeInclusive<usize>, String> {
    let last = match request.get("through") {
        None => first,
        Some(value) => value.as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .ok_or("Invalid range endpoint")?,
    };
    if last < first || last >= count {
        return Err("Range out of bounds".into());
    }
    Ok(first..=last)
}

/// Destination is the final zero-based position of the first moved item.
fn move_items<T>(items: &mut [T], request: &serde_json::Value, first: usize) -> Result<(), String> {
    let range = item_range(request, first, items.len())?;
    let count = range.end() - first + 1;
    let to = request["to"].as_u64().and_then(|n| usize::try_from(n).ok())
        .filter(|&n| n <= items.len() - count).ok_or("Invalid destination")?;
    if to < first {
        items[to..first + count].rotate_right(count);
    } else if to > first {
        items[first..to + count].rotate_left(count);
    }
    Ok(())
}

#[repr(C)]
pub struct AcResult {
    /// 0 = success; 1 = user/data error; 2 = internal panic
    pub status: i32,
    pub ptr: *mut u8,
    pub len: usize,
    pub capacity: usize,
}
impl AcResult {
    fn from_vec(status:i32, mut v:Vec<u8>) -> Self {
        let result=Self {status,ptr:v.as_mut_ptr(),len:v.len(),capacity:v.capacity()};
        std::mem::forget(v);
        result
    }
    fn ok(v:Vec<u8>) -> Self { Self::from_vec(0,v) }
    fn err(msg:&str) -> Self { Self::from_vec(1,msg.as_bytes().to_vec()) }
}
fn decode<'a>(ptr:*const u8, len:usize, max:usize)->Result<&'a [u8], String> {
    if len>max {return Err(format!("Buffer too large: {len} bytes"));}
    if len==0 {return Ok(&[]);}
    if ptr.is_null() {return Err("Null input buffer".to_string());}
    // SAFETY: the caller guarantees that ptr points to len readable bytes for this synchronous call.
    Ok(unsafe {std::slice::from_raw_parts(ptr,len)})
}
fn protect<F>(f:F)->AcResult where F:FnOnce()->Result<Vec<u8>,String> {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(bytes))=>AcResult::ok(bytes),
        Ok(Err(message))=>AcResult::err(&message),
        Err(_)=>AcResult::from_vec(2,b"Native document engine panicked".to_vec()),
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn ac_engine_abi_version()->u32 {1}
#[unsafe(no_mangle)]
pub extern "C" fn ac_engine_info()->AcResult {
    protect(||{
        let sources:serde_json::Value=serde_json::from_str(include_str!("../../../upstream/engines.lock.json")).map_err(|e|e.to_string())?;
        serde_json::to_vec(&json!({"abi":1,"coreVersion":env!("CARGO_PKG_VERSION"),"engines":sources["engines"],
            "capabilities":["ebook.read","ebook.search","xlsx.goal.seek","pdf.page.number","pdf.page.watermark","xlsx.conditional.format","pptx.text.format","office.export.pdf","djvu.export.pdf","djvu.page.organize","djvu.page.ocr","djvu.page.render","djvu.page.text","djvu.outline","office.import","doc.import","xls.import","ppt.import","docx.table.edit","docx.paragraph.edit","docx.paragraph.insert","docx.paragraph.list","docx.outline.navigation","docx.character.format","docx.paragraph.format","xlsx.cell.formula","xlsx.cell.style","xlsx.clipboard","xlsx.find","xlsx.window.view","xlsx.reader.session","xlsx.layout.geometry","xlsx.line.resize","xlsx.line.structure","xlsx.range.fill","pptx.slide.text","pptx.slide.duplicate","pptx.image.reader","pdf.page.organize","pdf.page.rotate_range","pdf.page.extract","pdf.document.merge","pdf.page.text","pdf.page.text.insert","pdf.page.ocr.layer","pdf.document.find","pdf.page.render","image.ocr"]})).map_err(|e|e.to_string())
    })
}

/// A compact JSON preview. It is NOT a layout-preserving DOCX renderer.
#[unsafe(no_mangle)]
pub extern "C" fn ac_docx_inspect(data:*const u8,len:usize)->AcResult {
    protect(||{
        let bytes=decode(data,len,MAX_INPUT_BYTES)?;
        let doc=wordcraft_docx::read(bytes).map_err(|e|format!("DOCX read failed: {e}"))?;
        let mut blocks = word_edit::preview(&doc);
        let paragraphs: Vec<_> = blocks.iter().filter(|b| b.get("cells").is_none()).map(|b| b["text"].clone()).collect();
        let mut summary = json!({
            "type":"docx","engine":"wordcraft","mode":"text_preview",
            "tables":doc.body.len()-paragraphs.len(),
            "pageSetup":{"landscape":doc.last_section.landscape,
                "columns":doc.last_section.columns.count,
                "editable":!doc.settings.track_changes && doc.settings.protection.is_none() &&
                    !doc.settings.protect_formatting},
            "warnings":["The preview simplifies table layout and shows standalone PNG/JPEG images within a memory budget. Saving via append preserves the parsed WordCraft document model, but round-trip fidelity is not yet validated for all DOCX features."]
        });
        summary["paragraphs"] = serde_json::Value::Array(paragraphs);
        if !doc.media.is_empty() {
            summary["pictures"] = word_edit::pictures::attach(&doc, &mut blocks);
        }
        summary["review"] = word_edit::references::summary(&doc);
        summary["review"]["tracking"] = json!(doc.settings.track_changes);
        summary["review"]["canReview"] = json!(doc.settings.protection.is_none() && !doc.settings.protect_formatting);
        summary["blocks"] = serde_json::Value::Array(blocks);
        serde_json::to_vec(&summary).map_err(|e|e.to_string())
    })
}

/// Add a real WordCraft paragraph. Returns an entire new DOCX as bytes.
/// The caller must save these bytes to a NEW file before replacing an original.
#[unsafe(no_mangle)]
pub extern "C" fn ac_docx_append_paragraph(
    data:*const u8,len:usize,text:*const u8,text_len:usize
)->AcResult {
    protect(||{
        let bytes=decode(data,len,MAX_INPUT_BYTES)?;
        let text_bytes=decode(text,text_len,MAX_TEXT_BYTES)?;
        let value=std::str::from_utf8(text_bytes).map_err(|_|"Paragraph is not valid UTF-8".to_string())?;
        if value.contains('\0') {return Err("Paragraph contains zero byte".to_string());}
        let mut doc=wordcraft_docx::read(bytes).map_err(|e|format!("DOCX read failed: {e}"))?;
        if doc.settings.protection.is_some() || doc.settings.protect_formatting {return Err("Protected DOCX cannot be edited".into())}
        if doc.settings.track_changes {return Err("Track changes must be resolved in a full editor first".into())}
        let mut p=Paragraph::with_text(value,CharProps::default());
        p.props.align=Some(wordcraft_doc::props::Align::Justify);
        p.props.suppress_hyphens=Some(true);
        doc.body.push(Arc::new(Block::Para(p)));
        wordcraft_docx::write(&doc).map_err(|e|format!("DOCX write failed: {e}"))
    })
}
/// Fresh DOCX with one paragraph, for engine tests and new files.
#[unsafe(no_mangle)]
pub extern "C" fn ac_docx_create(text:*const u8,text_len:usize)->AcResult {
    protect(||{
        let value=std::str::from_utf8(decode(text,text_len,MAX_TEXT_BYTES)?).map_err(|_|"Paragraph is not valid UTF-8".to_string())?;
        let mut doc=Document::new();
        doc.settings.auto_hyphenation=false;
        doc.body.clear();
        let mut p=Paragraph::with_text(value,CharProps::default());
        p.props.align=Some(wordcraft_doc::props::Align::Justify);
        p.props.suppress_hyphens=Some(true);
        doc.body.push(Arc::new(Block::Para(p)));
        wordcraft_docx::write(&doc).map_err(|e|format!("DOCX create failed: {e}"))
    })
}
/// Reclaim a buffer returned by one of ac_docx_* functions exactly once.
#[unsafe(no_mangle)]
pub extern "C" fn ac_result_free(result:AcResult) {
    if result.ptr.is_null() || result.capacity==0 {return;}
    if result.len>result.capacity {return;}
    // SAFETY: only buffers allocated by AcResult::from_vec may be passed here.
    unsafe {drop(Vec::from_raw_parts(result.ptr,result.len,result.capacity));}
}
#[cfg(test)]
mod tests {
    use super::*;
    fn decoded(result:AcResult) -> Result<Vec<u8>,String> {
        let status=result.status;
        let bytes=if result.len==0 {vec![]} else {
            unsafe{std::slice::from_raw_parts(result.ptr,result.len).to_vec()}
        };
        ac_result_free(result);
        if status==0 {Ok(bytes)} else {Err(String::from_utf8_lossy(&bytes).to_string())}
    }
    #[test]
    fn creates_inspects_appends_and_reopens_docx(){
        let first="Первый абзац — ArtOfficeCraft";
        let doc=decoded(ac_docx_create(first.as_ptr(),first.len())).unwrap();
        assert!(doc.starts_with(b"PK"));
        let summary=decoded(ac_docx_inspect(doc.as_ptr(),doc.len())).unwrap();
        let j:serde_json::Value=serde_json::from_slice(&summary).unwrap();
        assert!(j["paragraphs"].as_array().unwrap().iter().any(|p|p.as_str()==Some(first)));
        let appended="Тест второго абзаца";
        let next=decoded(ac_docx_append_paragraph(doc.as_ptr(),doc.len(),appended.as_ptr(),appended.len())).unwrap();
        let reopened=wordcraft_docx::read(&next).unwrap();
        assert!(reopened.body.iter().any(|b|matches!(b.as_ref(),Block::Para(p) if p.text==appended)));
    }
    #[test]
    fn invalid_file_fails_safely(){
        let result=ac_docx_inspect(b"not-docx".as_ptr(),8);
        assert_ne!(result.status,0);
        ac_result_free(result);
    }
    #[test]
    fn null_input_is_rejected(){
        let result=ac_docx_inspect(ptr::null(),40);
        assert_ne!(result.status,0);
        ac_result_free(result);
    }
}
