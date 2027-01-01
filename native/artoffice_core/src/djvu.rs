//! Self-contained DjVu books. Reuse the page worker protocol without converting
//! a book into a PDF or decoding pages that the reader hasn't visited.
mod create;
mod disk;
mod edit;
use super::{AcResult, MAX_INPUT_BYTES, decode, protect};
use disk::Book;
use djvu_rs::{
    Bookmark, Document, ParseOptions, ResourceLimits, TextZone, TextZoneKind, ThumbnailStrategy,
};
use djvu_rs::{
    DjVuDocument, DjVuPage, Rotation,
    djvu_render::{RenderOptions, RenderRect, RenderRequest},
};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::{LazyLock, Mutex};

const MAX_PAGES: usize = 10_000;
// A single detailed color scan can require >40 MiB of reusable layers.
// Keep the original aggregate budget (formerly two independent 32 MiB caches).
const TOTAL_CACHE_BYTES: usize = 64 * 1024 * 1024;
const MAX_SOURCE_PIXELS: u64 = 64 * 1024 * 1024;
const MAX_PIXELS: u64 = 4_200_000;
#[derive(Default)]
struct Sessions {
    next: u64,
    books: BTreeMap<u64, Book>,
}
static BOOKS: LazyLock<Mutex<Sessions>> = LazyLock::new(Default::default);

// A numeric fragment can name a printed page after the front matter. DjVu
// readers resolve component IDs before titles, and then physical page numbers.
#[derive(Default)]
struct PageLinks {
    ids: BTreeMap<String, usize>,
    titles: BTreeMap<String, usize>,
    count: usize,
}

impl PageLinks {
    fn new(doc: &Document) -> Self {
        Self::from_inner(doc.inner())
    }
    fn from_inner(doc: &DjVuDocument) -> Self {
        let mut links = Self {
            count: doc.page_count(),
            ..Self::default()
        };
        if !doc.bookmarks().is_empty() {
            let entries = doc.component_directory().unwrap_or_default();
            for (i, entry) in entries
                .into_iter()
                .filter(|e| e.kind == 'P')
                .take(links.count)
                .enumerate()
            {
                links.ids.entry(entry.id).or_insert(i);
                links.titles.entry(entry.title).or_insert(i);
            }
        }
        links
    }

    fn resolve(&self, url: &str) -> Option<usize> {
        let name = url.strip_prefix('#')?.trim();
        if name.is_empty() {
            return None;
        }
        let lookup = |name: &str| {
            self.ids
                .get(name)
                .or_else(|| self.titles.get(name))
                .copied()
                .or_else(|| {
                    let digits = name
                        .strip_prefix("page")
                        .unwrap_or(name)
                        .trim_start_matches(['=', '_']);
                    digits
                        .trim()
                        .parse::<usize>()
                        .ok()?
                        .checked_sub(1)
                        .filter(|&i| i < self.count)
                })
        };
        lookup(name).or_else(|| {
            if name.contains(' ') {
                lookup(&name.replace(' ', ""))
            } else {
                None
            }
        })
    }
}

fn outline(items: &[Bookmark], depth: usize, links: &PageLinks, out: &mut Vec<Value>) -> bool {
    for item in items {
        if out.len() >= 4096 || depth > 64 {
            return true;
        }
        let page = links.resolve(&item.url);
        out.push(json!({"title":item.title.chars().take(512).collect::<String>(),"page":page,"depth":depth}));
        if outline(&item.children, depth + 1, links, out) {
            return true;
        }
    }
    false
}

fn dimensions(page: &DjVuPage) -> (u32, u32) {
    let (w, h) = (u32::from(page.width()), u32::from(page.height()));
    if matches!(page.rotation(), Rotation::Cw90 | Rotation::Ccw90) {
        (h, w)
    } else {
        (w, h)
    }
}

