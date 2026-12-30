//! Text revisions in simple body paragraphs. Do not resolve moves, paragraph
//! marks, object anchors or formatting changes as if they were typed text.
use super::{Arc, Block, Document, J, Paragraph, editable};
use wordcraft_doc::{Revision, RevisionKind};

pub(super) fn simple(p: &Paragraph) -> bool {
    p.objects.is_empty()
        && p.mark.ins.is_none()
        && p.mark.del.is_none()
        && p.mark.fmt_change.is_none()
        && p.props.fmt_change.is_none()
        && p.props.num_change.is_none()
        && p.text.len() <= 65536
}

fn resolvable(doc: &Document, p: &Paragraph) -> bool {
    simple(p)
        && p.runs.len() <= 4096
        && p.runs.iter().all(|run| {
            let c = &run.props;
            c.fmt_change.is_none()
                && !(c.ins.is_some() && c.del.is_some())
                && [(c.ins, RevisionKind::Insert), (c.del, RevisionKind::Delete)]
                    .into_iter()
                    .all(|(id, kind)| {
                        id.is_none_or(|i| {
                            doc.revisions
                                .get(i as usize)
                                .is_some_and(|r| r.kind == kind && r.move_name.is_none())
                        })
                    })
        })
}

pub(super) fn describe(doc: &Document, p: &Paragraph, block: &mut J) {
    let writable = doc.settings.protection.is_none() && !doc.settings.protect_formatting;
    if simple(p) && editable(p) && writable {
        block["trackable"] = J::Bool(true);
    }
    if p.runs
        .iter()
        .any(|r| r.props.ins.is_some() || r.props.del.is_some())
    {
        block["revised"] = J::Bool(true);
        block["canResolve"] = J::Bool(writable && resolvable(doc, p));
    }
}

