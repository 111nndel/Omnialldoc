//! Large bundled books live in closed private snapshots. Never map a URI or
//! an external file that could be truncated while the user is reading it.
use super::{Document, MAX_INPUT_BYTES, MAX_PAGES, Value};
use djvu_rs::{DjVuDocument, DjVuPage, djvu_document::MmapDocument};
use std::collections::BTreeSet;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::Path;

const MAX_FILE: u64 = 256 << 20;
const MAX_COMPONENT: u64 = 16 << 20;
const MAX_COMPONENTS: usize = 20_000;

pub(super) struct Scan {
    offset: u64,
    size: usize,
    info: djvu_rs::PageInfo,
}

impl Scan {
    pub(super) fn read(&self, file: &mut File) -> Result<Document, String> {
        let mut page = vec![0; 4 + self.size];
        page[..4].copy_from_slice(b"AT&T");
        file.seek(SeekFrom::Start(self.offset))
            .and_then(|_| file.read_exact(&mut page[4..]))
            .map_err(|e| e.to_string())?;
        let doc = super::parse_owned(page)?;
        let p = doc.inner().page(0).map_err(|e| e.to_string())?;
        if doc.page_count() != 1
            || p.width() != self.info.width
            || p.height() != self.info.height
            || p.rotation() != self.info.rotation
        {
            return Err("Inconsistent DjVu page".into());
        }
        Ok(doc)
    }
}

pub(super) enum Book {
    Indexed {
        file: File,
        scans: Vec<Scan>,
        current: Option<Box<(usize, Document)>>,
    },
    Editable(Document),
    Paged {
        catalog: DjVuDocument,
        current: Option<Box<(usize, DjVuPage)>>,
    },
}

impl Book {
    pub fn catalog(&self) -> Option<&DjVuDocument> {
        match self {
            Self::Editable(doc) => Some(doc.inner()),
            Self::Paged { catalog, .. } => Some(catalog),
            Self::Indexed { .. } => None,
        }
    }

    pub fn count(&self) -> usize {
        match self {
            Self::Indexed { scans, .. } => scans.len(),
            Self::Editable(doc) => doc.page_count(),
            Self::Paged { catalog, .. } => catalog.page_count(),
        }
    }

    pub fn geometry(&self, index: usize) -> Result<(u32, u32, u16), String> {
        if let Some(doc) = self.catalog() {
            let page = doc.page(index).map_err(|e| e.to_string())?;
            let (w, h) = super::dimensions(page);
            return Ok((w, h, page.dpi()));
        }
        let Self::Indexed { scans, .. } = self else {
            unreachable!()
        };
        let info = &scans.get(index).ok_or("Invalid page")?.info;
        let (w, h) = (u32::from(info.width), u32::from(info.height));
        Ok(
            if matches!(
                info.rotation,
                djvu_rs::Rotation::Cw90 | djvu_rs::Rotation::Ccw90
            ) {
                (h, w, info.dpi)
            } else {
                (w, h, info.dpi)
            },
        )
    }

    pub fn trim(&mut self, budget: usize) {
        match self {
            Self::Indexed { current, .. } => {
                if let Some(page) = current {
                    page.1.inner().enforce_cache_budget(budget, &[]);
                }
            }
            Self::Editable(doc) => {
                doc.inner().enforce_cache_budget(budget, &[]);
            }
            Self::Paged { current, .. } => {
                if current
                    .as_ref()
                    .is_some_and(|p| p.1.render_cache_bytes() > budget)
                {
                    *current = None;
                }
            }
        }
    }

    pub fn page(&mut self, index: usize) -> Result<&DjVuPage, String> {
        match self {
            Self::Indexed {
                file,
                scans,
                current,
            } => {
                if current.as_ref().is_none_or(|p| p.0 != index) {
                    let scan = scans.get(index).ok_or("Invalid page")?;
                    *current = None;
                    *current = Some(Box::new((index, scan.read(file)?)));
                }
                current
                    .as_ref()
                    .unwrap()
                    .1
                    .inner()
                    .page(0)
                    .map_err(|e| e.to_string())
            }
            Self::Editable(doc) => doc.inner().page(index).map_err(|e| e.to_string()),
            Self::Paged { catalog, current } => {
                // A fresh lazy handle shares the mapping, but owns its caches.
                // Never materialize page chunks on the permanent catalog.
                if current.as_ref().is_none_or(|p| p.0 != index) {
                    let page = catalog.page(index).map_err(|e| e.to_string())?;
                    *current = Some(Box::new((index, page.clone())));
                }
                Ok(&current.as_ref().unwrap().1)
            }
        }
    }
}

