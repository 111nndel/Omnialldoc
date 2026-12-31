//! Import into the same editable packages used by history, recovery and Save As.
//! No filesystem access, external resources, scripts or macro execution.
use super::{AcResult, MAX_INPUT_BYTES, MAX_TEXT_BYTES, decode, protect};
use wordcraft_doc::Document;

const OLE: &[u8] = b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1";

fn word(ext: &str, data: &[u8]) -> Result<Vec<u8>, String> {
    let mut doc = match ext {
        "doc" | "dot" if data.starts_with(OLE) => {
            wordcraft_doc::cfb_guard::check(data)?;
            wordcraft_docbin::read(data).map_err(|e| e.to_string())?
        }
        "docm" | "dotm" | "dotx" | "doc" | "dot" if data.starts_with(b"PK") => {
            wordcraft_docx::read(data).map_err(|e| e.to_string())?
        }
        "xml" => wordcraft_docx::read_xml(data).map_err(|e| e.to_string())?,
        "json" => {
            // Document uses serde defaults, so an unrelated JSON object would
            // otherwise silently turn into a blank editable document.
            let value: serde_json::Value =
                serde_json::from_slice(data).map_err(|e| e.to_string())?;
            if !value["body"].is_array() || value["sheets"].is_array() {
                return Err("Expected WordCraft document JSON".into());
            }
            let mut d: Document = serde_json::from_value(value).map_err(|e| e.to_string())?;
            d.normalize_runs();
            d
        }
        other => {
            // Report generators often emit RTF or HTML under a .doc name.
            let format = if matches!(other, "doc" | "dot") {
                let head = String::from_utf8_lossy(&data[..data.len().min(1024)])
                    .trim_start_matches('\u{feff}')
                    .trim_start()
                    .to_ascii_lowercase();
                if head.starts_with("{\\rtf") {
                    "rtf"
                } else if wordcraft_formats::mht::is_mht(data) {
                    "mht"
                } else if wordcraft_docx::sniff_xml(data) != wordcraft_docx::XmlKind::Other {
                    "xml"
                } else if head.starts_with("<html")
                    || head.starts_with("<!doctype html")
                    || head.starts_with("<table")
                {
                    "html"
                } else {
                    return Err("Invalid Word document".into());
                }
            } else {
                other
            };
            if format == "xml" {
                wordcraft_docx::read_xml(data).map_err(|e| e.to_string())?
            } else {
                wordcraft_formats::import(format, data).ok_or("Unsupported Word format")??
            }
        }
    };
    doc.ensure_nonempty();
    wordcraft_docx::write(&doc).map_err(|e| e.to_string())
}

// GridCraft 0.20 scans the next 12 bytes for ';'. If that window ends
// inside a UTF-8 character, the reader leaves even a leading &lt; literal.
// Pad only affected references to exactly 12 ASCII bytes before parsing.
// Do not unescape markup here or decode a literal "&amp;lt;" twice.
fn grid_html_entities(data: &[u8]) -> Option<Vec<u8>> {
    let html = std::str::from_utf8(data).ok()?;
    let mut out = Vec::new();
    let mut start = 0;
    for (i, _) in html.match_indices('&') {
        if i + 12 >= data.len() || html.is_char_boundary(i + 12) {
            continue;
        }
        let Some(n) = data[i..i + 12].iter().position(|&b| b == b';') else {
            continue;
        };
        let entity = &html[i + 1..i + n];
        let value = match entity {
            "amp" => '&',
            "lt" => '<',
            "gt" => '>',
            "quot" => '"',
            "apos" => '\'',
            "nbsp" => '\u{a0}',
            _ => {
                let code = entity
                    .strip_prefix("#x")
                    .or_else(|| entity.strip_prefix("#X"))
                    .and_then(|s| u32::from_str_radix(s, 16).ok())
                    .or_else(|| entity.strip_prefix('#')?.parse().ok());
                let Some(ch) = code.and_then(char::from_u32) else {
                    continue;
                };
                ch
            }
        };
        out.extend_from_slice(&data[start..i]);
        out.extend_from_slice(format!("&#{:09};", value as u32).as_bytes());
        start = i + n + 1;
    }
    if start == 0 {
        return None;
    }
    out.extend_from_slice(&data[start..]);
    Some(out)
}