// Use UTF-8 boundaries and exclude both ends common to the two versions.
// Existing runs outside the changed span retain their styles and links.
fn propose(doc: &mut Document, i: usize, text: &str, date: &str) -> Result<(), String> {
    let p = doc
        .body
        .get(i)
        .and_then(|b| b.as_para())
        .ok_or("Missing paragraph")?;
    if !simple(p)
        || !editable(p)
        || text.contains(['\0', wordcraft_doc::para::OBJ])
        || text.len() > 65536
        || p.text == text
    {
        return Err("Unsupported revision".into());
    }
    let start = p
        .text
        .chars()
        .zip(text.chars())
        .take_while(|(a, b)| a == b)
        .map(|(a, _)| a.len_utf8())
        .sum::<usize>();
    let tail = p.text[start..]
        .chars()
        .rev()
        .zip(text[start..].chars().rev())
        .take_while(|(a, b)| a == b)
        .map(|(a, _)| a.len_utf8())
        .sum::<usize>();
    let end = p.text.len() - tail;
    let add = &text[start..text.len() - tail];
    if p.text.len() + add.len() > 65536 {
        return Err("Revision exceeds 64 KiB".into());
    }
    let mut props = p.props_at(start).clone();
    let mut revision = |kind| {
        let id = doc.revisions.len() as u32;
        doc.revisions.push(Revision::new(kind, "Omnialldoc", date));
        id
    };
    let Block::Para(p) = Arc::make_mut(&mut doc.body[i]) else {
        unreachable!()
    };
    if end > start {
        let id = revision(RevisionKind::Delete);
        p.format(start, end, &|c| c.del = Some(id))
            .map_err(|e| e.to_string())?;
    }
    if !add.is_empty() {
        props.ins = Some(revision(RevisionKind::Insert));
        p.insert_text(end, add, &props).map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn resolve(doc: &mut Document, i: usize, accept: bool) -> Result<(), String> {
    let p = doc
        .body
        .get(i)
        .and_then(|b| b.as_para())
        .ok_or("Missing paragraph")?;
    if !resolvable(doc, p)
        || !p
            .runs
            .iter()
            .any(|r| r.props.ins.is_some() || r.props.del.is_some())
    {
        return Err("Unsupported revision".into());
    }
    let mut remove: Vec<std::ops::Range<usize>> = Vec::new();
    for (range, props) in p.run_ranges() {
        if if accept {
            props.del.is_some()
        } else {
            props.ins.is_some()
        } {
            match remove.last_mut() {
                Some(prev) if prev.end == range.start => prev.end = range.end,
                _ => remove.push(range),
            }
        }
    }
    if remove.len() > 256 {
        return Err("Too many revision ranges".into());
    }
    let Block::Para(p) = Arc::make_mut(&mut doc.body[i]) else {
        unreachable!()
    };
    for range in remove.into_iter().rev() {
        p.delete(range.start, range.end)
            .map_err(|e| e.to_string())?;
    }
    p.format(0, p.text.len(), &|c| {
        c.ins = None;
        c.del = None;
    })
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub(super) fn apply(doc: &mut Document, j: &J, action: &str) -> Result<(), String> {
    let index = |entry: &J| {
        entry["block"]
            .as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .ok_or("Invalid paragraph")
    };
    let date = j["date"]
        .as_str()
        .filter(|s| s.len() <= 40 && s.is_ascii() && !s.chars().any(char::is_control))
        .unwrap_or("");
    match action {
        "track_changes" => {
            doc.settings.track_changes = j["enabled"].as_bool().ok_or("Missing tracking mode")?
        }
        "resolve_revision" => resolve(
            doc,
            index(j)?,
            j["accept"].as_bool().ok_or("Missing review decision")?,
        )?,
        "paragraph" if doc.settings.track_changes => {
            if j.as_object()
                .unwrap()
                .keys()
                .any(|k| !matches!(k.as_str(), "action" | "text" | "block" | "date"))
            {
                return Err("Only text edits can be tracked".into());
            }
            propose(
                doc,
                index(j)?,
                j["text"].as_str().ok_or("Missing revision")?,
                date,
            )?;
        }
        "merge_text" => {
            let changes = j["changes"]
                .as_array()
                .filter(|a| !a.is_empty() && a.len() <= 128)
                .ok_or("Invalid revision list")?;
            for item in changes {
                let i = index(item)?;
                let p = doc
                    .body
                    .get(i)
                    .and_then(|b| b.as_para())
                    .ok_or("Invalid merge target")?;
                if item["before"].as_str() != Some(p.text.as_str()) {
                    return Err("Paragraph changed before merge".into());
                }
                propose(
                    doc,
                    i,
                    item["text"].as_str().ok_or("Missing revision")?,
                    date,
                )?;
            }
        }
        _ => return Err("Only text edits can be tracked".into()),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use serde_json::json;
    use super::super::tests::edit;
    use super::*;
    fn original() -> Vec<u8> {
        let mut d = Document::new();
        d.body = ["До 😀 конца", "Keep"]
            .map(|s| Arc::new(Block::Para(Paragraph::with_text(s, Default::default()))))
            .into();
        wordcraft_docx::write(&d).unwrap()
    }
    #[test]
    fn tracking_survives_reopen_insertion_deletion_and_both_decisions() {
        let tracked = edit(
            &original(),
            json!({"action":"track_changes","enabled":true}),
        )
        .unwrap();
        for next in ["До замены конца", "До 😀 конца!", "", "До конца"]
        {
            let proposed = edit(
                &tracked,
                json!({"action":"paragraph","block":0,"text":next,"date":"2026-01-30T12:22:30Z"}),
            )
            .unwrap();
            let d = wordcraft_docx::read(&proposed).unwrap();
            assert!(d.settings.track_changes);
            assert_eq!(d.body[0].as_para().unwrap().final_text(), next);
            assert_eq!(super::super::preview(&d)[0]["canResolve"], true);
            for accept in [true, false] {
                let b = edit(
                    &proposed,
                    json!({"action":"resolve_revision","block":0,"accept":accept}),
                )
                .unwrap();
                let d = wordcraft_docx::read(&b).unwrap();
                let p = d.body[0].as_para().unwrap();
                assert!(editable(p));
                assert_eq!(p.text, if accept { next } else { "До 😀 конца" });
            }
        }
        assert!(
            edit(
                &tracked,
                json!({"action":"paragraph","block":0,"text":"oops","bold":true})
            )
            .is_err()
        );
    }
    #[test]
    fn merge_checks_originals_and_does_not_change_other_paragraphs() {
        let bytes = original();
        let mut req =
            json!({"action":"merge_text","changes":[{"block":1,"before":"Keep","text":"New"}]});
        let proposed = edit(&bytes, req.clone()).unwrap();
        let d = wordcraft_docx::read(&proposed).unwrap();
        assert_eq!(d.body[1].as_para().unwrap().final_text(), "New");
        assert_eq!(d.body[0].as_para().unwrap().text, "До 😀 конца");
        assert!(edit(&proposed, req.clone()).is_err());
        req["changes"][0]["before"] = json!("Stale");
        assert!(edit(&bytes, req).is_err());
    }
}
