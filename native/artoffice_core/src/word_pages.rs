//! Print layout for the document editor. Keep the model on the document
//! worker, render just the requested sheet and never write view state to DOCX.
use super::{AcResult, MAX_INPUT_BYTES, decode, protect, word_edit};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::{Arc, LazyLock, Mutex};
use wordcraft_doc::{Block, Document, Pos, StoryRef};
use wordcraft_layout::{DocLayout, LayoutCache};

const MAX_PAGES: usize = 10_000;
const MAX_PIXELS: f32 = 3_800_000.0;

struct Pages {
    doc: Document,
    layout: DocLayout,
    cache: LayoutCache,
    // Preserve the unmodified block. Draft replacement never accumulates
    // changes or touches the working copy, undo history or autosave target.
    original: Option<(usize, Arc<Block>)>,
}

fn index(req: &Value, key: &str) -> Result<usize, String> {
    req[key]
        .as_u64()
        .and_then(|i| usize::try_from(i).ok())
        .ok_or_else(|| format!("Invalid {key}"))
}

impl Pages {
    fn open(data: &[u8]) -> Result<Self, String> {
        let doc = wordcraft_docx::read(data).map_err(|e| e.to_string())?;
        Ok(Self {
            doc,
            layout: DocLayout::default(),
            cache: LayoutCache::new(),
            original: None,
        })
    }

    fn paginate(&mut self, req: &Value) -> Result<(), String> {
        let draft = req
            .get("draft")
            .map(|v| v.as_str().ok_or("Invalid text"))
            .transpose()?;
        // Cursor moves within a draft need hit geometry only. Retain the
        // existing lines and caches until the text or the edited block changes.
        if !self.layout.pages.is_empty() {
            match (draft, &self.original) {
                (None, None) => return Ok(()),
                (Some(text), Some((id, _)))
                    if *id == index(req, "block")?
                        && self.doc.body[*id].as_para().is_some_and(|p| p.text == text) =>
                {
                    return Ok(());
                }
                _ => {}
            }
        }
        if let Some((id, old)) = self.original.take() {
            self.doc.body[id] = old;
        }
        self.layout = DocLayout::default();
        if let Some(text) = draft {
            if self.doc.settings.track_changes
                || self.doc.settings.protection.is_some()
                || self.doc.settings.protect_formatting
            {
                return Err("Cannot preview uncommitted changes".into());
            }
            let id = index(req, "block")?;
            let old = self.doc.body.get(id).ok_or("Unknown paragraph")?;
            let mut next = old.clone();
            let Block::Para(p) = Arc::make_mut(&mut next) else {
                return Err("Expected paragraph".into());
            };
            if !word_edit::editable(p) {
                return Err("Protected paragraph".into());
            }
            word_edit::replace_text(p, text)?;
            p.touch();
            self.original = Some((id, std::mem::replace(&mut self.doc.body[id], next)));
        }
        let options = wordcraft_pdf::PdfOptions::default().layout_options();
        let layout = wordcraft_layout::layout(&self.doc, &mut self.cache, &options);
        if !(1..=MAX_PAGES).contains(&layout.pages.len())
            || layout
                .pages
                .iter()
                .any(|p| !(1.0..=100_000.).contains(&p.w) || !(1.0..=100_000.).contains(&p.h))
        {
            return Err("Unsupported document geometry".into());
        }
        self.layout = layout;
        Ok(())
    }

    fn locate(&self, req: &Value) -> Option<wordcraft_layout::hit::Caret> {
        let block = index(req, "block").ok()?;
        let Block::Para(p) = self.doc.body.get(block)?.as_ref() else {
            return None;
        };
        let units = req["cursor"].as_u64().unwrap_or(0);
        let off = word_edit::offset(&p.text, units).unwrap_or(p.text.len());
        self.layout.caret(&Pos::body(block, off))
    }

