//! Self-contained DjVu books. Reuse the page worker protocol without converting
//! a book into a PDF or decoding pages that the reader hasn't visited.
use super::{AcResult, MAX_INPUT_BYTES, decode, protect};
use djvu_rs::{Bookmark, Document, ParseOptions, ResourceLimits};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::{LazyLock, Mutex};

const MAX_PAGES: usize = 10_000;
const CACHE_BYTES: usize = 32 * 1024 * 1024;
const MAX_PIXELS: u64 = 4_200_000;
#[derive(Default)]
struct Sessions {
    next: u64,
    books: BTreeMap<u64, Document>,
}
static BOOKS: LazyLock<Mutex<Sessions>> = LazyLock::new(Default::default);

fn outline(items: &[Bookmark], depth: usize, count: usize, out: &mut Vec<Value>) -> bool {
    for item in items {
        if out.len() >= 4096 || depth > 64 {
            return true;
        }
        let page = item
            .url
            .strip_prefix('#')
            .and_then(|s| {
                let n = s
                    .strip_prefix("page")
                    .unwrap_or(s)
                    .trim_start_matches(['=', '_']);
                n.trim().parse::<usize>().ok()?.checked_sub(1)
            })
            .filter(|&n| n < count);
        out.push(json!({"title":item.title.chars().take(512).collect::<String>(),"page":page,"depth":depth}));
        if outline(&item.children, depth + 1, count, out) {
            return true;
        }
    }
    false
}

fn open(data: &[u8], sessions: &mut Sessions) -> Result<Vec<u8>, String> {
    if sessions.books.len() >= 2 {
        return Err("Close another DjVu book first".into());
    }
    if !data.starts_with(b"AT&TFORM") {
        return Err("Expected DjVu".into());
    }
    let limits = ResourceLimits::default()
        .with_max_file_bytes(Some(MAX_INPUT_BYTES as u64))
        .with_max_pages(Some(MAX_PAGES as u64))
        .with_max_components(Some(20_000))
        .with_max_page_pixels(Some(64 * 1024 * 1024))
        .with_max_decoded_bytes(Some(192 * 1024 * 1024))
        .with_max_render_pixels(Some(MAX_PIXELS));
    let doc = Document::from_bytes_with_options(
        data.to_vec(),
        &ParseOptions::default().with_limits(Some(limits)),
    )
    .map_err(|e| e.to_string())?;
    let count = doc.page_count();
    if !(1..=MAX_PAGES).contains(&count) {
        return Err("Invalid DjVu page count".into());
    }
    let mut pages = Vec::with_capacity(count);
    for index in 0..count {
        let p = doc.page(index).map_err(|e| e.to_string())?;
        let (width, height) = (p.display_width(), p.display_height());
        if width == 0 || height == 0 {
            return Err("Invalid DjVu dimensions".into());
        }
        pages.push(json!({"width":width,"height":height}));
    }
    let mut bookmarks = vec![];
    let limited = outline(doc.inner().bookmarks(), 0, count, &mut bookmarks);
    let id = sessions
        .next
        .checked_add(1)
        .filter(|n| *n <= i64::MAX as u64)
        .ok_or("Session IDs exhausted")?;
    let result=serde_json::to_vec(&json!({"session":id,"pageCount":count,"summary":{
        "type":"djvu","engine":"djvu-rs","canCopy":true,"pages":pages,"bookmarks":bookmarks,"outlineLimited":limited
    }})).map_err(|e|e.to_string())?;
    sessions.books.insert(id, doc);
    sessions.next = id;
    Ok(result)
}

fn raster(page: &djvu_rs::Page<'_>, request: &Value, detail: bool) -> Result<Vec<u8>, String> {
    let width = request["width"]
        .as_u64()
        .filter(|n| (96..=if detail { 16384 } else { 1600 }).contains(n))
        .ok_or("Invalid width")?;
    let (w, h) = (page.display_width() as f64, page.display_height() as f64);
    let pix = if detail {
        let [x, y, tw, th]: [u32; 4] =
            serde_json::from_value(request["tile"].clone()).map_err(|_| "Invalid DjVu tile")?;
        let height = (h * width as f64 / w).ceil().max(1.0) as u32;
        let width = width as u32;
        if tw == 0
            || th == 0
            || tw > 2880
            || th > 2880
            || u64::from(tw) * u64::from(th) > MAX_PIXELS
            || x.checked_add(tw).is_none_or(|right| right > width)
            || y.checked_add(th).is_none_or(|bottom| bottom > height)
        {
            return Err("DjVu tile exceeds page or allocation limits".into());
        }
        page.render_region(width, height, x, y, tw, th)
    } else {
        let scale = (width as f64 / w)
            .min(2880.0 / h)
            .min((MAX_PIXELS as f64 / (w * h)).sqrt());
        page.render_to_size(
            (w * scale).floor().max(1.) as u32,
            (h * scale).floor().max(1.) as u32,
        )
    }
    .map_err(|e| e.to_string())?;
    let mut bytes = Vec::new();
    let mut png = png::Encoder::new(&mut bytes, pix.width, pix.height);
    png.set_color(png::ColorType::Rgba);
    png.set_depth(png::BitDepth::Eight);
    png.set_compression(png::Compression::Fast);
    let mut writer = png.write_header().map_err(|e| e.to_string())?;
    writer
        .write_image_data(&pix.data)
        .map_err(|e| e.to_string())?;
    writer.finish().map_err(|e| e.to_string())?;
    Ok(bytes)
}