fn grid(ext: &str, data: &[u8]) -> Result<(Vec<u8>, Option<u8>), String> {
    use gridcraft_engine::io::{self, FileKind};
    let filename = format!("Import.{ext}");
    let kind = FileKind::from_path(&filename).ok_or("Unknown workbook format")?;
    // Avoid GridCraft's CSV fallback on arbitrary damaged binary packages.
    match kind {
        FileKind::Xls
            if !data.starts_with(OLE)
                && !String::from_utf8_lossy(&data[..data.len().min(4096)])
                    .to_ascii_lowercase()
                    .contains("<table") =>
        {
            return Err("Expected Excel workbook or HTML table".into());
        }
        FileKind::Xlsx | FileKind::Xlsb | FileKind::Ods if !data.starts_with(b"PK") => {
            return Err("Expected spreadsheet package".into());
        }
        _ => {}
    }
    let normalized = match ext {
        "html" | "htm" => grid_html_entities(data),
        _ => None,
    };
    let (book, _) = io::open_bytes(&filename, normalized.as_deref().unwrap_or(data))
        .map_err(|e| e.to_string())?;
    let output = io::save_bytes(&book, "Import.xlsx").map_err(|e| e.to_string())?;
    Ok((output, book.csv_delimiter))
}

fn deck(ext: &str, data: &[u8]) -> Result<Vec<u8>, String> {
    use deckcraft_model::defaults;
    let (mut deck, missing) = match ext {
        "ppt" | "pps" | "pot" if data.starts_with(OLE) => {
            deckcraft_ppt::import_checked(data).map_err(|e| e.to_string())?
        }
        "deckcraft" => deckcraft_format::load_checked(data).map_err(|e| e.to_string())?,
        "ppt" | "pps" | "pot" | "pptm" | "ppsm" | "ppsx" | "potx" | "potm" => {
            deckcraft_pptx::import_checked(data).map_err(|e| e.to_string())?
        }
        "txt" | "md" | "markdown" | "rtf" => {
            let mut p = defaults::blank_presentation(defaults::WIDE, Default::default(), false);
            let text = wordcraft_formats::txt::decode(data);
            match ext {
                "rtf" => deckcraft_format::rtf::rtf_to_slides(&mut p, &text),
                "txt" => deckcraft_format::outline_to_slides(&mut p, &text),
                _ => deckcraft_format::markdown_to_slides(&mut p, &text),
            };
            (p, Vec::new())
        }
        _ => return Err("Unsupported presentation format".into()),
    };
    if !missing.is_empty() || deck.slides.is_empty() {
        return Err("Incomplete presentation".into());
    }
    deckcraft_format::repair(&mut deck);
    super::deck::save(&deck)
}

#[cfg(test)]
pub(super) fn convert(data: &[u8], target: &str, ext: &str) -> Result<Vec<u8>, String> {
    import(data, target, ext, false)
}