    fn position(&self, pos: &Pos) -> Option<(u32, usize)> {
        let block = *pos.path.0.first()?;
        let offset = match self.doc.body.get(block as usize)?.as_ref() {
            Block::Para(p) => p.text.get(..pos.off)?.encode_utf16().count(),
            Block::Table(_) => 0,
        };
        Some((block, offset))
    }

    fn summary(&mut self, req: &Value, token: u64) -> Result<Vec<u8>, String> {
        self.paginate(req)?;
        let pages = &self.layout.pages;
        let caret = self.locate(req);
        let current = if let Some(c) = &caret {
            c.page
        } else if let Ok(block) = index(req, "block") {
            pages
                .iter()
                .position(|p| p.first_block == block)
                .or_else(|| pages.iter().rposition(|p| p.first_block < block))
                .unwrap_or(0)
        } else {
            index(req, "page")?.min(pages.len() - 1)
        };
        let page = &pages[current];
        let (first, start) = self
            .layout
            .body_line_at(current, 0.)
            .and_then(|p| self.position(&p))
            .unwrap_or((page.first_block as u32, 0));
        let cursor = caret.map(|c| {
            [
                c.x / page.w,
                c.top / page.h,
                (c.x + c.width.max(1.5)) / page.w,
                (c.top + c.height.max(1.5)) / page.h,
            ]
        });
        serde_json::to_vec(&json!({"session":token,"count":pages.len(),"page":current,
            "width":page.w,"height":page.h,"first":first,"start":start,"caret":cursor}))
        .map_err(|e| e.to_string())
    }

    fn hit(&self, req: &Value) -> Result<Vec<u8>, String> {
        let current = index(req, "page")?;
        let page = self.layout.pages.get(current).ok_or("Unknown page")?;
        let fraction = |key: &str| {
            req[key]
                .as_f64()
                .filter(|n| (0.0..=1.0).contains(n))
                .map(|v| v as f32)
                .ok_or("Outside page")
        };
        let (x, y) = (fraction("x")? * page.w, fraction("y")? * page.h);
        if let Some((StoryRef::Body, path, row, column)) = self.layout.cell_at(current, x, y)
            && let [block] = path.0.as_slice()
        {
            return serde_json::to_vec(
                &json!({"block": block,"cursor":0,"row":row,"column":column}),
            )
            .map_err(|e| e.to_string());
        }
        let pos = self.layout.hit(current, x, y, StoryRef::Body);
        let answer = pos
            .as_ref()
            .and_then(|p| self.position(p))
            .map(|(block, offset)| json!({"block":block,"cursor":offset}))
            .unwrap_or(json!({}));
        serde_json::to_vec(&answer).map_err(|e| e.to_string())
    }

    fn render(&self, req: &Value) -> Result<Vec<u8>, String> {
        let page = self
            .layout
            .pages
            .get(index(req, "page")?)
            .ok_or("Unknown page")?;
        let width = index(req, "width")?.clamp(320, 1920) as f32;
        let scale = (width / page.w)
            .min(3000. / page.h)
            .min((MAX_PIXELS / (page.w * page.h)).sqrt());
        let image = wordcraft_render::render_page(
            &self.doc,
            page,
            scale,
            &wordcraft_render::RenderOptions {
                display: wordcraft_pdf::PdfOptions::default().display_options(),
                baseline_snap: true,
                ..Default::default()
            },
        );
        if image.width == 0 || image.height == 0 || image.pixels.is_empty() {
            return Err("Empty page image".into());
        }
        // The page has an opaque paper background. Avoid a second full-size
        // pixel buffer and favour low latency on the phone.
        let mut bytes = Vec::new();
        let mut png = png::Encoder::new(&mut bytes, image.width, image.height);
        png.set_color(png::ColorType::Rgba);
        png.set_depth(png::BitDepth::Eight);
        png.set_compression(png::Compression::Fast);
        let mut output = png.write_header().map_err(|e| e.to_string())?;
        output
            .write_image_data(&image.pixels)
            .map_err(|e| e.to_string())?;
        output.finish().map_err(|e| e.to_string())?;
        Ok(bytes)
    }
}

