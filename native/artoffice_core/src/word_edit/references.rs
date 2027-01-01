use super::{Arc, Block, CharProps, Document, HashMap, J, Paragraph, editable, json, selection};
use wordcraft_doc::{Comment, InlineObject, PartKind, Pos, StoryRef, para::NoteKind};

const MAX_LIST: usize = 256;
const MAX_CHARS: usize = 4096;

pub(crate) fn summary(doc: &Document) -> J {
    let mut anchors = HashMap::new();
    let mut notes = Vec::new();
    let mut more = doc.comments.len() > MAX_LIST;
    let mut has_toc = false;
    let mut remaining = 128 * 1024;
    let mut excerpt = |id| {
        if remaining == 0 {
            return String::from("…");
        }
        let text = doc.plain_text(StoryRef::Part(id));
        let short = text
            .chars()
            .take(MAX_CHARS.min(remaining))
            .collect::<String>();
        remaining -= short.chars().count();
        if short.len() == text.len() {
            short
        } else {
            short + "…"
        }
    };
    for (index, block) in doc.body.iter().enumerate() {
        let Some(p) = block.as_para() else { continue };
        has_toc |= contains_toc(p);
        for object in &p.objects {
            match object {
                InlineObject::CommentStart { id } | InlineObject::CommentEnd { id } => {
                    anchors.entry(*id).or_insert(index);
                }
                InlineObject::NoteRef {
                    kind: NoteKind::Footnote,
                    id,
                    ..
                } => {
                    if notes.len() < MAX_LIST {
                        notes.push(json!({"block":index,"text":excerpt(*id)}));
                    } else {
                        more = true;
                    }
                }
                _ => {}
            }
        }
    }
    let comments: Vec<_> = doc
        .comments
        .iter()
        .take(MAX_LIST)
        .map(|(&id, c)| {
            json!({"id":id, "parent":c.parent, "block":anchors.get(&c.parent.unwrap_or(id)),
            "author":c.author.chars().take(128).collect::<String>(),
            "resolved":c.resolved, "text":excerpt(c.part)})
        })
        .collect();
    let sources: Vec<_> = doc
        .sources
        .iter()
        .take(MAX_LIST)
        .map(|s| {
            let short = |v: &str| v.chars().take(256).collect::<String>();
            json!({"tag":short(&s.tag),"title":short(&s.title),
            "author":short(author(s)),"year":short(&s.year),"usable":valid_tag(&s.tag)})
        })
        .collect();
    json!({"sources":sources,"moreSources":doc.sources.len()>MAX_LIST,"comments":comments,"footnotes":notes,"more":more,"hasToc":has_toc,"canUpdateToc":has_toc && toc_range(doc).is_some()})
}

fn contains_toc(p: &Paragraph) -> bool {
    p.props.style.as_deref() == Some("TOCHeading")
        || p.objects.iter().any(|obj| {
            matches!(obj, InlineObject::Field { instr, .. }
            if instr.split_whitespace().next().is_some_and(|s| s.eq_ignore_ascii_case("TOC")))
        })
}

const TOC_CODE: &str = r#"TOC \o "1-3" \n \u"#;

// Only replace cached entries of the single, unlocked mobile outline. Leave
// custom instructions, embedded links, section breaks and tracked edits alone.
fn toc_range(doc: &Document) -> Option<std::ops::Range<usize>> {
    let mut found = doc.body.iter().enumerate().filter_map(|(i, b)| {
        let p = b.as_para()?;
        contains_toc(p).then_some((i, p))
    });
    let (i, head) = found.next()?;
    if found.next().is_some()
        || head.props.style.as_deref() != Some("TOCHeading")
        || !matches!(head.objects.as_slice(), [InlineObject::Field{ instr, locked:false, .. }] if instr.trim()==TOC_CODE)
    {
        return None;
    }
    let mut end = i + 1;
    while let Some(p) = doc.body.get(end).and_then(|b| b.as_para()) {
        let style = p.props.style.as_deref().unwrap_or("");
        if !style.starts_with("TOC") {
            break;
        }
        if !matches!(style, "TOC1" | "TOC2" | "TOC3")
            || !editable(p)
            || p.section.is_some()
            || p.props.fmt_change.is_some()
            || p.text.contains('\t')
        {
            return None;
        }
        end += 1;
    }
    (end > i + 1).then_some(i + 1..end)
}