fn invalid() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "Invalid or oversized DjVu bundle",
    )
}

fn be32(bytes: &[u8]) -> u64 {
    u64::from(u32::from_be_bytes(bytes.try_into().unwrap()))
}

// MmapDocument::open doesn't take ParseOptions. Bound the directory and
// eagerly copied global chunks first. Skip page bodies using the IFF lengths.
fn check_bundle(file: &mut File, len: u64) -> io::Result<Option<Vec<Scan>>> {
    // A flat bundle of independent scans needs no global decoder state.
    // Reuse the mandatory directory walk to index INFO headers only.
    let mut scans = Some(Vec::new());
    let mut previous = 0;
    let mut directory = None;
    let mut header = [0; 16];
    file.read_exact(&mut header)?;
    if &header[..8] != b"AT&TFORM" || &header[12..] != b"DJVM" || be32(&header[8..12]) + 12 != len {
        return Err(invalid());
    }
    let mut pos = 16;
    let mut global = 0;
    let mut pages = 0;
    let mut offsets = BTreeSet::new();
    let mut chunks = 0;
    while pos < len {
        file.seek(SeekFrom::Start(pos))?;
        file.read_exact(&mut header[..8])?;
        let n = be32(&header[4..8]);
        chunks += 1;
        if n > MAX_COMPONENT || pos + 8 + n > len || chunks > MAX_COMPONENTS + 1000 {
            return Err(invalid());
        }
        let mut page = false;
        if pos == 16 {
            if &header[..4] != b"DIRM" || n < 3 {
                return Err(invalid());
            }
            file.read_exact(&mut header[..3])?;
            let count = usize::from(u16::from_be_bytes([header[1], header[2]]));
            if header[0] & 0x80 == 0
                || !(1..=MAX_COMPONENTS).contains(&count)
                || (3 + 4 * count) as u64 > n
            {
                return Err(invalid());
            }
            let mut list = vec![0; 4 * count];
            file.read_exact(&mut list)?;
            directory = Some((
                pos + 11 + 4 * count as u64,
                n as usize - 3 - 4 * count,
                count,
            ));
            if header[0] != 0x81 {
                scans = None;
            }
            for item in list.chunks_exact(4) {
                if be32(item) <= previous {
                    scans = None;
                }
                previous = be32(item);
                if !offsets.insert(be32(item)) {
                    return Err(invalid());
                }
            }
        } else if &header[..4] == b"FORM" {
            if n < 4 || !offsets.remove(&pos) {
                return Err(invalid());
            }
            file.read_exact(&mut header[..4])?;
            page = &header[..4] == b"DJVU";
        } else if &header[..4] == b"DIRM" {
            return Err(invalid());
        }
        if page {
            pages += 1;
            if let Some(entries) = &mut scans {
                let mut chunk = [0; 18];
                if n >= 22 {
                    file.read_exact(&mut chunk)?;
                }
                if &chunk[..4] == b"INFO" && be32(&chunk[4..8]) == 10 {
                    let info = djvu_rs::PageInfo::parse(&chunk[8..]).map_err(|_| invalid())?;
                    entries.push(Scan {
                        offset: pos,
                        size: n as usize + 8,
                        info,
                    });
                } else {
                    scans = None;
                }
            }
        } else {
            if pos != 16 && &header[..4] != b"JUNK" {
                scans = None;
            }
            global += n;
        }
        if global > MAX_COMPONENT || pages > MAX_PAGES {
            return Err(invalid());
        }
        pos += 8 + n + (n & 1);
    }
    if pages == 0 || !offsets.is_empty() {
        return Err(invalid());
    }
    if scans.is_some() {
        let (start, size, count) = directory.ok_or_else(invalid)?;
        let mut compressed = vec![0; size];
        file.seek(SeekFrom::Start(start))?;
        file.read_exact(&mut compressed)?;
        let valid = djvu_rs::bzz::bzz_decode(&compressed).is_ok_and(|bytes| {
            bytes
                .get(3 * count..4 * count)
                .is_some_and(|flags| flags.iter().all(|v| v & 0x3f == 1))
        });
        if !valid {
            scans = None;
        }
    }
    Ok(scans)
}

