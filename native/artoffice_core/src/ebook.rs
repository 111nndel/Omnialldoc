//! Offline, read-only adapters. Never call the generic sniffer: it also
//! accepts office formats, arbitrary text, and unrelated ZIP archives.
use crate::{AcResult, MAX_INPUT_BYTES, decode, protect};
use ebook_rs::{
    Book, CbzBook, EpubArchive, Fb2Book, KfxBook, LitBook, MobiBook,
    archive::{resolve_relative_path, zip_entry_name},
    dom::{DomNode, EbookDomTree, decode_html_entities},
};
use serde_json::{Value as J, json};
use std::{
    collections::{BTreeMap, HashMap},
    io::{Cursor, Read},
    sync::Mutex,
};

const LIMIT: &str = "Book exceeds reader limits";
const INVALID: &str = "Invalid or unsupported book";
const LOCKED: &str = "Protected book";
const MIB: usize = 1024 * 1024;
type Result<T> = std::result::Result<T, String>;
fn reason(e: ebook_rs::EbookError) -> String {
    if e.is_drm() { LOCKED } else { INVALID }.into()
}

fn fb2(data: &[u8]) -> Result<Book> {
    if data.len() > 16 * MIB {
        return Err(LIMIT.into());
    }
    // An XML encoding declaration is frequently the only signal for older Cyrillic books.
    let header = String::from_utf8_lossy(&data[..data.len().min(256)]).to_ascii_lowercase();
    let enc = header
        .split_once("?>")
        .and_then(|(h, _)| h.split_once("encoding"))
        .and_then(|(_, v)| v.split_once('='))
        .map(|(_, v)| {
            v.trim_start()
                .trim_start_matches(['"', '\''])
                .split(['"', '\''])
                .next()
                .unwrap_or("")
        });
    let decoded = ebook_rs::dom::decode_bytes_with_encoding(data, enc);
    ebook_rs::dom::check_xml_nesting_depth(&decoded).map_err(|_| LIMIT)?;
    let doc = roxmltree::Document::parse_with_options(
        &decoded,
        roxmltree::ParsingOptions {
            nodes_limit: 400_000,
            ..Default::default()
        },
    )
    .map_err(|_| INVALID)?;
    if !doc.root_element().has_tag_name("FictionBook")
        || !doc
            .root_element()
            .children()
            .any(|e| e.has_tag_name("body"))
    {
        return Err(INVALID.into());
    }
    drop(doc);
    Fb2Book::parse(decoded.as_bytes()).map_err(reason)
}

