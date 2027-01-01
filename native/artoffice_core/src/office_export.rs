//! Export a separate copy. Only allow formats with an actual writer and a
//! matching importer. Never rename an OOXML package to a legacy extension.
use super::{AcResult, MAX_INPUT_BYTES, MAX_TEXT_BYTES, decode, grid, protect};
use serde_json::Value;

// Keep each note under its own visible slide. The outline importer treats
// every unindented line as a new slide, including embedded line breaks.
fn outline_with_notes(
    mut deck: deckcraft_model::Presentation,
    req: &Value,
) -> Result<Vec<u8>, String> {
    let label = req["notesLabel"]
        .as_str()
        .filter(|s| !s.is_empty() && s.len() <= 128 && !s.contains(['\n', '\r', '\t']))
        .unwrap_or("Notes");
    let mut out = String::new();
    for slide in std::mem::take(&mut deck.slides) {
        let notes = slide.notes_text();
        deck.slides.push(slide);
        out.push_str(&deckcraft_format::slides_to_outline(&deck));
        deck.slides.clear();
        if !notes.trim().is_empty() {
            out.push_str(&format!("\t[{label}]\n"));
            for line in notes
                .split(['\n', '\r', '\u{b}'])
                .filter(|s| !s.trim().is_empty())
            {
                out.push_str("\t\t");
                out.push_str(line);
                out.push('\n');
                if out.len() > MAX_TEXT_BYTES {
                    return Err("Export exceeds import limit".into());
                }
            }
        }
        if out.len() > MAX_TEXT_BYTES {
            return Err("Export exceeds import limit".into());
        }
    }
    Ok(out.into_bytes())
}

pub(super) fn export(input: &[u8], req: &Value) -> Result<Vec<u8>, String> {
    let ext = req["format"].as_str().ok_or("Missing format")?;
    let out = match (req["kind"].as_str(), ext) {
        (Some("word"), "txt" | "md" | "html" | "rtf" | "odt" | "ott" | "fodt" | "tex") => {
            let doc = wordcraft_docx::read(input).map_err(|e| e.to_string())?;
            let options = wordcraft_formats::ExportOptions {
                comments: matches!(ext, "txt" | "html" | "md") && req["comments"] == true,
            };
            wordcraft_formats::export_with(ext, &doc, &options)
                .ok_or("Missing document writer")??
        }
        (Some("grid"), "csv" | "tsv" | "html") => {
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
            if ext == "html" {
                let area = book
                    .sheet(index)
                    .and_then(|sheet| sheet.used_range())
                    .ok_or("Empty export")?;
                // Guard the dense table before materializing a web page from sparse cells.
                if u64::from(area.width()) * u64::from(area.height()) > 100_000 {
                    return Err("Sheet too large for HTML".into());
                }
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
                if ext == "txt" && req["notes"] == true {
                    outline_with_notes(deck, req)?
                } else if ext == "txt" {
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
    fn sheet_html_escapes_text_reopens_and_excludes_other_sheets() {
        use gridcraft_model::{Sheet, Workbook};
        let mut book = Workbook::new();
        book.sheets.push(Arc::new(Sheet::new("Export")));
        grid::put(&mut book, 0, "A1", "Other sheet").unwrap();
        grid::put(&mut book, 1, "A1", "<b>Отчёт</b>").unwrap();
        grid::put(&mut book, 1, "B1", "42").unwrap();
        grid::put(&mut book, 1, "C1", "&lt;💡Тест").unwrap();
        let request = json!({"kind":"grid","sheet":1,"format":"html"});
        let out = export(&grid::write(&book).unwrap(), &request).unwrap();
        let html = std::str::from_utf8(&out).unwrap();
        assert!(html.contains("&lt;b&gt;Отчёт&lt;/b&gt;"));
        assert!(!html.contains("Other sheet"));
        let copy = grid::workbook(&convert(&out, "xlsx", "html").unwrap()).unwrap();
        let sh = copy.sheet(0).unwrap();
        assert_eq!(
            sh.value(gridcraft_core::CellRef::new(0, 0)).as_text(),
            Some("<b>Отчёт</b>")
        );
        assert_eq!(
            sh.value(gridcraft_core::CellRef::new(0, 2)).as_text(),
            Some("&lt;💡Тест")
        );
        grid::put(&mut book, 1, "XFD1048576", "end").unwrap();
        assert_eq!(
            export(&grid::write(&book).unwrap(), &request).unwrap_err(),
            "Sheet too large for HTML"
        );
    }

    #[test]
    fn speaker_notes_are_opt_in_and_stay_under_their_visible_slide() {
        use deckcraft_model::TextBody;
        let input = convert(b"# First\n- content\n# Private\n# Last", "pptx", "md").unwrap();
        let mut deck = deckcraft_pptx::import(&input).unwrap();
        Arc::make_mut(&mut deck.slides[0]).notes = TextBody::from_text("Reminder\nSecond line");
        let private = Arc::make_mut(&mut deck.slides[1]);
        private.hidden = true;
        private.notes = TextBody::from_text("Secret");
        let input = crate::deck::save(&deck).unwrap();
        let default = export(&input, &json!({"kind":"deck","format":"txt"})).unwrap();
        assert!(!std::str::from_utf8(&default).unwrap().contains("Reminder"));
        let out = export(
            &input,
            &json!({"kind":"deck","format":"txt","notes":true,"notesLabel":"Заметки"}),
        )
        .unwrap();
        let text = std::str::from_utf8(&out).unwrap();
        assert!(text.contains("[Заметки]\n\t\tReminder\n\t\tSecond line"));
        assert!(!text.contains("Secret") && !text.contains("Private"));
        assert!(text.find("Reminder").unwrap() < text.find("Last").unwrap());
        let reopened = convert(&out, "pptx", "txt").unwrap();
        assert_eq!(deckcraft_pptx::import(&reopened).unwrap().slides.len(), 2);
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