fn insert_toc(doc: &mut Document, title: &str, refresh: bool) -> Result<(), String> {
    let target = if refresh {
        toc_range(doc).ok_or("Unsupported table of contents")?
    } else {
        0..0
    };

    let mut head = Paragraph::with_text(title, CharProps::default()).styled("TOCHeading");
    // WordCraft wraps the contiguous TOC1..TOC3 paragraphs in this field.
    // The mobile text preview has no page layout, so omit page numbers.
    head.insert_object(
        head.len(),
        InlineObject::Field {
            instr: TOC_CODE.into(),
            result: String::new(),
            locked: false,
            dirty: false,
            code: false,
            form: String::new(),
        },
        &CharProps::default(),
    )
    .map_err(|e| e.to_string())?;
    let mut entries = vec![Arc::new(Block::Para(head))];
    let mut styles = HashMap::new();
    for (i, block) in doc.body.iter().enumerate() {
        if refresh && (target.start - 1..target.end).contains(&i) {
            continue;
        }
        let Some(p) = block.as_para() else { continue };
        if contains_toc(p) {
            return Err("A table of contents already exists".into());
        }
        let style = p.props.style.as_deref().unwrap_or("Normal");
        let level = p.props.outline_level.or_else(|| {
            *styles
                .entry(style)
                .or_insert_with(|| doc.styles.para_style_props(style).0.outline_level)
        });
        let Some(level @ 0..=2) = level else { continue };
        let text = p.plain_text();
        if text.trim().is_empty() {
            continue;
        }
        if entries.len() > 1024 {
            return Err("Too many headings".into());
        }
        let entry = Paragraph::with_text(text.trim(), CharProps::default())
            .styled(&format!("TOC{}", level + 1));
        entries.push(Arc::new(Block::Para(entry)));
    }
    if entries.len() == 1 {
        return Err("No headings at levels 1–3".into());
    }
    if refresh {
        entries.remove(0);
    }
    doc.body.splice(target, entries);
    Ok(())
}

fn author(s: &wordcraft_doc::Source) -> &str {
    if !s.corporate.is_empty() {
        &s.corporate
    } else if !s.author.is_empty() {
        &s.author
    } else {
        &s.title
    }
}

fn valid_tag(tag: &str) -> bool {
    !tag.is_empty()
        && tag.len() <= 256
        && tag
            .chars()
            .all(|c| c.is_alphanumeric() || matches!(c, '_' | '-' | '.'))
}