fn command(bytes: &[u8], req: &Value, sessions: &mut Sessions) -> Result<Vec<u8>, String> {
    let op = req["op"].as_str().ok_or("Missing operation")?;
    if op == "open" {
        return open(bytes, sessions);
    }
    let id = req["session"].as_u64().ok_or("Missing session")?;
    if op == "close" {
        sessions.books.remove(&id);
        return Ok(vec![]);
    }
    let doc = sessions.books.get(&id).ok_or("Closed DjVu session")?;
    let i = req["page"]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
        .ok_or("Invalid page")?;
    let page = doc.page(i).map_err(|e| e.to_string())?;
    match op {
        "page" | "tile" => {
            let result = raster(&page, req, op == "tile");
            doc.inner().enforce_cache_budget(CACHE_BYTES, &[]);
            result
        }
        "text" => {
            let mut text = page.text().map_err(|e| e.to_string())?.unwrap_or_default();
            const MAX_TEXT: usize = 128 * 1024;
            let truncated = text.len() > MAX_TEXT;
            text.truncate(text.floor_char_boundary(MAX_TEXT));
            serde_json::to_vec(&json!({"text":text.trim(),"truncated":truncated}))
                .map_err(|e| e.to_string())
        }
        _ => Err("Unknown DjVu operation".into()),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_djvu_render(
    data: *const u8,
    len: usize,
    request: *const u8,
    request_len: usize,
) -> AcResult {
    protect(|| {
        let input = decode(data, len, MAX_INPUT_BYTES)?;
        let req: Value = serde_json::from_slice(decode(request, request_len, 1024)?)
            .map_err(|e| e.to_string())?;
        let mut sessions = BOOKS.lock().unwrap_or_else(|e| e.into_inner());
        command(input, &req, &mut sessions)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn book_lifecycle_and_bounds() {
        let mut s = Sessions::default();
        let open = json!({"op":"open"});
        assert!(command(b"not djvu", &open, &mut s).is_err());
        let root =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../upstream/staged/djvu-rs");
        let pins: Value =
            serde_json::from_str(include_str!("../../../upstream/engines.lock.json")).unwrap();
        let commit = pins["engines"]["djvu-rs"]["commit"].as_str().unwrap();
        let book = std::fs::read(root.join(format!(
            "main-{}/tests/fixtures/DjVu3Spec_bundled.djvu",
            &commit[..12]
        )))
        .unwrap();
        let info: Value = serde_json::from_slice(&command(&book, &open, &mut s).unwrap()).unwrap();
        assert!(info["pageCount"].as_u64().unwrap() > 1);
        assert!(info["summary"]["pages"][0]["width"].as_u64().unwrap() > 0);
        let token = &info["session"];
        let mut page = json!({"op":"page","session":token,"page":0,"width":200});
        let png = command(&[], &page, &mut s).unwrap();
        assert!(png.starts_with(b"\x89PNG"));
        let tile =
            json!({"op":"tile","session":token,"page":1,"width":3200,"tile":[50,100,160,100]});
        assert!(command(&[], &tile, &mut s).unwrap().starts_with(b"\x89PNG"));
        let text = json!({"op":"text","session":token,"page":1});
        let layer: Value = serde_json::from_slice(&command(&[], &text, &mut s).unwrap()).unwrap();
        assert!(!layer["text"].as_str().unwrap().is_empty());
        page["width"] = json!(50000);
        assert!(command(&[], &page, &mut s).is_err());
        page["width"] = json!(320);
        page["page"] = info["pageCount"].clone();
        assert!(command(&[], &page, &mut s).is_err());
        command(&[], &json!({"op":"close","session":token}), &mut s).unwrap();
        assert!(command(&[], &text, &mut s).is_err());
        assert!(s.books.is_empty());
    }
}