#[test]
fn independent_scans_match_the_full_decoder_after_seeking() {
    use serde_json::json;
    use std::fs;
    let path = std::env::temp_dir().join(format!("djvu-index-{}.tmp", std::process::id()));
    let book = super::tests::fixture("colorbook");
    let bytes = djvu_rs::djvm::merge(&[&book, &book]).unwrap();
    fs::write(&path, &bytes).unwrap();
    let mut file = File::open(&path).unwrap();
    let scans = check_bundle(&mut file, bytes.len() as u64)
        .unwrap()
        .unwrap();
    let mut indexed = Book::Indexed {
        file,
        scans,
        current: None,
    };
    let mut reference = Book::Editable(super::parse(&bytes).unwrap());
    assert_eq!(indexed.count(), reference.count());
    assert!(indexed.page(indexed.count()).is_err());
    let last = indexed.count() - 1;
    let req = json!({"width":120});
    for i in [last, 0, last / 2] {
        assert_eq!(indexed.geometry(i).unwrap(), reference.geometry(i).unwrap());
        let image =
            |book: &mut Book| super::raster(book.page(i).unwrap(), &req, false, None).unwrap();
        assert_eq!(image(&mut indexed), image(&mut reference));
    }
    let req = json!({"start":last,"query":"color","limit":1});
    assert_eq!(
        super::find(&mut indexed, &req).unwrap(),
        super::find(&mut reference, &req).unwrap()
    );
    drop(indexed);
    let complex = super::tests::fixture("DjVu3Spec_bundled");
    fs::write(&path, &complex).unwrap();
    assert!(
        check_bundle(&mut File::open(&path).unwrap(), complex.len() as u64)
            .unwrap()
            .is_none()
    );
    fs::remove_file(path).unwrap();
}

#[test]
fn rejects_indirect_truncated_and_inconsistent_directories() {
    use std::fs;
    let path = std::env::temp_dir().join(format!("djvu-check-{}.tmp", std::process::id()));
    let book = super::tests::fixture("DjVu3Spec_bundled");
    let valid = |data: &[u8]| {
        fs::write(&path, data).unwrap();
        check_bundle(&mut File::open(&path).unwrap(), data.len() as u64).is_ok()
    };
    assert!(valid(&book));
    assert!(!valid(&book[..book.len() - 1]));
    for index in [12, 16, 24, 27] {
        let mut invalid = book.clone();
        invalid[index] ^= 0x80;
        assert!(!valid(&invalid));
    }
    fs::remove_file(path).unwrap();
}

pub(super) fn open(req: &Value) -> Result<Book, String> {
    let path = Path::new(req["path"].as_str().ok_or("Missing DjVu path")?);
    let len = req["length"]
        .as_u64()
        .filter(|&v| v > MAX_INPUT_BYTES as u64 && v <= MAX_FILE)
        .ok_or("Invalid DjVu length")?;
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or("Missing DjVu file")?;
    let parent = path
        .parent()
        .and_then(Path::file_name)
        .and_then(|n| n.to_str());
    let private = match parent {
        Some("workspace") => name.starts_with('f') && name.ends_with(".djvu"),
        Some("cache") => name.starts_with("incoming-") && name.ends_with(".tmp"),
        _ => false,
    };
    if !private || !path.is_absolute() || path.canonicalize().as_deref().ok() != Some(path) {
        return Err("Expected private DjVu snapshot".into());
    }
    let mut file = File::open(path).map_err(|e| e.to_string())?;
    let meta = file.metadata().map_err(|e| e.to_string())?;
    if !meta.is_file() || meta.len() != len {
        return Err("DjVu snapshot size changed".into());
    }
    if let Some(scans) = check_bundle(&mut file, len).map_err(|e| e.to_string())? {
        return Ok(Book::Indexed {
            file,
            scans,
            current: None,
        });
    }
    // SAFETY: the Android bridge supplies closed app-private snapshots only.
    // The workspace replaces files by atomic rename and staging is unlinked,
    // never modified in place. External content is copied before opening.
    let catalog = unsafe { MmapDocument::open(path) }
        .map_err(|e| e.to_string())?
        .into_document();
    if !(1..=MAX_PAGES).contains(&catalog.page_count()) {
        return Err("Invalid DjVu page count".into());
    }
    Ok(Book::Paged {
        catalog,
        current: None,
    })
}
