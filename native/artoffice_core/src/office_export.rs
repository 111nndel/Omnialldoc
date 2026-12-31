//! Export a separate copy. Only allow formats with an actual writer and a
//! matching importer. Never rename an OOXML package to a legacy extension.
use super::{AcResult, MAX_INPUT_BYTES, MAX_TEXT_BYTES, decode, grid, protect};
use serde_json::Value;

fn export(input: &[u8], req: &Value) -> Result<Vec<u8>, String> {
    let ext = req["format"].as_str().ok_or("Missing format")?;
    let out = match (req["kind"].as_str(), ext) {
        (Some("word"), "txt" | "md" | "html" | "rtf" | "odt" | "ott" | "fodt" | "tex") => {
            let doc = wordcraft_docx::read(input).map_err(|e| e.to_string())?;
            wordcraft_formats::export(ext, &doc).ok_or("Missing document writer")??
        }
        (Some("grid"), "csv" | "tsv") => {
            let mut book = grid::workbook(input)?;
            let index = req["sheet"]
                .as_u64()
                .and_then(|i| usize::try_from(i).ok())
                .ok_or("Invalid export sheet")?;
            if book
                .sheet(index)
                .is_none_or(|s| s.visibility != gridcraft_model::Visibility::Visible)
            {
                return Err("Invalid export sheet".into());
            }
            book.set_active_sheet(index);
            if ext == "csv" {
                book.csv_delimiter = Some(match req.get("separator").and_then(Value::as_str) {
                    None | Some(",") => b',',
                    Some(";") => b';',
                    Some("\t") => b'\t',
                    _ => return Err("Invalid CSV separator".into()),
                });
            }
            gridcraft_engine::io::save_bytes(&book, &format!("Export.{ext}"))
                .map_err(|e| e.to_string())?
        }
        (Some("deck"), "txt" | "rtf" | "deckcraft") => {
            let (mut deck, missing) =
                deckcraft_pptx::import_checked(input).map_err(|e| e.to_string())?;
            if !missing.is_empty() || deck.slides.is_empty() {
                return Err("Incomplete presentation".into());
            }
            if ext == "deckcraft" {
                deckcraft_format::save(&deck).map_err(|e| e.to_string())?
            } else {
                deck.slides.retain(|s| !s.hidden);
                if deck.slides.is_empty() {
                    return Err("No visible slides".into());
                }
                if ext == "txt" {
                    deckcraft_format::slides_to_outline(&deck).into_bytes()
                } else {
                    deckcraft_format::rtf::slides_to_rtf(&deck).into_bytes()
                }
            }
        }
        _ => return Err("Unsupported export format".into()),
    };
    let limit = if matches!(ext, "odt" | "ott" | "deckcraft") {
        MAX_INPUT_BYTES
    } else {
        MAX_TEXT_BYTES
    };
    if out.is_empty() {
        return Err("Empty export".into());
    }
    if out.len() > limit {
        return Err("Export exceeds import limit".into());
    }
    Ok(out)
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_office_export(
    data: *const u8,
    len: usize,
    request: *const u8,
    request_len: usize,
) -> AcResult {
    protect(|| {
        let options: Value = serde_json::from_slice(decode(request, request_len, 512)?)
            .map_err(|e| e.to_string())?;
        export(decode(data, len, MAX_INPUT_BYTES)?, &options)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::office_import::convert;
    use serde_json::json;
    use std::sync::Arc;

    #[test]
    fn text_formats_reopen_with_the_document_text() {
        let input = convert("Hello World".as_bytes(), "docx", "txt").unwrap();
        for ext in ["txt", "md", "rtf", "html", "odt", "ott", "fodt", "tex"] {
            let out = export(&input, &json!({"kind":"word","format":ext})).unwrap();
            let reopened = convert(&out, "docx", ext).unwrap();
            let doc = wordcraft_docx::read(&reopened).unwrap();
            assert!(
                json!(crate::word_edit::preview(&doc))
                    .to_string()
                    .contains("Hello"),
                "{ext}"
            );
        }
    }

    #[test]
    fn delimited_files_keep_quotes_line_breaks_and_selected_sheet_only() {
        use gridcraft_model::{Sheet, Visibility, Workbook};
        let mut book = Workbook::new();
        book.sheets.push(Arc::new(Sheet::new("Second")));
        book.sheets.push(Arc::new(Sheet::new("Private")));
        grid::put(&mut book, 0, "A1", "First").unwrap();
        grid::put(&mut book, 1, "A1", "Июнь\n\"Счёт\"").unwrap();
        grid::put(&mut book, 1, "B1", "50").unwrap();
        book.sheet_mut(2).unwrap().visibility = Visibility::Hidden;
        let input = grid::write(&book).unwrap();
        for (ext, sep) in [("csv", ","), ("csv", ";"), ("csv", "\t"), ("tsv", "\t")] {
            let out = export(
                &input,
                &json!({"kind":"grid","sheet":1,"format":ext,"separator":sep}),
            )
            .unwrap();
            let text = std::str::from_utf8(&out).unwrap();
            assert!(
                text.contains(&format!("\"Июнь\n\"\"Счёт\"\"\"{sep}50")),
                "{text:?}"
            );
            assert!(!text.contains("First"));
            convert(&out, "xlsx", ext).unwrap();
        }
        for sheet in [-1, 2, 3] {
            assert!(export(&input, &json!({"kind":"grid","sheet":sheet,"format":"csv"})).is_err());
        }
        assert!(
            export(
                &input,
                &json!({"kind":"grid","sheet":0,"format":"csv","separator":"x"})
            )
            .is_err()
        );
    }

    #[test]
    fn presentation_preserves_hidden_slides_in_package_only() {
        let input = convert(b"# First\n- content\n# Private", "pptx", "md").unwrap();
        let mut deck = deckcraft_pptx::import(&input).unwrap();
        Arc::make_mut(&mut deck.slides[1]).hidden = true;
        let input = crate::deck::save(&deck).unwrap();
        for ext in ["txt", "rtf", "deckcraft"] {
            let out = export(&input, &json!({"kind":"deck","format":ext})).unwrap();
            let reopened = convert(&out, "pptx", ext).unwrap();
            let deck = deckcraft_pptx::import(&reopened).unwrap();
            assert_eq!(
                deck.slides.len(),
                if ext == "deckcraft" { 2 } else { 1 },
                "{ext}"
            );
            assert!(deckcraft_format::slides_to_outline(&deck).contains("First"));
            if ext == "deckcraft" {
                assert!(deck.slides[1].hidden);
            }
        }
    }

    #[test]
    fn refuses_damaged_wrong_and_read_only_formats() {
        let input = convert(b"Data", "docx", "txt").unwrap();
        for (kind, ext) in [
            ("word", "doc"),
            ("word", "csv"),
            ("grid", "ods"),
            ("grid", "xls"),
            ("deck", "ppt"),
            ("pdf", "txt"),
        ] {
            assert!(export(&input, &json!({"kind":kind,"format":ext})).is_err());
        }
        assert!(export(b"PK!", &json!({"kind":"word","format":"txt"})).is_err());
    }
}