fn open(data: &[u8], req: &Value, sessions: &mut Sessions) -> Result<Vec<u8>, String> {
    if sessions.books.len() >= 2 {
        return Err("Close another DjVu book first".into());
    }
    let book = if req.get("path").is_some() {
        if !data.is_empty() {
            return Err("Ambiguous DjVu source".into());
        }
        disk::open(req)?
    } else {
        Book::Editable(reader_document(data)?)
    };
    let count = book.count();
    let mut pages = Vec::with_capacity(count);
    for index in 0..count {
        let (width, height, dpi) = book.geometry(index)?;
        if width == 0 || height == 0 || u64::from(width) * u64::from(height) > MAX_SOURCE_PIXELS {
            return Err("Invalid DjVu dimensions".into());
        }
        pages.push(json!({"width":width,"height":height,"dpi":dpi}));
    }
    let mut bookmarks = vec![];
    let limited = book.catalog().is_some_and(|doc| {
        outline(
            doc.bookmarks(),
            0,
            &PageLinks::from_inner(doc),
            &mut bookmarks,
        )
    });
    let id = sessions
        .next
        .checked_add(1)
        .filter(|n| *n <= i64::MAX as u64)
        .ok_or("Session IDs exhausted")?;
    let meta = book
        .catalog()
        .and_then(|doc| doc.metadata().ok().flatten())
        .unwrap_or_default();
    let result=serde_json::to_vec(&json!({"session":id,"pageCount":count,"summary":{
        "type":"djvu","engine":"djvu-rs","title":meta.title,"author":meta.author,"canCopy":true,"pages":pages,"bookmarks":bookmarks,"outlineLimited":limited
    }})).map_err(|e|e.to_string())?;
    let budget = TOTAL_CACHE_BYTES / (sessions.books.len() + 1);
    for previous in sessions.books.values_mut() {
        previous.trim(budget);
    }
    sessions.books.insert(id, book);
    sessions.next = id;
    Ok(result)
}

