//! On-demand counts. Neither typing nor scrolling computes these.
use super::{AcResult, MAX_INPUT_BYTES, decode, protect};
use gridcraft_core::RangeRef;
use gridcraft_model::{Visibility, Workbook};
use serde_json::{Value, json};

fn document_counts(doc: &wordcraft_doc::Document) -> Value {
    let (mut words, mut characters, mut non_space, mut paragraphs) = (0, 0, 0, 0);
    // Follow only referenced stories. Don't concatenate a second document-sized string.
    for story in doc.counted_stories() {
        let text = doc.plain_text(story);
        words += doc.story_word_count(story);
        characters += wordcraft_doc::count_chars(&text);
        non_space += wordcraft_doc::count_chars_no_spaces(&text);
        paragraphs += doc.para_paths(story).len();
    }
    json!({
        "words": words, "characters": characters,
        "withoutSpaces": non_space, "paragraphs": paragraphs
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_docx_statistics(data: *const u8, len: usize) -> AcResult {
    protect(|| {
        let doc =
            wordcraft_docx::read(decode(data, len, MAX_INPUT_BYTES)?).map_err(|e| e.to_string())?;
        serde_json::to_vec(&document_counts(&doc)).map_err(|e| e.to_string())
    })
}

pub(super) fn sheet_counts(book: &Workbook, index: &Value) -> Result<Value, String> {
    let sheet = index
        .as_u64()
        .and_then(|i| usize::try_from(i).ok())
        .and_then(|i| book.sheet(i))
        .filter(|s| s.visibility == Visibility::Visible)
        .ok_or("Invalid sheet index")?;
    let (mut cells, mut formulas) = (0usize, 0usize);
    let mut bounds: Option<RangeRef> = None;
    // Iterate stored cells once. A style on the last row must not inflate the range.
    for (at, cell) in sheet.cells.iter() {
        if !cell.has_content() {
            continue;
        }
        cells += 1;
        formulas += usize::from(cell.formula.is_some());
        let next = RangeRef::new(at, at);
        bounds = Some(bounds.map_or(next, |r| r.union(&next)));
    }
    Ok(json!({
        "sheets": book.sheets.len(), "sheet": sheet.name,
        "cells": cells, "formulas": formulas, "range": bounds.map(|r| r.a1())
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::grid;
    use std::sync::Arc;
    use wordcraft_doc::{Block, CharProps, Document, Paragraph};

    #[test]
    fn counts_unicode_across_paragraphs_without_counting_breaks() {
        let mut doc = Document::new();
        doc.body = ["Два слова", "Три"]
            .into_iter()
            .map(|s| Arc::new(Block::Para(Paragraph::with_text(s, CharProps::default()))))
            .collect();
        assert_eq!(
            document_counts(&doc),
            json!({
                "words": 3, "characters": 12, "withoutSpaces": 11, "paragraphs": 2
            })
        );
    }

    #[test]
    fn sparse_sheet_skips_empty_and_formatted_cells_and_counts_formulas() {
        let mut book = Workbook::new();
        let idx = json!(0);
        let empty = sheet_counts(&book, &idx).unwrap();
        assert!(empty["range"].is_null());
        assert_eq!(empty["cells"], 0);
        grid::put(&mut book, 0, "C3", "0").unwrap();
        grid::put(&mut book, 0, "B900000", "=C3+1").unwrap();
        let addr = gridcraft_core::CellRef::new(0, 0);
        book.sheet_mut(0).unwrap().cells.set(
            addr,
            gridcraft_model::Cell::styled(
                gridcraft_core::Value::Empty,
                gridcraft_model::style::StyleId(1),
            ),
        );
        let info = sheet_counts(&book, &idx).unwrap();
        assert_eq!(info["range"], "B3:C900000");
        assert_eq!(info["cells"], 2);
        assert_eq!(info["formulas"], 1);
        assert!(sheet_counts(&book, &json!(1)).is_err());
        assert!(sheet_counts(&book, &json!(-1)).is_err());
        book.sheet_mut(0).unwrap().visibility = Visibility::Hidden;
        assert!(sheet_counts(&book, &idx).is_err());
    }
}