#[derive(Default)]
struct Sessions {
    next: u64,
    pages: BTreeMap<u64, Pages>,
}
static SESSIONS: LazyLock<Mutex<Sessions>> = LazyLock::new(Default::default);

fn command(data: &[u8], req: &Value, s: &mut Sessions) -> Result<Vec<u8>, String> {
    let op = req["op"].as_str().ok_or("Missing operation")?;
    if op == "layout" && req.get("session").is_none() {
        if s.pages.len() >= 2 {
            return Err("Too many active layouts".into());
        }
        let mut view = Pages::open(data)?;
        let id = s
            .next
            .checked_add(1)
            .filter(|n| *n <= i64::MAX as u64)
            .ok_or("Session IDs exhausted")?;
        let result = view.summary(req, id)?;
        s.next = id;
        s.pages.insert(id, view);
        return Ok(result);
    }
    let id = req["session"].as_u64().ok_or("Missing session")?;
    if op == "close" {
        s.pages.remove(&id);
        return Ok(Vec::new());
    }
    let view = s.pages.get_mut(&id).ok_or("Closed layout")?;
    match op {
        "layout" => view.summary(req, id),
        "page" => view.render(req),
        "hit" => view.hit(req),
        _ => Err("Unknown layout operation".into()),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_docx_pages(
    data: *const u8,
    len: usize,
    request: *const u8,
    request_len: usize,
) -> AcResult {
    protect(|| {
        let input = decode(data, len, MAX_INPUT_BYTES)?;
        let req: Value = serde_json::from_slice(decode(request, request_len, 1024 * 1024)?)
            .map_err(|e| e.to_string())?;
        let mut sessions = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        command(input, &req, &mut sessions)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use wordcraft_doc::{CharProps, Paragraph};

    fn book() -> Vec<u8> {
        let mut doc = Document::new();
        let mut second = Paragraph::with_text("Б😀ета", CharProps::default());
        second.props.page_break_before = Some(true);
        doc.body = vec![
            Arc::new(Block::Para(Paragraph::with_text(
                "First",
                CharProps::default(),
            ))),
            Arc::new(Block::Para(second)),
        ];
        wordcraft_docx::write(&doc).unwrap()
    }
    fn value(s: &mut Sessions, data: &[u8], req: Value) -> Value {
        serde_json::from_slice(&command(data, &req, s).unwrap()).unwrap()
    }
    #[test]
    fn tables_match_printed_cell_even_when_empty() {
        let mut doc = Document::new();
        doc.body = vec![Arc::new(Block::Table(wordcraft_doc::Table::new(
            2, 3, 420.,
        )))];
        let mut pages = Pages::open(&wordcraft_docx::write(&doc).unwrap()).unwrap();
        pages.paginate(&json!({})).unwrap();
        let p = &pages.layout.pages[0];
        let mut count = 0;
        for item in &p.items {
            if let wordcraft_layout::Placed::Cell {
                rect, row, cell, ..
            } = item
            {
                let hit = pages
                    .hit(&json!({"page":0,"x":(rect.x+rect.w/2.)/p.w,"y":(rect.y+rect.h/2.)/p.h}))
                    .unwrap();
                assert_eq!(
                    serde_json::from_slice::<Value>(&hit).unwrap(),
                    json!({"block":0,"row":row,"column":cell,"cursor":0})
                );
                count += 1;
            }
        }
        assert_eq!(count, 6);
    }
    #[test]
    fn page_break_caret_and_touch_use_the_same_utf16_positions() {
        let mut s = Sessions::default();
        let data = book();
        let info = value(
            &mut s,
            &data,
            json!({"op":"layout","page":0,"block":1,"cursor":3}),
        );
        assert_eq!(info["count"], 2);
        assert_eq!(info["page"], 1);
        assert_eq!(info["first"], 1);
        let token = &info["session"];
        let bounds = &info["caret"];
        let hit = value(
            &mut s,
            &[],
            json!({"op":"hit","page":1,"session":token,"x":bounds[0],"y":(bounds[1].as_f64().unwrap()+bounds[3].as_f64().unwrap())/2.}),
        );
        assert_eq!(hit, json!({"block":1,"cursor":3}));
        let render = json!({"op":"page","session":token,"page":1,"width":600});
        let image = command(&[], &render, &mut s).unwrap();
        assert!(image.starts_with(b"\x89PNG"));
        assert!((600..=601).contains(&u32::from_be_bytes(image[16..20].try_into().unwrap())));
        assert!(
            command(
                &[],
                &json!({"op":"hit","page":1,"session":token,"x":-0.1,"y":0.5}),
                &mut s
            )
            .is_err()
        );
        assert!(
            command(
                &[],
                &json!({"op":"page","session":token,"page":2,"width":600}),
                &mut s
            )
            .is_err()
        );
        command(&[], &json!({"op":"close","session":token}), &mut s).unwrap();
        assert!(s.pages.is_empty());
        assert!(command(&[], &render, &mut s).is_err());
    }
    #[test]
    fn paragraph_draft_flows_across_pages_and_can_be_reverted() {
        let data = book();
        let mut s = Sessions::default();
        let open = value(&mut s, &data, json!({"op":"layout","page":0}));
        let session = &open["session"];
        let text = "Long paragraph with words and spaces. ".repeat(480);
        let draft = value(
            &mut s,
            &[],
            json!({"op":"layout","session":session,"block":0,"draft":text,"cursor":text.len()}),
        );
        assert!(draft["count"].as_u64().unwrap() > 3);
        assert_eq!(
            draft["page"].as_u64().unwrap() + 2,
            draft["count"].as_u64().unwrap()
        );
        let rev = s.pages[&1].doc.body[0].as_para().unwrap().rev;
        let moved = value(
            &mut s,
            &[],
            json!({"op":"layout","session":session,"block":0,"draft":text,"cursor":2}),
        );
        assert_eq!(moved["page"], 0);
        assert_eq!(moved["count"], draft["count"]);
        assert_eq!(s.pages[&1].doc.body[0].as_para().unwrap().rev, rev);
        let shorter = value(
            &mut s,
            &[],
            json!({"op":"layout","session":session,"block":0,"draft":"Short","cursor":5}),
        );
        assert_eq!(shorter["count"], 2);
        let again = value(
            &mut s,
            &[],
            json!({"op":"layout","session":session,"page":999}),
        );
        assert_eq!(again["count"], 2);
        assert_eq!(again["page"], 1);
        assert_eq!(s.pages[&1].doc.body[0].as_para().unwrap().text, "First");
        assert!(
            command(
                &[],
                &json!({"op":"layout","session":session,"block":0,"draft":"z".repeat(65537)}),
                &mut s
            )
            .is_err()
        );
        assert_eq!(
            value(
                &mut s,
                &[],
                json!({"op":"layout","session":session,"page":0})
            ),
            open
        );
    }

    #[test]
    fn page_count_matches_print_after_reopening_columns_and_landscape() {
        let mut doc = wordcraft_docx::read(&book()).unwrap();
        doc.last_section.columns.count = 2;
        doc.last_section.landscape = true;
        doc.last_section.page_w = 841.9;
        doc.last_section.page_h = 595.3;
        doc.body.extend((0..105).map(|_| {
            Arc::new(Block::Para(Paragraph::with_text(
                "Проверка двух колонок.",
                CharProps::default(),
            )))
        }));
        let data = wordcraft_docx::write(&doc).unwrap();
        let mut view = Pages::open(&data).unwrap();
        view.paginate(&json!({})).unwrap();
        let pdf = wordcraft_pdf::export(&view.doc, &Default::default()).unwrap();
        assert!(view.layout.pages.len() > 2);
        assert!(view.layout.pages[0].w > view.layout.pages[0].h);
        assert!(crate::office_pdf::verified(pdf, Some(view.layout.pages.len())).is_ok());
    }
}