fn cite(doc: &mut Document, req: &J, index: usize, end: usize) -> Result<(), String> {
    let source = if let Some(tag) = req.get("tag") {
        let tag = tag
            .as_str()
            .filter(|t| valid_tag(t))
            .ok_or("Invalid source tag")?;
        doc.sources
            .iter()
            .find(|s| s.tag == tag)
            .ok_or("Unknown source")?
    } else {
        let field = |key: &str, limit: usize| -> Result<String, String> {
            let v = req[key].as_str().unwrap_or("").trim();
            if v.encode_utf16().count() > limit
                || v.contains(wordcraft_doc::para::OBJ)
                || v.chars().any(char::is_control)
            {
                return Err("Invalid source".into());
            }
            Ok(v.to_owned())
        };
        let title = field("title", 256)?;
        let year = field("year", 4)?;
        if title.is_empty()
            || (!year.is_empty() && (year.len() != 4 || !year.bytes().all(|b| b.is_ascii_digit())))
        {
            return Err("Enter a title and an optional four-digit year".into());
        }
        let taken = doc
            .sources
            .iter()
            .map(|s| s.tag.to_ascii_lowercase())
            .collect::<std::collections::HashSet<_>>();
        let tag = (1..=taken.len() + 1)
            .map(|i| format!("Ref{i}"))
            .find(|t| !taken.contains(&t.to_ascii_lowercase()))
            .ok_or("No available tag")?;
        doc.sources.push(wordcraft_doc::Source {
            tag,
            title,
            author: field("author", 256)?,
            year,
            kind: "book".into(),
            ..Default::default()
        });
        doc.sources.last().unwrap()
    };
    let mut label = author(source).chars().take(256).collect::<String>();
    if !source.year.is_empty() {
        label.push_str(", ");
        label.extend(source.year.chars().take(16));
    }
    doc.insert_object(
        &Pos::body(index, end),
        InlineObject::Field {
            instr: format!("CITATION {}", source.tag),
            result: format!("({label})"),
            locked: false,
            dirty: false,
            code: false,
            form: String::new(),
        },
        &CharProps::default(),
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub(super) fn edit(doc: &mut Document, req: &J, action: &str) -> Result<(), String> {
    if action == "update_toc" {
        return insert_toc(doc, "", true);
    }
    let mut parent = None;
    if matches!(action, "resolve_comment" | "reply_comment") {
        let id = req["id"]
            .as_u64()
            .and_then(|v| u32::try_from(v).ok())
            .ok_or("Invalid comment")?;
        let root = doc
            .comments
            .get_mut(&id)
            .filter(|c| c.parent.is_none())
            .ok_or("No such thread")?;
        if action == "resolve_comment" {
            root.resolved = req["resolved"].as_bool().ok_or("Missing resolution")?;
            return Ok(());
        }
        if root.resolved {
            return Err("Reopen the thread first".into());
        }
        parent = Some(id);
    }
    let anchor = if parent.is_none() && action != "insert_toc" {
        let index = req["block"]
            .as_u64()
            .and_then(|v| usize::try_from(v).ok())
            .ok_or("Invalid block")?;
        let para = doc
            .body
            .get(index)
            .and_then(|b| b.as_para())
            .filter(|p| editable(p))
            .ok_or("Select a plain paragraph")?;
        Some((index, selection(para, req)?))
    } else {
        None
    };
    if action == "cite" {
        let (index, range) = anchor.ok_or("Missing citation anchor")?;
        return cite(doc, req, index, range.end);
    }
    let text = req["text"]
        .as_str()
        .map(str::trim)
        .filter(|s| {
            !s.is_empty()
                && s.encode_utf16().count() <= MAX_CHARS
                && !s.contains(wordcraft_doc::para::OBJ)
                && !s.chars().any(|c| c.is_control() && !c.is_whitespace())
        })
        .ok_or("Invalid note text")?;
    if action == "insert_toc" {
        return insert_toc(doc, text, false);
    }
    let blocks = text
        .lines()
        .map(|line| {
            Arc::new(Block::Para(Paragraph::with_text(
                line,
                CharProps::default(),
            )))
        })
        .collect();
    let kind = if action == "footnote" {
        PartKind::Footnote
    } else {
        PartKind::Comment
    };
    let part = doc.try_add_part(kind, blocks).map_err(|e| e.to_string())?;
    let props = CharProps::default();
    if action == "footnote" {
        let (index, range) = anchor.ok_or("Missing note anchor")?;
        doc.insert_object(
            &Pos::body(index, range.end),
            InlineObject::NoteRef {
                kind: NoteKind::Footnote,
                id: part,
                custom: String::new(),
            },
            &props,
        )
        .map_err(|e| e.to_string())?;
        return Ok(());
    }
    let id = wordcraft_doc::free_id(
        doc.comments.keys().next_back().copied(),
        doc.comments.keys().copied(),
        0,
    )
    .ok_or("No free comment id")?;
    let date = req["date"]
        .as_str()
        .unwrap_or_default()
        .chars()
        .take(40)
        .collect::<String>();
    doc.comments.insert(
        id,
        Comment {
            part,
            parent,
            author: "Omnialldoc".into(),
            date_utc: (!date.is_empty()).then(|| date.clone()),
            date,
            ..Default::default()
        },
    );
    if let Some((index, range)) = anchor {
        doc.insert_object(
            &Pos::body(index, range.end),
            InlineObject::CommentEnd { id },
            &props,
        )
        .map_err(|e| e.to_string())?;
        doc.insert_object(
            &Pos::body(index, range.start),
            InlineObject::CommentStart { id },
            &props,
        )
        .map_err(|e| e.to_string())?;
    }
    Ok(())
}
