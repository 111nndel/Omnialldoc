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

pub(super) enum Book {
    Editable(Document),
    Paged {
        catalog: DjVuDocument,
        current: Option<Box<(usize, DjVuPage)>>,
    },
}

impl Book {
    pub fn inner(&self) -> &DjVuDocument {
        match self {
            Self::Editable(doc) => doc.inner(),
            Self::Paged { catalog, .. } => catalog,
        }
    }

    pub fn trim(&mut self, budget: usize) {
        match self {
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
fn check_bundle(file: &mut File, len: u64) -> io::Result<()> {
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
            for item in list.chunks_exact(4) {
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
        } else {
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
    Ok(())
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
    check_bundle(&mut file, len).map_err(|e| e.to_string())?;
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