fn raster(
    page: &DjVuPage,
    request: &Value,
    detail: bool,
    thumb: Option<&djvu_rs::Page<'_>>,
) -> Result<Vec<u8>, String> {
    let width = request["width"]
        .as_u64()
        .filter(|n| (96..=if detail { 16384 } else { 1600 }).contains(n))
        .ok_or("Invalid width")?;
    let (w, h) = dimensions(page);
    let (w, h) = (f64::from(w), f64::from(h));
    let render = |width, height| {
        let options = if matches!(page.rotation(), Rotation::Cw90 | Rotation::Ccw90) {
            RenderOptions::new(height, width)
        } else {
            RenderOptions::new(width, height)
        };
        RenderRequest::new(options).limits(Some(reader_limits()))
    };
    let pix = if detail {
        let [x, y, tw, th]: [u32; 4] =
            serde_json::from_value(request["tile"].clone()).map_err(|_| "Invalid DjVu tile")?;
        // Match the display-space height in PdfViewport and the whole-page preview.
        let height = (width as f64 * (h / w)).floor().max(1.0) as u32;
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
        render(width, height)
            .region(RenderRect {
                x,
                y,
                width: tw,
                height: th,
            })
            .cached(true)
            .pixmap(page)
    } else {
        let scale = (width as f64 / w)
            .min(2880.0 / h)
            .min((MAX_PIXELS as f64 / (w * h)).sqrt());
        let tw = if scale == width as f64 / w {
            width as u32
        } else {
            (w * scale).floor().max(1.) as u32
        };
        let th = (tw as f64 * (h / w)).floor().clamp(1.0, 2880.0) as u32;
        let th = th.min((MAX_PIXELS / u64::from(tw)) as u32);
        if let Some(thumb) = thumb
            && width <= 160
            && page.rotation() == Rotation::None
            && let Ok(image) = thumb.thumbnail_with_strategy(tw, th, ThumbnailStrategy::Th44Only)
        {
            Ok(image)
        } else {
            render(tw, th).pixmap(page)
        }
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

fn fold(text: &str) -> String {
    // A word zone is the common case. Skip allocating a vector of slices
    // and a joined copy for every word on a matching page.
    let text = text.trim();
    if !text.contains(char::is_whitespace) {
        return text.to_lowercase();
    }
    let mut line = String::with_capacity(text.len());
    for part in text.split_whitespace() {
        if !line.is_empty() {
            line.push(' ');
        }
        line.push_str(part);
    }
    line.to_lowercase()
}

// The layer uses unrotated, top-left page coordinates. Prefer word bounds,
// falling back to the line for phrases and to the page for unzoned text.
fn matching_zones(
    page: &DjVuPage,
    zones: &[TextZone],
    query: &str,
    hits: &mut Vec<Value>,
    limit: usize,
    index: usize,
) {
    for zone in zones {
        if hits.len() >= limit {
            return;
        }
        let before = hits.len();
        if zone.kind != TextZoneKind::Word {
            matching_zones(page, &zone.children, query, hits, limit, index);
        }
        if before != hits.len()
            || !matches!(zone.kind, TextZoneKind::Word | TextZoneKind::Line)
            || !fold(&zone.text).contains(query)
        {
            continue;
        }
        let rect = zone
            .rect
            .rotate(page.width().into(), page.height().into(), page.rotation());
        let (w, h) = dimensions(page);
        let right = rect.x.saturating_add(rect.width).min(w);
        let bottom = rect.y.saturating_add(rect.height).min(h);
        if rect.x < right && rect.y < bottom {
            hits.push(json!({"page":index, "rect":[
                rect.x as f64 / w as f64, rect.y as f64 / h as f64,
                right as f64 / w as f64, bottom as f64 / h as f64,
            ]}));
        }
    }
}

fn find(book: &mut Book, req: &Value) -> Result<Vec<u8>, String> {
    let query = fold(req["query"].as_str().ok_or("Missing query")?);
    if query.is_empty() || query.len() > 2048 {
        return Err("Invalid query".into());
    }
    let mut next = req["start"]
        .as_u64()
        .filter(|&n| n < book.count() as u64)
        .ok_or("Invalid start")? as usize;
    let limit = req["limit"]
        .as_u64()
        .filter(|n| (1..=512).contains(n))
        .ok_or("Invalid limit")? as usize;
    let mut hits = vec![];
    let mut incomplete = false;
    // Yield to the same worker's pending raster and navigation requests regularly.
    let until = (next + 8).min(book.count());
    let start = std::time::Instant::now();
    while next < until && hits.len() < limit {
        let index = next;
        next += 1;
        // Avoid retaining mapped chunks or displacing the current page's raster.
        let temp;
        let single;
        let page = match book {
            Book::Paged { catalog, .. } => {
                temp = catalog.page(index).map_err(|e| e.to_string())?.clone();
                &temp
            }
            Book::Indexed { scans, file, .. } => {
                single = scans[index].read(file)?;
                single.inner().page(0).map_err(|e| e.to_string())?
            }
            Book::Editable(doc) => doc.inner().page(index).map_err(|e| e.to_string())?,
        };
        match page.text_layer_shared() {
            Ok(Some(layer)) if !layer.text.trim().is_empty() => {
                if fold(&layer.text).contains(&query) {
                    let before = hits.len();
                    matching_zones(page, &layer.zones, &query, &mut hits, limit, index);
                    if before == hits.len() {
                        hits.push(json!({"page":index,"rect":[]}));
                    }
                }
            }
            _ => incomplete = true,
        }
        if start.elapsed().as_millis() >= 25 {
            break;
        }
    }
    serde_json::to_vec(
        &json!({"next":next,"hits":hits,"incomplete":incomplete,"capped":hits.len()==limit}),
    )
    .map_err(|e| e.to_string())
}

fn command(bytes: &[u8], req: &Value, sessions: &mut Sessions) -> Result<Vec<u8>, String> {
    let op = req["op"].as_str().ok_or("Missing operation")?;
    if op == "photo" {
        return create::photo(bytes);
    }
    if op == "bundle" {
        return create::bundle(bytes, req);
    }
    if op == "open" {
        return open(bytes, req, sessions);
    }
    let id = req["session"].as_u64().ok_or("Missing session")?;
    if op == "close" {
        sessions.books.remove(&id);
        return Ok(vec![]);
    }
    let budget = TOTAL_CACHE_BYTES / sessions.books.len().max(1);
    let book = sessions.books.get_mut(&id).ok_or("Closed DjVu session")?;
    if op == "exportPdf" || op == "copy" {
        let Book::Editable(doc) = book else {
            return Err("Large DjVu is read only".into());
        };
        doc.inner().enforce_cache_budget(0, &[]);
        let result = edit::create(doc, bytes, req);
        doc.inner().enforce_cache_budget(0, &[]);
        return result;
    }
    if op == "find" {
        return find(book, req);
    }
    let i = req["page"]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
        .ok_or("Invalid page")?;
    match op {
        "page" | "tile" => {
            let result = if let Book::Editable(doc) = book
                && req["thumbnail"] == true
            {
                let thumb = doc.page(i).map_err(|e| e.to_string())?;
                raster(
                    doc.inner().page(i).map_err(|e| e.to_string())?,
                    req,
                    op == "tile",
                    Some(&thumb),
                )
            } else {
                raster(book.page(i)?, req, op == "tile", None)
            };
            book.trim(budget);
            result
        }
        "text" => {
            let mut text = book
                .page(i)?
                .text()
                .map_err(|e| e.to_string())?
                .unwrap_or_default();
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
        let req: Value = serde_json::from_slice(decode(request, request_len, 1024 * 1024)?)
            .map_err(|e| e.to_string())?;
        let mut sessions = BOOKS.lock().unwrap_or_else(|e| e.into_inner());
        command(input, &req, &mut sessions)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn normalized_search_matches_words_and_multiline_text() {
        for text in ["  КНИГА  ", "строка\t\nДВА", "ΑΒΣ", "a\u{a0}b", " \t"] {
            let expected = text
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
                .to_lowercase();
            assert_eq!(fold(text), expected);
        }
    }

    #[test]
    fn internal_links_prefer_named_pages_and_ignore_external_destinations() {
        let links = PageLinks {
            ids: BTreeMap::from([("scan.djvu".into(), 2)]),
            titles: BTreeMap::from([("1".into(), 3), ("scan.djvu".into(), 0)]),
            count: 6,
        };
        assert_eq!(links.resolve("#1"), Some(3));
        assert_eq!(links.resolve("#scan .djvu"), Some(2));
        assert_eq!(links.resolve("#page=6"), Some(5));
        assert_eq!(links.resolve("#7"), None);
        assert_eq!(links.resolve("https://example.org/#1"), None);
    }

    pub(super) fn fixture(name: &str) -> Vec<u8> {
        let root =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../upstream/staged/djvu-rs");
        let pins: Value =
            serde_json::from_str(include_str!("../../../upstream/engines.lock.json")).unwrap();
        let pin = &pins["engines"]["djvu-rs"];
        let tag = pin["tag"].as_str().unwrap();
        let commit = pin["commit"].as_str().unwrap();
        let folder = root.join(format!("{tag}-{}", &commit[..12]));
        std::fs::read(folder.join(format!("tests/fixtures/{name}.djvu")))
            .unwrap_or_else(|e| panic!("Missing {name} fixture in {}: {e}", folder.display()))
    }

    #[test]
    fn native_resolution_matches_reader_geometry_after_rotation() {
        for name in ["boy_jb2", "boy_jb2_rotate90"] {
            let bytes = fixture(name);
            let doc = reader_document(&bytes).unwrap();
            let native = doc.page(0).unwrap().size_at_dpi(0.0);
            let mut sessions = Sessions::default();
            let opened = command(&bytes, &json!({"op":"open"}), &mut sessions).unwrap();
            let info: Value = serde_json::from_slice(&opened).unwrap();
            let page = &info["summary"]["pages"][0];
            assert_eq!(json!(native), json!([page["width"], page["height"]]));
        }
    }

    #[test]
    fn large_scans_use_bounded_previews_and_share_the_cache_during_switches() {
        let mut s = Sessions::default();
        let open = json!({"op":"open"});
        let book = fixture("big-scanned-page");
        let info: Value = serde_json::from_slice(&command(&book, &open, &mut s).unwrap()).unwrap();
        let page = &info["summary"]["pages"][0];
        let pixels = page["width"].as_u64().unwrap() * page["height"].as_u64().unwrap();
        assert!(pixels > 48 * 1024 * 1024 && pixels <= MAX_SOURCE_PIXELS);
        let token = info["session"].as_u64().unwrap();
        let png = command(
            &[],
            &json!({"op":"page","session":token,"page":0,"width":1000}),
            &mut s,
        )
        .unwrap();
        let w = u32::from_be_bytes(png[16..20].try_into().unwrap());
        let h = u32::from_be_bytes(png[20..24].try_into().unwrap());
        assert_eq!(w, 1000);
        assert!(u64::from(w) * u64::from(h) <= MAX_PIXELS);
        command(&fixture("slow"), &open, &mut s).unwrap();
        assert!(s.books[&token].catalog().unwrap().render_cache_bytes() <= TOTAL_CACHE_BYTES / 2);
        assert!(command(&book, &open, &mut s).is_err());
    }

    #[test]
    fn zoomed_region_matches_the_preview_at_fractional_scales() {
        fn pixels(data: Vec<u8>) -> (usize, usize, Vec<u8>) {
            let mut reader = png::Decoder::new(std::io::Cursor::new(data))
                .read_info()
                .unwrap();
            let mut bytes = vec![0; reader.output_buffer_size().unwrap()];
            let frame = reader.next_frame(&mut bytes).unwrap();
            (frame.width as usize, frame.height as usize, bytes)
        }
        for name in ["boy_jb2_rotate90", "boy", "DjVu3Spec_bundled"] {
            let mut s = Sessions::default();
            let doc: Value = serde_json::from_slice(
                &command(&fixture(name), &json!({"op":"open"}), &mut s).unwrap(),
            )
            .unwrap();
            let mut req = json!({"op":"page","page":0,"session":doc["session"],"width":393});
            let (w, h, page) = pixels(command(&[], &req, &mut s).unwrap());
            assert_eq!(w, 393);
            req["op"] = json!("tile");
            req["tile"] = json!([w - 157, h - 113, 157, 113]);
            let (tw, th, tile) = pixels(command(&[], &req, &mut s).unwrap());
            assert_eq!((tw, th), (157, 113));
            for row in 0..th {
                let end = (h - th + row + 1) * w * 4;
                assert!(
                    page[end - tw * 4..end] == tile[row * tw * 4..(row + 1) * tw * 4],
                    "{name}, row {row}"
                );
            }
            req["tile"] = json!([0, h, 1, 1]);
            assert!(command(&[], &req, &mut s).is_err());
        }
    }

    #[test]
    fn merged_copies_share_dictionaries_without_changing_the_pages() {
        let data = fixture("DjVu3Spec_bundled");
        let doc = parse(&data).unwrap();
        let count = doc.page_count();
        let raw = djvu_rs::djvm::merge(&[&data, &data]).unwrap();
        let output = edit::create(
            &doc,
            &[data.as_slice(), &data].concat(),
            &json!({"action":"merge","size":data.len()}),
        )
        .unwrap();
        assert!(output.len() < raw.len());
        let copy = parse(&output).unwrap();
        let shared = |book: &Document| {
            book.inner()
                .component_directory()
                .unwrap()
                .iter()
                .filter(|e| e.kind == 'I')
                .count()
        };
        assert!(shared(&doc) > 0);
        assert_eq!(shared(&copy), shared(&doc));
        assert_eq!(copy.page_count(), 2 * count);
        let reference = doc.page(1).unwrap();
        let pixels = reference.render_to_size(200, 260).unwrap().data;
        for i in [1, count + 1] {
            let page = copy.page(i).unwrap();
            assert_eq!(page.text().unwrap(), reference.text().unwrap());
            assert!(page.render_to_size(200, 260).unwrap().data == pixels);
        }
    }

    #[test]
    fn djvu_copy_preserves_named_targets_and_renumbers_after_merge_and_deletion() {
        let data = fixture("DjVu3Spec_bundled");
        let doc = parse(&data).unwrap();
        let count = doc.page_count();
        let targets = |d: &Document| {
            let mut list = vec![];
            outline(d.inner().bookmarks(), 0, &PageLinks::new(d), &mut list);
            list.into_iter()
                .filter_map(|b| b["page"].as_u64().map(|n| n as usize))
                .collect::<Vec<_>>()
        };
        let original = targets(&doc);
        let merged = edit::create(
            &doc,
            &[data.as_slice(), &data].concat(),
            &json!({"action":"merge","size":data.len()}),
        )
        .unwrap();
        let merged = parse(&merged).unwrap();
        assert_eq!(merged.page_count(), count * 2);
        let both = targets(&merged);
        assert_eq!(both[..original.len()], original);
        assert_eq!(
            both[original.len()..],
            original.iter().map(|p| p + count).collect::<Vec<_>>()
        );
        for action in ["extract", "remove"] {
            let copy = edit::create(
                &doc,
                &data,
                &json!({"size":data.len(),"action":action,"page":1,"through":4}),
            )
            .unwrap();
            let saved = parse(&copy).unwrap();
            let expected = original
                .iter()
                .filter_map(|&p| {
                    if action == "extract" {
                        if (1..=4).contains(&p) {
                            Some(p - 1)
                        } else {
                            None
                        }
                    } else if p == 0 {
                        Some(0)
                    } else {
                        p.checked_sub(4).filter(|n| *n > 0)
                    }
                })
                .collect::<Vec<_>>();
            assert_eq!(targets(&saved), expected);
            assert!(saved.page(0).unwrap().render_to_size(100, 120).is_ok());
        }
        assert!(
            edit::create(
                &doc,
                &data,
                &json!({"size":data.len(),"action":"remove","page":0,"through":count-1})
            )
            .is_err()
        );
        assert_eq!(targets(&doc), original);
    }

    #[test]
    fn djvu_ocr_normalizes_rotated_coordinates_and_protects_existing_text() {
        for name in [
            "boy_jb2",
            "boy_jb2_rotate90",
            "boy_jb2_rotate180",
            "boy_jb2_rotate270",
        ] {
            let data = fixture(name);
            let doc = parse(&data).unwrap();
            let mut req = json!({"size":data.len(),"action":"ocr","page":0,"words":[{"text":"Привет","rect":[0.1,0.2,0.7,0.4]}]});
            let output = edit::create(&doc, &data, &req).unwrap();
            let saved = parse(&output).unwrap();
            let hits: Value = serde_json::from_slice(
                &find(
                    &mut Book::Editable(parse(&output).unwrap()),
                    &json!({"query":"Привет","start":0,"limit":5}),
                )
                .unwrap(),
            )
            .unwrap();
            let bounds: [f64; 4] = serde_json::from_value(hits["hits"][0]["rect"].clone()).unwrap();
            for (a, b) in bounds.into_iter().zip([0.1, 0.2, 0.7, 0.4]) {
                assert!((a - b).abs() < 0.01);
            }
            req["size"] = json!(output.len());
            assert!(edit::create(&saved, &output, &req).is_err());
        }
    }

    #[test]
    fn scanner_density_fallback_is_local_to_the_reader() {
        let data = fixture("irish");
        let doc = reader_document(&data).unwrap();
        assert_eq!(doc.page(0).unwrap().dpi(), 300);
        let pdf = edit::create(&doc, &[], &json!({"op":"exportPdf","page":0})).unwrap();
        assert!(crate::office_pdf::verified(pdf, Some(1)).is_ok());
        let output = edit::create(
            &doc,
            &data,
            &json!({"size":data.len(),"action":"metadata","title":"Ireland","author":""}),
        )
        .unwrap();
        assert_eq!(parse(&output).unwrap().page(0).unwrap().dpi(), 1);
    }

    #[test]
    fn large_colour_scan_prints_inside_the_reader_pixel_limit() {
        let data = fixture("big-scanned-page");
        let doc = parse(&data).unwrap();
        let pdf = edit::create(&doc, &[], &json!({"op":"exportPdf","page":0})).unwrap();
        assert!(crate::office_pdf::verified(pdf, Some(1)).is_ok());
    }

    #[test]
    fn metadata_copy_and_pdf_range_reopen() {
        let data = fixture("DjVu3Spec_bundled");
        let doc = parse(&data).unwrap();
        let output = edit::create(
            &doc,
            &data,
            &json!({"size":data.len(),"action":"metadata","title":"Тест","author":"Ан"}),
        )
        .unwrap();
        let saved = parse(&output).unwrap();
        let meta = saved.inner().metadata().unwrap().unwrap();
        assert_eq!(meta.title.as_deref(), Some("Тест"));
        assert_eq!(meta.author.as_deref(), Some("Ан"));
        let pdf =
            edit::create(&saved, &[], &json!({"op":"exportPdf","page":1,"through":2})).unwrap();
        assert!(crate::office_pdf::verified(pdf, Some(2)).is_ok());
        assert!(
            edit::create(&saved, &[], &json!({"op":"exportPdf","page":2,"through":1})).is_err()
        );
    }

    #[test]
    fn large_bundle_can_be_moved_searched_and_read_without_a_byte_input() {
        use std::fs;
        let temp = std::env::temp_dir().join(format!("djvu-reader-{}", std::process::id()));
        fs::create_dir_all(temp.join("cache")).unwrap();
        fs::create_dir_all(temp.join("workspace")).unwrap();
        let temp = temp.canonicalize().unwrap();
        let staging = temp.join("cache/incoming-test.tmp");
        let copy = temp.join("workspace/f123.djvu");
        let spec = fixture("DjVu3Spec_bundled");
        let color = fixture("colorbook");
        let mut sources = vec![spec.as_slice()];
        sources.extend([color.as_slice(); 23]);
        let data = djvu_rs::djvm::merge(&sources).unwrap();
        let len = data.len();
        assert!(len > MAX_INPUT_BYTES);
        fs::write(&staging, data).unwrap();
        let mut s = Sessions::default();
        let open = json!({"op":"open","path":staging,"length":len});
        let mut bad = open.clone();
        bad["length"] = json!(len - 1);
        assert!(command(&[], &bad, &mut s).is_err());
        bad["length"] = json!((256 << 20) + 1);
        assert!(command(&[], &bad, &mut s).is_err());
        assert!(command(&spec, &open, &mut s).is_err());
        assert!(s.books.is_empty());
        let info: Value = serde_json::from_slice(&command(&[], &open, &mut s).unwrap()).unwrap();
        let count = info["pageCount"].as_u64().unwrap();
        assert!(count > 1000);
        let token = &info["session"];
        fs::rename(staging, &copy).unwrap();
        for page in [0, count - 1, 1] {
            let req = json!({"op":"page","session":token,"page":page,"width":160,"thumbnail":true});
            assert!(command(&[], &req, &mut s).unwrap().starts_with(b"\x89PNG"));
        }
        let tile =
            json!({"op":"tile","session":token,"page":1,"width":1600,"tile":[50,100,160,100]});
        assert!(command(&[], &tile, &mut s).unwrap().starts_with(b"\x89PNG"));
        let find = json!({"op":"find","session":token,"query":"DjVu","start":1,"limit":1});
        let found: Value = serde_json::from_slice(&command(&[], &find, &mut s).unwrap()).unwrap();
        assert_eq!(found["hits"][0]["page"], 1);
        let text = json!({"op":"text","session":token,"page":1});
        let layer: Value = serde_json::from_slice(&command(&[], &text, &mut s).unwrap()).unwrap();
        assert!(!layer["text"].as_str().unwrap().is_empty());
        for op in ["copy", "exportPdf"] {
            assert_eq!(
                command(&[], &json!({"op":op,"session":token}), &mut s).unwrap_err(),
                "Large DjVu is read only"
            );
        }
        command(&[], &json!({"op":"close","session":token}), &mut s).unwrap();
        assert!(command(&[], &text, &mut s).is_err());
        let reopen = json!({"op":"open","path":copy,"length":len});
        let again: Value = serde_json::from_slice(&command(&[], &reopen, &mut s).unwrap()).unwrap();
        assert_eq!(again["summary"], info["summary"]);
        drop(s);
        fs::remove_dir_all(temp).unwrap();
    }

    #[test]
    fn book_lifecycle_and_bounds() {
        let mut s = Sessions::default();
        let open = json!({"op":"open"});
        assert!(command(b"not djvu", &open, &mut s).is_err());
        let book = fixture("DjVu3Spec_bundled");
        let info: Value = serde_json::from_slice(&command(&book, &open, &mut s).unwrap()).unwrap();
        assert!(info["pageCount"].as_u64().unwrap() > 1);
        assert!(info["summary"]["pages"][0]["width"].as_u64().unwrap() > 0);
        let items = info["summary"]["bookmarks"].as_array().unwrap();
        // This fixture mixes 29 numeric links with 69 component IDs and two headings.
        assert_eq!(items.iter().filter(|b| b["page"].is_u64()).count(), 98);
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
        let mut search = json!({"op":"find","session":token,"query":" DJvU ","start":1,"limit":1});
        let found: Value = serde_json::from_slice(&command(&[], &search, &mut s).unwrap()).unwrap();
        assert_eq!(found["capped"], true);
        let rect = found["hits"][0]["rect"].as_array().unwrap();
        assert_eq!(rect.len(), 4);
        assert!(
            rect.iter()
                .all(|n| (0.0..=1.0).contains(&n.as_f64().unwrap()))
        );
        search["query"] = json!("   ");
        assert!(command(&[], &search, &mut s).is_err());
        search["query"] = json!("DjVu");
        search["limit"] = json!(513);
        assert!(command(&[], &search, &mut s).is_err());
        page["width"] = json!(160);
        page["thumbnail"] = json!(true);
        let thumb = command(&[], &page, &mut s).unwrap();
        assert!(u32::from_be_bytes(thumb[16..20].try_into().unwrap()) <= 160);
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

// Some scanners write 0 or 1 dpi into INFO. The PDF writer uses this value
// for both physical page size and sampling. Use the decoder's missing-DPI
// default only in the reader session. Copy operations still use the original.
fn reader_document(data: &[u8]) -> Result<Document, String> {
    let doc = parse(data)?;
    let mut fix = Vec::new();
    for index in 0..doc.page_count() {
        let page = doc.inner().page(index).map_err(|e| e.to_string())?;
        if page.dpi() > 1 {
            continue;
        }
        let Some(range) = doc.inner().page_byte_range(index) else {
            continue;
        };
        let Some(bytes) = data.get(range.start as usize..range.end as usize) else {
            continue;
        };
        // Single-page ranges include the magic, bundled ranges start at FORM.
        let form = bytes.strip_prefix(b"AT&T").unwrap_or(bytes);
        if form.starts_with(b"FORM")
            && form.get(8..16) == Some(b"DJVUINFO")
            && let Some(info) = page.raw_chunk(b"INFO").filter(|info| info.len() >= 8)
            && form.get(20..28) == info.get(..8)
        {
            fix.push(range.end as usize - form.len() + 26);
        }
    }
    if fix.is_empty() {
        return Ok(doc);
    }
    drop(doc);
    let mut copy = data.to_vec();
    for offset in fix {
        copy[offset..offset + 2].copy_from_slice(&300u16.to_le_bytes());
    }
    parse_owned(copy)
}

fn parse(data: &[u8]) -> Result<Document, String> {
    parse_owned(data.to_vec())
}

fn reader_limits() -> ResourceLimits {
    ResourceLimits::default()
        .with_max_file_bytes(Some(MAX_INPUT_BYTES as u64))
        .with_max_pages(Some(MAX_PAGES as u64))
        .with_max_components(Some(20_000))
        // The decoder's input estimate is four bytes per source pixel. Limit
        // actual output separately so even a 64 MP scan uses small viewports.
        .with_max_page_pixels(Some(MAX_SOURCE_PIXELS))
        .with_max_decoded_bytes(Some(4 * MAX_SOURCE_PIXELS))
        .with_max_render_pixels(Some(MAX_PIXELS))
}

fn parse_owned(data: Vec<u8>) -> Result<Document, String> {
    if !data.starts_with(b"AT&TFORM") {
        return Err("Expected DjVu".into());
    }
    let limits = reader_limits();
    let doc =
        Document::from_bytes_with_options(data, &ParseOptions::default().with_limits(Some(limits)))
            .map_err(|e| e.to_string())?;
    let count = doc.page_count();
    if !(1..=MAX_PAGES).contains(&count) {
        return Err("Invalid DjVu page count".into());
    }
    Ok(doc)
}
