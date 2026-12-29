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
    json!({"comments":comments,"footnotes":notes,"more":more,"hasToc":has_toc})
}

fn contains_toc(p: &Paragraph) -> bool {
    p.props.style.as_deref() == Some("TOCHeading")
        || p.objects.iter().any(|obj| {
            matches!(obj, InlineObject::Field { instr, .. }
            if instr.split_whitespace().next().is_some_and(|s| s.eq_ignore_ascii_case("TOC")))
        })
}

fn insert_toc(doc: &mut Document, title: &str) -> Result<(), String> {
    let mut head = Paragraph::with_text(title, CharProps::default()).styled("TOCHeading");
    // WordCraft wraps the contiguous TOC1..TOC3 paragraphs in this field.
    // The mobile text preview has no page layout, so omit page numbers.
    head.insert_object(
        head.len(),
        InlineObject::Field {
            instr: r#"TOC \o "1-3" \n \u"#.into(),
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
    for block in &doc.body {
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
    doc.body.splice(0..0, entries);
    Ok(())
}

pub(super) fn edit(doc: &mut Document, req: &J, action: &str) -> Result<(), String> {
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
        return insert_toc(doc, text);
    }
    let anchor = if parent.is_none() {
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