// No filesystem extraction. Bound actual output, not just untrusted ZIP sizes.
fn package(data: &[u8], ext: &str, title: &str) -> Result<Book> {
    let mut zip = zip::ZipArchive::new(Cursor::new(data)).map_err(|_| INVALID)?;
    if zip.len() > 8192 {
        return Err(LIMIT.into());
    }
    let mut archive = EpubArchive::empty();
    let mut budget = 96 * MIB;
    let mut fiction = None;
    for i in 0..zip.len() {
        let mut f = zip.by_index(i).map_err(|_| INVALID)?;
        if f.is_dir() {
            continue;
        }
        let name = zip_entry_name(&f);
        let lower = name.to_ascii_lowercase();
        if name.len() > 1024
            || name.contains('\\')
            || name.starts_with('/')
            || name.split('/').any(|p| p == "..")
            || archive.contains(&name)
        {
            return Err(INVALID.into());
        }
        match lower.as_str() {
            "meta-inf/rights.xml" | "meta-inf/license.lcpl" => return Err(LOCKED.into()),
            "word/document.xml"
            | "xl/workbook.xml"
            | "ppt/presentation.xml"
            | "[content_types].xml"
            | "content.xml" => return Err(INVALID.into()),
            "meta-inf/container.xml" if ext == "cbz" || ext == "fb2.zip" => {
                return Err(INVALID.into());
            }
            _ => {}
        }
        let max = budget.min(16 * MIB);
        if f.size() > max as u64 {
            return Err(LIMIT.into());
        }
        let mut raw = Vec::new();
        (&mut f)
            .take(max as u64 + 1)
            .read_to_end(&mut raw)
            .map_err(|_| INVALID)?;
        if raw.len() > max || raw.len() as u64 != f.size() {
            return Err(LIMIT.into());
        }
        budget -= raw.len();
        if ext == "fb2.zip" {
            if lower.ends_with(".fb2")
                && !lower.starts_with("__macosx/")
                && fiction.replace(raw).is_some()
            {
                return Err(INVALID.into());
            }
        } else {
            archive.insert(&name, raw);
        }
    }
    match ext {
        "fb2.zip" => fb2(&fiction.ok_or(INVALID)?),
        "cbz" => CbzBook::from_archive(archive, title).map_err(reason),
        _ => Book::from_archive_lazy(archive, title).map_err(reason),
    }
}
fn parse(bytes: &[u8], ext: &str, title: &str) -> Result<Book> {
    if bytes.is_empty() || bytes.len() > MAX_INPUT_BYTES {
        return Err(LIMIT.into());
    }
    match ext {
        "epub" | "kepub" | "fb2.zip" | "cbz" if bytes.starts_with(b"PK\x03\x04") => {
            package(bytes, ext, title)
        }
        "fb2" => fb2(bytes),
        "mobi" | "azw" | "azw3" if bytes.get(60..68) == Some(b"BOOKMOBI") => {
            MobiBook::parse(bytes).map_err(reason)
        }
        "lit" if bytes.starts_with(b"ITOLITLS") => LitBook::parse(bytes).map_err(reason),
        "kfx" if KfxBook::is_kfx(bytes) => KfxBook::parse(bytes).map_err(reason),
        _ => Err(INVALID.into()),
    }
}

