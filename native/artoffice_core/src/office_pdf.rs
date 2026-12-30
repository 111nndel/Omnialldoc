//! Native print pipelines. All exports are independent snapshots. Never replace
//! an editor session, reuse a screen-sized raster or return a partial PDF.
mod grid_text;
use super::{AcResult, MAX_INPUT_BYTES, decode, grid, protect};
use gridcraft_engine::cmd::print::{MAX_PAGES, PrintOptions, layouts, render_pdf};
use serde_json::Value;
use std::sync::Arc;

pub(super) fn verified(bytes: Vec<u8>, expected: Option<usize>) -> Result<Vec<u8>, String> {
    if bytes.len() > MAX_INPUT_BYTES || !bytes.starts_with(b"%PDF-") {
        return Err("Invalid or oversized PDF".into());
    }
    let bytes = Arc::new(bytes);
    let doc = pdfcraft_cos::Document::open(bytes.clone()).map_err(|e| e.to_string())?;
    let count = pdfcraft_model::pages(&doc).len();
    if count == 0 || expected.is_some_and(|n| n != count) {
        return Err("Incomplete PDF export".into());
    }
    drop(doc);
    Ok(Arc::unwrap_or_clone(bytes))
}

fn export(input: &[u8], req: &Value) -> Result<Vec<u8>, String> {
    match req["kind"].as_str() {
        Some("word") => {
            let doc = wordcraft_docx::read(input).map_err(|e| e.to_string())?;
            let options = wordcraft_pdf::PdfOptions {
                comments: req["comments"] == true,
                ..Default::default()
            };
            let bytes = wordcraft_pdf::export(&doc, &options).map_err(|e| e.to_string())?;
            verified(bytes, None)
        }
        Some("grid") => {
            let book = grid::workbook(input)?;
            let index = match req.get("sheet") {
                None => 0,
                Some(v) => v
                    .as_u64()
                    .and_then(|n| usize::try_from(n).ok())
                    .ok_or("Invalid print sheet")?,
            };
            if book
                .sheet(index)
                .is_none_or(|s| s.visibility != gridcraft_model::Visibility::Visible)
            {
                return Err("Invalid print sheet".into());
            }
            book.set_active_sheet(index);
            let options = PrintOptions {
                all_sheets: req["all"] == true,
                ranges: vec![],
                fit_to_page: (req["fit"] == true).then_some(true),
            };
            let mut plans = layouts(&book, &options);
            for plan in &mut plans {
                grid_text::allow_overflow(&book, plan);
            }
            let count: usize = plans.iter().map(|plan| plan.pages.len()).sum();
            // The upstream layout stops at MAX_PAGES without a truncation flag.
            if !(1..MAX_PAGES).contains(&count) {
                return Err("Empty or excessive print range".into());
            }
            let name = req["name"].as_str().unwrap_or("Workbook.xlsx");
            let result = render_pdf(&book, &plans, name, "").map_err(|e| e.to_string())?;
            if result.missing_arabic_font {
                return Err("Missing Arabic font".into());
            }
            verified(grid_text::embed_cyrillic(result.bytes)?, Some(count))
        }
        Some("deck") => {
            use deckcraft_pdf::{PageLayout, PdfOptions};
            let deck = deckcraft_pptx::import(input).map_err(|e| e.to_string())?;
            let visible = deck.slides.iter().filter(|s| !s.hidden).count();
            if visible == 0 {
                return Err("No visible slides".into());
            }
            let layout = match req["layout"].as_str() {
                Some("slides") | None => PageLayout::Slides,
                Some("notes") => PageLayout::Notes,
                Some("handouts") => PageLayout::Handouts { per_page: 4 },
                _ => return Err("Invalid print layout".into()),
            };
            let count = if matches!(layout, PageLayout::Handouts { .. }) {
                visible.div_ceil(4)
            } else {
                visible
            };
            let options = PdfOptions {
                layout,
                dpi: 120.0,
                paper: (595.28, 841.89),
                ..Default::default()
            };
            let bytes = deckcraft_pdf::export(&deck, &options).map_err(|e| e.to_string())?;
            verified(bytes, Some(count))
        }
        _ => Err("Invalid document type".into()),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_office_pdf(
    data: *const u8,
    len: usize,
    request: *const u8,
    n: usize,
) -> AcResult {
    protect(|| {
        let input = decode(data, len, MAX_INPUT_BYTES)?;
        let req = serde_json::from_slice(decode(request, n, 4096)?).map_err(|e| e.to_string())?;
        export(input, &req)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn word_prints_real_pages() {
        use wordcraft_doc::{Block, Document, Paragraph};
        let mut doc = Document::new();
        doc.body = (0..100)
            .map(|_| {
                Arc::new(Block::Para(Paragraph::with_text(
                    "Проверка печати",
                    Default::default(),
                )))
            })
            .collect();
        let data = wordcraft_docx::write(&doc).unwrap();
        let pdf = export(&data, &json!({"kind":"word"})).unwrap();
        let doc = pdfcraft_cos::Document::open(Arc::new(pdf)).unwrap();
        assert!(pdfcraft_model::pages(&doc).len() > 1);
        assert!(
            pdfcraft_edit::reading_blocks_checked(&doc, 0)
                .unwrap()
                .blocks
                .iter()
                .any(|b| b.text.contains("Проверка"))
        );
    }
    #[test]
    fn trailing_text_gets_blank_neighbours_without_moving_page_breaks() {
        let mut book = gridcraft_model::Workbook::new();
        grid::put(&mut book, 0, "B2", "Проверка длинной строки").unwrap();
        let mut plan = layouts(&book, &PrintOptions::default()).remove(0);
        let original = plan.clone();
        grid_text::allow_overflow(&book, &mut plan);
        assert!(plan.area.end.col > original.area.end.col);
        assert_eq!(original.pages, plan.pages);
        assert_eq!(original.scale, plan.scale);
        let sheet = book.sheet_mut(0).unwrap();
        assert_eq!(sheet.used_range().unwrap().end.col, original.area.end.col);
        sheet.print.print_area = Some(original.area);
        let mut fixed = layouts(&book, &PrintOptions::default()).remove(0);
        grid_text::allow_overflow(&book, &mut fixed);
        assert_eq!(fixed.area, original.area);
    }

    #[test]
    fn grid_respects_sheet_and_rejects_bad_selection() {
        let mut wb = gridcraft_model::Workbook::new();
        grid::put(&mut wb, 0, "B2", "Тест").unwrap();
        let data = grid::write(&wb).unwrap();
        let pdf = export(&data, &json!({"kind":"grid","sheet":0})).unwrap();
        let printed =
            pdfcraft_cos::Document::open(Arc::new(verified(pdf, Some(1)).unwrap())).unwrap();
        let text = pdfcraft_edit::reading_blocks_checked(&printed, 0)
            .unwrap()
            .blocks;
        assert!(
            text.iter().any(|b| b.text.contains("Тест")),
            "{:?}",
            text.iter().map(|b| &b.text).collect::<Vec<_>>()
        );
        assert!(export(&data, &json!({"kind":"grid","sheet":20})).is_err());
    }
    #[test]
    fn print_selected_or_all_visible_sheets_and_reuse_the_font() {
        use gridcraft_model::{Sheet, Visibility, Workbook};
        let mut book = Workbook::new();
        book.sheets.push(Arc::new(Sheet::new("Second")));
        book.sheets.push(Arc::new(Sheet::new("Hidden")));
        for (i, value) in ["Май", "Июнь", "Секрет"].iter().enumerate() {
            grid::put(&mut book, i, "A1", value).unwrap();
        }
        book.sheet_mut(2).unwrap().visibility = Visibility::Hidden;
        let data = grid::write(&book).unwrap();
        for (all, expected) in [(false, vec!["Июнь"]), (true, vec!["Май", "Июнь"])] {
            let bytes = export(
                &data,
                &json!({"kind":"grid","sheet":1,"fit":true,"all":all}),
            )
            .unwrap();
            let doc = pdfcraft_cos::Document::open(Arc::new(bytes)).unwrap();
            let pages = pdfcraft_model::pages(&doc);
            assert_eq!(pages.len(), expected.len());
            let mut reference = None;
            for (i, word) in expected.iter().enumerate() {
                let blocks = pdfcraft_edit::reading_blocks_checked(&doc, i)
                    .unwrap()
                    .blocks;
                assert!(blocks.iter().any(|b| b.text.contains(*word)));
                let resources = doc.dict(pages[i].dict.get(b"Resources").unwrap()).unwrap();
                let fonts = doc.dict(resources.get(b"Font").unwrap()).unwrap();
                let id = fonts.reference(b"AocInter").unwrap();
                assert_eq!(*reference.get_or_insert(id), id);
            }
        }
        assert!(export(&data, &json!({"kind":"grid","sheet":-1})).is_err());
        assert!(export(&data, &json!({"kind":"grid","sheet":2})).is_err());
    }
    #[test]
    fn handouts_pack_visible_slides_only() {
        let mut deck = deckcraft_model::Presentation::default();
        deck.slides = vec![deck.slides[0].clone(); 5];
        Arc::make_mut(&mut deck.slides[2]).hidden = true;
        let data = deckcraft_pptx::export(&deck).unwrap();
        for (layout, n) in [("handouts", 1), ("notes", 4), ("slides", 4)] {
            let pdf = export(&data, &json!({"kind":"deck","layout":layout})).unwrap();
            assert!(verified(pdf, Some(n)).is_ok());
        }
    }
}