fn import(
    data: &[u8],
    target: &str,
    ext: &str,
    include_delimiter: bool,
) -> Result<Vec<u8>, String> {
    if data.is_empty()
        || data.len() > MAX_INPUT_BYTES
        || ext.is_empty()
        || !ext.bytes().all(|b| b.is_ascii_lowercase())
    {
        return Err("Invalid import".into());
    }
    let package = match ext {
        "doc" | "dot" | "xls" | "xlt" | "ppt" | "pps" | "pot" if data.starts_with(OLE) => true,
        "doc" | "dot" | "dotx" | "dotm" | "docm" | "odt" | "ott" | "ods" | "xlsb" | "xlsm"
        | "xltx" | "xltm" | "ppt" | "pps" | "pot" | "pptm" | "ppsm" | "ppsx" | "potm" | "potx"
        | "deckcraft" => data.starts_with(b"PK\x03\x04"),
        _ => false,
    };
    if data.len() > MAX_TEXT_BYTES && !package {
        return Err("Text import exceeds 4 MiB".into());
    }
    let (mut out, delimiter) = match target {
        "docx" => (word(ext, data)?, None),
        "xlsx" => grid(ext, data)?,
        "pptx" => (deck(ext, data)?, None),
        _ => return Err("Unsupported target".into()),
    };
    if out.len() > MAX_INPUT_BYTES {
        return Err("Converted document exceeds 64 MiB".into());
    }
    // Only opt-in CSV callers receive a trailing delimiter byte. Use the
    // reader's decision, including quoted fields, encoding and sep= hints.
    if include_delimiter && target == "xlsx" && ext == "csv" {
        out.push(match delimiter {
            Some(b';') => b';',
            Some(b'\t') => b'\t',
            _ => b',',
        });
    }
    Ok(out)
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_office_import(
    data: *const u8,
    len: usize,
    request: *const u8,
    request_len: usize,
) -> AcResult {
    protect(|| {
        let data = decode(data, len, MAX_INPUT_BYTES)?;
        let options: serde_json::Value = serde_json::from_slice(decode(request, request_len, 256)?)
            .map_err(|e| e.to_string())?;
        import(
            data,
            options["target"].as_str().ok_or("Missing target")?,
            options["source"].as_str().ok_or("Missing source")?,
            options["includeDelimiter"] == true,
        )
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn csv_import_can_report_the_readers_delimiter_without_changing_the_package() {
        for (src, delimiter) in [
            ("sep=;\r\nA;B\r\n\"x,y\";2\r\n", b';'),
            ("\"a,b,c\";name\n1;2", b';'),
            ("name,\"a;b;c\"\n1,2", b','),
            ("a\tb\n1\t2", b'\t'),
        ] {
            let mut out = import(src.as_bytes(), "xlsx", "csv", true).unwrap();
            assert_eq!(out.pop(), Some(delimiter));
            let (book, _) = gridcraft_xlsx::read_xlsx(&out).unwrap();
            assert_eq!(book.sheet(0).unwrap().cells.iter().count(), 4);
        }
    }

    #[test]
    fn imports_editable_packages() {
        for (ext, data) in [
            ("doc", r"{\rtf1 Hello}"),
            ("md", "# Hello"),
            ("html", "<p>Hello</p>"),
            ("txt", "Hello"),
        ] {
            let bytes = convert(data.as_bytes(), "docx", ext).unwrap();
            let doc = wordcraft_docx::read(&bytes).unwrap();
            assert!(
                serde_json::to_string(&super::super::word_edit::preview(&doc))
                    .unwrap()
                    .contains("Hello")
            );
        }
        let ods = wordcraft_formats::export("odt", &Document::new())
            .unwrap()
            .unwrap();
        wordcraft_docx::read(&convert(&ods, "docx", "odt").unwrap()).unwrap();
        for ext in ["csv", "tsv"] {
            let bytes = convert(b"one,two\n3,4", "xlsx", ext).unwrap();
            let wb = super::super::grid::workbook(&bytes).unwrap();
            assert_eq!(wb.sheets.len(), 1);
        }
        let bytes = convert(b"# One\n- item\n# Two", "pptx", "md").unwrap();
        assert_eq!(deckcraft_pptx::import(&bytes).unwrap().slides.len(), 2);
    }
    #[test]
    fn native_json_formats_are_not_interchangeable() {
        let doc = serde_json::to_vec(&Document::new()).unwrap();
        assert!(convert(&doc, "docx", "json").is_ok());
        let (book, _) = gridcraft_engine::io::open_bytes("test.csv", b"Grid,1").unwrap();
        let data = gridcraft_engine::io::save_bytes(&book, "book.json").unwrap();
        for ext in ["json", "scjson"] {
            assert!(convert(&data, "xlsx", ext).is_ok());
        }
        assert!(convert(&data, "docx", "json").is_err());
        assert!(convert(b"{}", "docx", "json").is_err());
        let mut oversized = vec![b' '; MAX_TEXT_BYTES + 1];
        oversized[..4].copy_from_slice(b"PK\x03\x04");
        assert!(convert(&oversized, "docx", "txt").is_err());
    }

    #[test]
    fn rejects_wrong_types_and_empty_or_damaged_documents() {
        for (ext, target) in [
            ("doc", "docx"),
            ("xls", "xlsx"),
            ("ppt", "pptx"),
            ("csv", "docx"),
            ("exe", "xlsx"),
            ("odt", "pptx"),
        ] {
            assert!(convert(b"broken", target, ext).is_err());
            assert!(convert(b"", target, ext).is_err());
        }
    }
}