#[derive(Default)]
struct Chapter {
    name: String,
    blocks: Vec<(&'static str, String)>,
}
struct Reader {
    title: String,
    author: String,
    sections: Vec<Chapter>,
    images: EpubArchive,
}
fn short(s: &str) -> String {
    s.trim().chars().take(180).collect()
}

#[derive(Default)]
struct Flow {
    blocks: Vec<(&'static str, String)>,
    text: String,
    style: &'static str,
    kindle: bool,
}

// KF8 references are base 32. ebook-rs 0.24 expands all-digit references
// as decimal image paths and leaves alphanumeric references in the markup.
// Resolve both forms against local archive entries only.
fn image_path(archive: &EpubArchive, root: &str, value: &str, kindle: bool) -> Option<String> {
    if value.len() > 1024 {
        return None;
    }
    let decoded = decode_html_entities(value);
    let name = decoded.split(['?', '#']).next()?;
    if name.is_empty() || name.starts_with("//") {
        return None;
    }
    if kindle {
        let embedding = name.strip_prefix("kindle:embed:").or_else(|| {
            if !decoded.contains("?mime=image/") {
                return None;
            }
            name.strip_prefix("images/img_")?
                .split_once('.')
                .map(|(index, _)| index)
        });
        if let Some(code) =
            embedding.filter(|s| s.len() <= 8 && s.bytes().all(|b| b.is_ascii_alphanumeric()))
        {
            if let Ok(number) = u32::from_str_radix(code, 32) {
                for ext in ["jpg", "png", "gif", "webp", "bmp"] {
                    let path = format!("OEBPS/images/img_{number:04}.{ext}");
                    if archive.contains(&path) {
                        return Some(path);
                    }
                }
            }
        }
    }
    if name.contains(':') {
        return None;
    }
    [
        resolve_relative_path(root, name),
        format!("OEBPS/{name}"),
        name.to_owned(),
    ]
    .into_iter()
    .find(|p| archive.contains(p))
}
impl Flow {
    fn flush(&mut self) {
        let s = std::mem::take(&mut self.text);
        let mut piece = String::new();
        for word in s.split_whitespace() {
            if piece.len() + word.len() > 2048 && !piece.is_empty() {
                self.blocks.push((self.style, std::mem::take(&mut piece)));
            }
            if !piece.is_empty() {
                piece.push(' ');
            }
            piece.push_str(word);
        }
        if !piece.is_empty() {
            self.blocks.push((self.style, piece));
        }
    }
    fn visit(
        &mut self,
        nodes: &[DomNode],
        root: &str,
        archive: &EpubArchive,
        depth: usize,
    ) -> Result<()> {
        if depth > 80 {
            return Err(LIMIT.into());
        }
        for node in nodes {
            if self.blocks.len() > 80000 {
                return Err(LIMIT.into());
            }
            match node {
                DomNode::Comment(_) => (),
                DomNode::Text(value) => self.text.push_str(&decode_html_entities(value)),
                DomNode::Element {
                    tag_name,
                    attributes,
                    children,
                } => {
                    let tag = tag_name.to_ascii_lowercase();
                    let tag = tag.rsplit(':').next().unwrap();
                    if matches!(
                        tag,
                        "head"
                            | "script"
                            | "style"
                            | "iframe"
                            | "object"
                            | "noscript"
                            | "binary"
                            | "description"
                            | "template"
                    ) || attributes.contains_key("hidden")
                    {
                        continue;
                    }
                    if matches!(tag, "img" | "image") {
                        let src = attributes
                            .get("src")
                            .or_else(|| attributes.get("href"))
                            .or_else(|| attributes.get("xlink:href"));
                        if let Some(path) =
                            src.and_then(|v| image_path(archive, root, v, self.kindle))
                        {
                            self.flush();
                            self.blocks.push(("image", path));
                        }
                        continue;
                    }
                    let heading = matches!(
                        tag,
                        "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "title" | "subtitle"
                    );
                    let boundary = heading
                        || matches!(
                            tag,
                            "p" | "div"
                                | "br"
                                | "li"
                                | "blockquote"
                                | "section"
                                | "tr"
                                | "hr"
                                | "pre"
                                | "v"
                                | "figcaption"
                        );
                    if boundary {
                        self.flush()
                    }
                    let old = self.style;
                    if heading {
                        self.style = "heading"
                    } else if tag == "blockquote" {
                        self.style = "quote"
                    }
                    if tag == "li" {
                        self.text.push_str("• ")
                    }
                    if tag == "td" || tag == "th" {
                        self.text.push(' ')
                    }
                    self.visit(children, root, archive, depth + 1)?;
                    if boundary {
                        self.flush()
                    }
                    self.style = old;
                }
            }
        }
        Ok(())
    }
}
impl Reader {
    fn new(data: &[u8], ext: &str, fallback: &str) -> Result<Self> {
        let mut book = parse(data, ext, fallback)?;
        let mut reader = Self {
            title: short(&book.metadata().title),
            author: short(&book.metadata().creators.join(", ")),
            sections: vec![],
            images: EpubArchive::empty(),
        };
        let mut labels = HashMap::new();
        let mut pending: Vec<_> = book.toc().iter().collect();
        while let Some(node) = pending.pop() {
            let path = node.full_path.split('#').next().unwrap_or_default();
            labels.insert(path.to_owned(), short(&node.label));
            pending.extend(&node.subitems);
        }
        let mut budget = 32 * MIB;
        let mut block_count = 0;
        if book.sections().len() > 8192 {
            return Err(LIMIT.into());
        }
        let sections = std::mem::take(book.sections_vec_mut());
        for section in sections {
            let html = if section.raw_html.is_empty() {
                book.archive()
                    .read_string(&section.full_path)
                    .map_err(reason)?
            } else {
                section.raw_html
            };
            if html.len() > 16 * MIB
                || html.len() > budget
                || html.matches('<').take(240001).count() > 240000
            {
                return Err(LIMIT.into());
            }
            budget -= html.len();
            let root = section
                .full_path
                .rsplit_once('/')
                .map_or("", |(dir, _)| dir);
            let mut flow = Flow {
                kindle: matches!(ext, "azw3" | "azw" | "mobi"),
                style: "text",
                ..Default::default()
            };
            flow.visit(
                &EbookDomTree::parse(&html).root_nodes,
                root,
                book.archive(),
                0,
            )?;
            flow.flush();
            if flow.blocks.is_empty() && html.trim().is_empty() && ext != "cbz" {
                flow.text = section.plain_text;
                flow.flush();
            }
            let mut current = Chapter {
                name: labels
                    .get(&section.full_path)
                    .or_else(|| labels.get(&section.href))
                    .cloned()
                    .unwrap_or_default(),
                ..Default::default()
            };
            let mut bytes = 0;
            for (kind, text) in flow.blocks {
                block_count += 1;
                if block_count > 150000 || reader.sections.len() >= 8192 || text.len() > MIB {
                    return Err(LIMIT.into());
                }
                if !current.blocks.is_empty()
                    && (current.blocks.len() >= 500
                        || bytes >= 128 * 1024
                        || (kind == "heading"
                            && ext.starts_with("fb2")
                            && current.blocks.len() > 1))
                {
                    reader.sections.push(std::mem::take(&mut current));
                    bytes = 0;
                }
                if kind == "heading" && current.blocks.is_empty() {
                    current.name = short(&text)
                }
                bytes += text.len();
                current.blocks.push((kind, text));
            }
            if !current.blocks.is_empty() {
                reader.sections.push(current)
            }
        }
        if reader.sections.is_empty() {
            return Err(INVALID.into());
        }
        // Retain only images that the text actually references.
        for (_, path) in reader
            .sections
            .iter()
            .flat_map(|s| &s.blocks)
            .filter(|(k, _)| *k == "image")
        {
            if let Some(bytes) = book.archive_mut().remove(path) {
                reader.images.insert(path, bytes)
            }
        }
        Ok(reader)
    }
    fn request(&self, req: &J) -> Result<Vec<u8>> {
        let at = |key: &str| {
            req[key]
                .as_u64()
                .and_then(|n| usize::try_from(n).ok())
                .ok_or(INVALID)
        };
        let chapter = || self.sections.get(at("chapter")?).ok_or(INVALID);
        let out = match req["op"].as_str() {
            Some("chapter") => json!(&chapter()?.blocks),
            Some("image") => {
                let (kind, key) = chapter()?.blocks.get(at("block")?).ok_or(INVALID)?;
                if *kind != "image" {
                    return Err(INVALID.into());
                }
                return self.images.read_bytes(key).map_err(reason);
            }
            Some("find") => {
                let query = req["query"].as_str().ok_or(INVALID)?.trim().to_lowercase();
                if query.is_empty() || query.len() > 512 {
                    return Err(INVALID.into());
                }
                let mut hits = vec![];
                'outer: for (i, section) in self.sections.iter().enumerate() {
                    for (n, (kind, s)) in section.blocks.iter().enumerate() {
                        if *kind == "image" {
                            continue;
                        }
                        let lower = s.to_lowercase();
                        if let Some(at) = lower.find(&query) {
                            let offset = lower[..at].chars().count().saturating_sub(42);
                            hits.push(json!([
                                i,
                                n,
                                s.chars().skip(offset).take(152).collect::<String>()
                            ]));
                            if hits.len() == 101 {
                                break 'outer;
                            }
                        }
                    }
                }
                J::Array(hits)
            }
            _ => return Err(INVALID.into()),
        };
        serde_json::to_vec(&out).map_err(|_| INVALID.into())
    }
}

#[derive(Default)]
struct Sessions {
    next: u64,
    books: BTreeMap<u64, Reader>,
}
impl Sessions {
    fn call(&mut self, data: &[u8], req: &J) -> Result<Vec<u8>> {
        if req["op"] == "open" {
            if self.books.len() >= 3 {
                return Err("Close another book".into());
            }
            let reader = Reader::new(
                data,
                req["ext"].as_str().ok_or(INVALID)?,
                req["name"].as_str().unwrap_or(""),
            )?;
            self.next = self.next.checked_add(1).ok_or(LIMIT)?;
            let id = self.next;
            let info = json!({"session":id,"title":reader.title,"author":reader.author,"chapters":reader.sections.iter().map(|s|&s.name).collect::<Vec<_>>()});
            let result = serde_json::to_vec(&info).map_err(|_| INVALID)?;
            self.books.insert(id, reader);
            return Ok(result);
        }
        let id = req["session"].as_u64().ok_or(INVALID)?;
        if req["op"] == "close" {
            self.books.remove(&id);
            return Ok(vec![]);
        }
        self.books.get(&id).ok_or(INVALID)?.request(req)
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_ebook_read(
    data: *const u8,
    len: usize,
    request: *const u8,
    request_len: usize,
) -> AcResult {
    static SESSIONS: std::sync::LazyLock<Mutex<Sessions>> =
        std::sync::LazyLock::new(Default::default);
    protect(|| {
        let bytes = decode(data, len, MAX_INPUT_BYTES)?;
        let req: J =
            serde_json::from_slice(decode(request, request_len, 8192)?).map_err(|_| INVALID)?;
        SESSIONS
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .call(bytes, &req)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    const STORY: &str = r#"<?xml version="1.0" encoding="utf-8"?>
      <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
      <description><title-info><book-title>Тест</book-title></title-info></description>
      <body><section><title><p>Первая</p></title><p>Луна и Земля</p></section>
      <section><title><p>Вторая</p></title><p>Море &amp; небо</p></section></body></FictionBook>"#;
    fn zip_files(files: &[(&str, &[u8])]) -> Vec<u8> {
        let mut writer = zip::ZipWriter::new(Cursor::new(vec![]));
        for (name, bytes) in files {
            writer
                .start_file(*name, zip::write::SimpleFileOptions::default())
                .unwrap();
            writer.write_all(bytes).unwrap();
        }
        writer.finish().unwrap().into_inner()
    }
    #[test]
    fn fb2_session_chapters_unicode_search_and_close() {
        let mut pool = Sessions::default();
        let data = pool
            .call(STORY.as_bytes(), &json!({"op":"open","ext":"fb2"}))
            .unwrap();
        let info: J = serde_json::from_slice(&data).unwrap();
        assert_eq!(info["chapters"], json!(["Первая", "Вторая"]));
        let id = &info["session"];
        let find = json!({"op":"find","query":"МОРЕ","session":id});
        assert_eq!(
            serde_json::from_slice::<J>(&pool.call(&[], &find).unwrap()).unwrap(),
            json!([[1, 1, "Море & небо"]])
        );
        assert!(
            pool.call(&[], &json!({"op":"chapter","chapter":2,"session":id}))
                .is_err()
        );
        pool.call(&[], &json!({"op":"close","session":id})).unwrap();
        assert!(pool.call(&[], &find).is_err());
    }
    #[test]
    fn legacy_fb2_cyrillic_and_depth_limit() {
        let mut bytes =
            br#"<?xml version="1.0" encoding="windows-1251"?><FictionBook><body><section><p>"#
                .to_vec();
        bytes.extend_from_slice(&[0xcc, 0xee, 0xf0, 0xe5]);
        bytes.extend_from_slice(b"</p></section></body></FictionBook>");
        let book = Reader::new(&bytes, "fb2", "").unwrap();
        assert_eq!(book.sections[0].blocks[0].1, "Море");
        let nested = format!(
            "<FictionBook><body>{}{}</body></FictionBook>",
            "<a>".repeat(300),
            "</a>".repeat(300)
        );
        assert_eq!(fb2(nested.as_bytes()).err().unwrap(), LIMIT);
    }
    #[test]
    fn zipped_fb2_is_unambiguous_and_rejects_other_containers() {
        let entry = ("book/1.FB2", STORY.as_bytes());
        let reader = Reader::new(&zip_files(&[entry]), "fb2.zip", "").unwrap();
        assert_eq!(reader.sections.len(), 2);
        for entries in [
            vec![entry, ("2.fb2", b"")],
            vec![("notes.txt", STORY.as_bytes())],
            vec![entry, ("word/document.xml", b"")],
            vec![("../1.fb2", STORY.as_bytes())],
        ] {
            assert!(Reader::new(&zip_files(&entries), "fb2.zip", "").is_err());
        }
        for ext in [
            "pdf", "txt", "docx", "zip", "html", "epub", "cbz", "azw3", "kfx", "lit",
        ] {
            assert!(Reader::new(STORY.as_bytes(), ext, "").is_err());
        }
        assert!(Reader::new(b"<other><body/></other>", "fb2", "").is_err());
        assert_eq!(
            Reader::new(&zip_files(&[("META-INF/rights.xml", b"")]), "epub", "")
                .err()
                .unwrap(),
            LOCKED
        );
    }
    #[test]
    fn epub_keeps_paragraphs_and_excludes_active_markup() {
        let epub = ebook_rs::generate_sample_epub().unwrap();
        for ext in ["epub", "kepub"] {
            let book = Reader::new(&epub, ext, "").unwrap();
            assert!(book.sections.iter().any(|s| {
                s.blocks
                    .iter()
                    .any(|(_, v)| v.contains("Welcome to EBook-RS"))
            }));
        }
        let mut flow = Flow {
            style: "text",
            ..Default::default()
        };
        let dom = EbookDomTree::parse(
            r#"<p>One</p><script>hidden</script><img src="https://invalid/image.png"/><p>Two</p>"#,
        );
        flow.visit(&dom.root_nodes, "", &EpubArchive::empty(), 0)
            .unwrap();
        flow.flush();
        assert_eq!(
            flow.blocks,
            vec![("text", "One".to_owned()), ("text", "Two".to_owned())]
        );
    }
    #[test]
    fn kindle_images_use_the_correct_local_record_and_never_fetch_remote_content() {
        let mut archive = EpubArchive::empty();
        for path in [
            "OEBPS/images/img_0010.jpg",
            "OEBPS/images/img_0032.png",
            "OEBPS/images/img_0024.png",
            "OPS/cover.jpg",
        ] {
            archive.insert(path, vec![1]);
        }
        let picture = |name| image_path(&archive, "OPS", name, true);
        assert_eq!(
            picture("kindle:embed:000O?mime=image/png").as_deref(),
            Some("OEBPS/images/img_0024.png")
        );
        assert_eq!(
            picture("images/img_0010.jpg?mime=image/png").as_deref(),
            Some("OEBPS/images/img_0032.png")
        );
        assert_eq!(
            picture("images/img_0010.jpg").as_deref(),
            Some("OEBPS/images/img_0010.jpg")
        );
        assert_eq!(
            picture("cover.jpg?size=2").as_deref(),
            Some("OPS/cover.jpg")
        );
        assert!(picture("https://example.org/cover.jpg").is_none());
        assert!(image_path(&archive, "OPS", "kindle:embed:000O", false).is_none());
    }
    #[test]
    fn cbz_images_are_requested_by_position() {
        let bytes = b"\x89PNG\r\n\x1a\n";
        let reader = Reader::new(&zip_files(&[("page.png", bytes)]), "cbz", "Demo").unwrap();
        assert_eq!(
            reader
                .request(&json!({"op":"image","chapter":0,"block":0}))
                .unwrap(),
            bytes
        );
        assert!(
            reader
                .request(&json!({"op":"image","chapter":0,"block":1}))
                .is_err()
        );
    }
}
