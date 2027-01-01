//! Bounded paragraph editing through the pinned WordCraft document model.
mod tables;
mod revisions;
mod page_setup;
pub(crate) mod pictures;
pub(crate) mod references;
use std::{borrow::Cow, collections::HashMap, sync::Arc};
use serde_json::{json, Value as J};
use wordcraft_doc::{Block, CharProps, Document, ListKind, Paragraph};
use wordcraft_doc::numbering::Counters;
use wordcraft_doc::props::{Align, Highlight, LineSpacing, NumRef, TextColor, Underline};
use wordcraft_doc::section::NumFormat;
use super::{AcResult, decode, protect, MAX_INPUT_BYTES, MAX_TEXT_BYTES};

pub(super) fn offset(text: &str, units: u64) -> Result<usize,String> {
    let mut consumed=0u64;
    for (byte,c) in text.char_indices() {
        if consumed==units {return Ok(byte)}
        consumed+=c.len_utf16() as u64;
        if consumed>units {return Err("Selection splits a UTF-16 surrogate pair".into())}
    }
    if consumed==units {Ok(text.len())} else {Err("Selection outside paragraph".into())}
}
pub(super) fn replace_text(p:&mut Paragraph,text:&str)->Result<(),String>{
    if text.contains('\0') || text.contains(wordcraft_doc::para::OBJ) {return Err("Unsupported control character".into())}
    if text.len()>65536 {return Err("Paragraph exceeds 64 KiB".into())}
    // Keep unchanged prefix/suffix runs and paragraph properties intact.
    let prefix=p.text.chars().zip(text.chars()).take_while(|(a,b)|a==b).map(|(a,_)|a.len_utf8()).sum::<usize>();
    let tail=p.text[prefix..].chars().rev().zip(text[prefix..].chars().rev())
        .take_while(|(a,b)|a==b).map(|(a,_)|a.len_utf8()).sum::<usize>();
    let end=p.text.len()-tail;
    let props=p.props_at(prefix).clone();
    p.delete(prefix,end).map_err(|e|e.to_string())?;
    p.insert_text(prefix,&text[prefix..text.len()-tail],&props).map_err(|e|e.to_string())?;
    Ok(())
}
fn number(j:&J,key:&str,min:f64,max:f64)->Result<Option<f32>,String>{
    let Some(value)=j.get(key) else {return Ok(None)};
    let n=value.as_f64().ok_or_else(||format!("Invalid {key}"))?;
    if !n.is_finite() || !(min..=max).contains(&n) {return Err(format!("{key} outside supported range"))}
    Ok(Some(n as f32))
}
fn bool_field(j:&J,key:&str)->Result<Option<bool>,String>{
    j.get(key).map(|v|v.as_bool().ok_or_else(||format!("Invalid {key}"))).transpose()
}
fn units(j:&J,key:&str,default:u64)->Result<u64,String>{
    match j.get(key) {None=>Ok(default),Some(v)=>v.as_u64().ok_or_else(||format!("Invalid {key} selection offset"))}
}
fn selection(p: &Paragraph, j: &J) -> Result<std::ops::Range<usize>, String> {
    let a = offset(&p.text, units(j, "start", 0)?)?;
    let b = offset(&p.text, units(j, "end", p.text.encode_utf16().count() as u64)?)?;
    if a > b { return Err("Reversed selection".into()); }
    Ok(a..b)
}

// Rebuild text once, keeping each original run and its link and style.
// A single input character can expand into several output characters.
fn transform_text(p: &mut Paragraph, j: &J) -> Result<(), String> {
    let edit = super::text_edit::TextEdit::parse(j["case"].as_str())?;
    let mut writer = edit.start(&p.text, selection(p, j)?);
    let mut output = String::with_capacity(p.text.len());
    let mut start = 0;
    for run in &mut p.runs {
        let end = start + run.len;
        let before = output.len();
        let text = p.text.get(start..end).ok_or("Invalid text run")?;
        writer.append(text, start, &mut output);
        run.len = output.len() - before;
        start = end;
    }
    p.runs.retain(|run| run.len > 0);
    if start != p.text.len() { return Err("Incomplete paragraph runs".into()); }
    if output.len() > 65536 { return Err("Paragraph exceeds 64 KiB".into()); }
    p.text = output;
    p.touch();
    Ok(())
}

fn patch(p:&mut Paragraph,j:&J)->Result<(),String>{
    if let Some(text)=j.get("text") {replace_text(p,text.as_str().ok_or("Text must be a string")?)?;}
    if j.get("case").is_some() { transform_text(p, j)?; }
    if let Some(c)=j.get("char") {
        let object=c.as_object().ok_or("Invalid character properties")?;
        for key in object.keys() {if !["bold","italic","underline","strike","highlight","size","color","clear","link"].contains(&key.as_str()){return Err("Unsupported character property".into())}}
        let clear = bool_field(c, "clear")?.unwrap_or(false);
        let bold=bool_field(c,"bold")?;let italic=bool_field(c,"italic")?;let underline=bool_field(c,"underline")?;
        let strike = bool_field(c, "strike")?;
        let highlight = c.get("highlight").map(|v| {
            let name = v.as_str().ok_or("Invalid highlight")?;
            Highlight::ALL.iter().copied().find(|h| h.ooxml() == name).ok_or("Invalid highlight")
        }).transpose()?;
        let size=number(c,"size",4.0,96.0)?;
        let color=c.get("color").map(|v|if v.is_null() {Ok(TextColor::Auto)} else {v.as_str().and_then(TextColor::parse).ok_or("Invalid color")}).transpose()?;
        let range = selection(p, j)?;
        let (a, b) = (range.start, range.end);
        let link = match c.get("link") {
            None => None,
            Some(_) if range.is_empty() || !j["start"].is_u64() || !j["end"].is_u64() =>
                return Err("Select text for the link".into()),
            Some(J::Null) => Some(None),
            Some(J::String(target)) => {
                let host = target.strip_prefix("https://").or_else(|| target.strip_prefix("http://"))
                    .and_then(|rest| rest.split(['/', '?', '#']).next()).unwrap_or("");
                if host.is_empty() || host.contains('@') || target.len() > 2048 ||
                    target.contains(['\\', '<', '>', '"']) ||
                    target.chars().any(|ch| ch.is_whitespace() || ch.is_control()) {
                    return Err("Invalid web address".into());
                }
                Some(Some(target.clone()))
            }
            _ => return Err("Invalid web address".into()),
        };
        let change=|r:&mut CharProps|{
            if let Some(target) = &link {
                if target.is_none() { *r = r.unlinked(); }
                else { r.link.clone_from(target); }
            }
            if clear { *r = r.cleared(); }
            if let Some(v)=bold {r.bold=Some(v)}; if let Some(v)=italic {r.italic=Some(v)};
            if let Some(v)=underline {r.underline=Some(if v {Underline::Single}else{Underline::None})};
            if let Some(v) = strike { r.strike = Some(v); r.double_strike = Some(false); }
            if let Some(v) = highlight { r.highlight = Some(v); }
            if let Some(v)=size {r.size=Some(v)};if let Some(v)=color {r.color=Some(v)};
        };
        if p.text.is_empty(){change(&mut p.mark)}else{p.format(a,b,&change).map_err(|e|e.to_string())?;}
    }
    if let Some(v)=j.get("align") {p.props.align=Some(match v.as_str().ok_or("Invalid alignment")? {
        "left"=>Align::Left,"center"=>Align::Center,"right"=>Align::Right,"justify"=>Align::Justify,_=>return Err("Unknown alignment".into())});}
    if let Some(v)=number(j,"indentLeft",0.0,144.0)? {p.props.indent_left=Some(v)}
    if let Some(v)=number(j,"indentFirst",-72.0,144.0)? {p.props.indent_first=Some(v)}
    if let Some(points) = number(j, "spaceBefore", 0.0, 72.0)? {
        p.props.space_before = Some(points);
        p.props.space_before_auto = Some(false);
    }
    if let Some(points) = number(j, "spaceAfter", 0.0, 72.0)? {
        p.props.space_after = Some(points);
        p.props.space_after_auto = Some(false);
    }
    if let Some(v)=number(j,"lineSpacing",1.0,3.0)? {p.props.line_spacing=Some(LineSpacing::Multiple(v))}
    if let Some(value) = bool_field(j, "pageBreakBefore")? {
        p.props.page_break_before = Some(value);
    }
    p.touch();Ok(())
}
pub(super) fn editable(p:&Paragraph)->bool {
    p.objects.is_empty() && !p.runs.iter().any(|r|r.props.ins.is_some()||r.props.del.is_some()||r.props.fmt_change.is_some())
}

fn numbering(doc: &Document, paragraph: &Paragraph) -> Option<NumRef> {
    paragraph.props.numbering.or_else(|| {
        let style = paragraph.props.style.as_deref().unwrap_or("Normal");
        doc.styles.para_style_props(style).0.numbering
    }).filter(|number| number.num != 0)
}

fn list_reference(doc: &mut Document, at: usize, kind: &J) -> Result<NumRef, String> {
    let (kind, format, label) = match kind.as_str() {
        Some("none") => return Ok(NumRef { num: 0, level: 0 }),
        Some("bullet") => (ListKind::Bullet, NumFormat::Bullet, "•"),
        Some("numbered") => (ListKind::Numbered, NumFormat::Decimal, "%1."),
        _ => return Err("Unsupported list style".into()),
    };
    // Prefer this paragraph's list, then the previous or next adjacent list.
    // A section break separates lists created by the mobile editor.
    for index in [Some(at), at.checked_sub(1), at.checked_add(1)].into_iter().flatten() {
        let Some(paragraph) = doc.body.get(index).and_then(|block| block.as_para()) else {
            continue;
        };
        let boundary = doc.body[at.min(index)].as_para().is_some_and(|p| p.section.is_some());
        if index != at && boundary {
            continue;
        }
        if let Some(reference) = numbering(doc, paragraph)
            && reference.level == 0
            && doc.numbering.level(reference.num, 0).is_some_and(|level| {
                level.format == format && level.text == label
            })
        {
            return Ok(reference);
        }
    }
    let num = Arc::make_mut(&mut doc.numbering)
        .try_add_list(kind).map_err(|error| error.to_string())?;
    Ok(NumRef { num, level: 0 })
}
fn page_break(doc: &Document, p: &Paragraph) -> bool {
    p.props.page_break_before.unwrap_or_else(|| {
        let style = p.props.style.as_deref().unwrap_or("Normal");
        doc.styles.para_style_props(style).0.page_break_before.unwrap_or(false)
    })
}

// A second paragraph should not inherit a forced page break from the first.
fn clear_break(doc: &Document, p: &mut Paragraph) {
    p.props.page_break_before = None;
    if page_break(doc, p) {
        p.props.page_break_before = Some(false);
    }
}

fn replace_matches(doc:&mut wordcraft_doc::Document,j:&J,all:bool)->Result<(),String> {
    let mut plan = super::text_edit::Replacement::parse(j)?;
    let (find, replacement) = (plan.find, plan.with);
    let index=if all {None} else {Some(j.get("block").and_then(J::as_u64).and_then(|n|usize::try_from(n).ok()).ok_or("Invalid paragraph index")?)};
    if index.is_some_and(|n|n>=doc.body.len()) {return Err("Paragraph not found".into())}
    for (i,block) in doc.body.iter_mut().enumerate() {
        if index.is_some_and(|n|n!=i) {continue}
        let Block::Para(p)=Arc::make_mut(block) else {
            if !all {return Err("Selected block is not a paragraph".into())} else {continue}
        };
        let ranges=if all {plan.spans(&p.text)?} else {
            let a=offset(&p.text,units(j,"start",u64::MAX)?)?;
            let b=offset(&p.text,units(j,"end",u64::MAX)?)?;
            if p.text.get(a..b)!=Some(find) || !plan.accepts(&p.text,a,b) {return Err("The selected match has changed; find it again".into())}
            plan.count = 1;
            vec![(a,b)]
        };
        if ranges.is_empty() {continue}
        if !editable(p) {return Err("A matching paragraph contains protected revisions or inline objects".into())}
        if plan.result_len(p.text.len(), ranges.len()) > 65536 {return Err("Replacement paragraph exceeds 64 KiB".into())}
        for (a,b) in ranges.into_iter().rev() {
            let props=p.props_of_char(a).clone();
            p.delete(a,b).map_err(|e|e.to_string())?;
            p.insert_text(a,replacement,&props).map_err(|e|e.to_string())?;
        }
        p.touch();
    }
    if plan.count==0 {return Err("No matching text in editable paragraphs".into())}
    Ok(())
}
#[unsafe(no_mangle)]
pub extern "C" fn ac_docx_edit(data:*const u8,len:usize,req:*const u8,req_len:usize)->AcResult{
    protect(||{
        let j:J=serde_json::from_slice(decode(req,req_len,MAX_TEXT_BYTES)?).map_err(|e|format!("Invalid edit request: {e}"))?;
        let action=j.get("action").and_then(J::as_str).ok_or("Missing Word action")?;
        let mut doc=wordcraft_docx::read(decode(data,len,MAX_INPUT_BYTES)?).map_err(|e|e.to_string())?;
        if doc.settings.protection.is_some() || doc.settings.protect_formatting {return Err("Protected DOCX cannot be edited".into())}
        if doc.settings.track_changes || matches!(action, "resolve_revision" | "track_changes" | "merge_text") {
            revisions::apply(&mut doc,&j,action)?;
            return wordcraft_docx::write(&doc).map_err(|e|e.to_string());
        }
        if matches!(action, "add_comment" | "reply_comment" | "resolve_comment" | "footnote" | "insert_toc" | "update_toc" | "cite") {
            references::edit(&mut doc, &j, action)?;
            return wordcraft_docx::write(&doc).map_err(|e| e.to_string());
        }
        if action == "insert_picture" {
            pictures::insert(&mut doc, &j)?;
            return wordcraft_docx::write(&doc).map_err(|e| e.to_string());
        }
        if action == "page_setup" {
            page_setup::edit(&mut doc, &j)?;
            return wordcraft_docx::write(&doc).map_err(|e| e.to_string());
        }
        if action == "table" {
            tables::edit(&mut doc, &j)?;
            return wordcraft_docx::write(&doc).map_err(|e| e.to_string());
        }
        if matches!(action, "replace_one" | "replace_all") {
            replace_matches(&mut doc, &j, action == "replace_all")?;
            return wordcraft_docx::write(&doc).map_err(|e|e.to_string())
        }
        let index = j.get("block").and_then(J::as_u64).and_then(|n| usize::try_from(n).ok())
            .ok_or("Invalid block index")?;
        let p = doc.body.get(index).and_then(|block| block.as_para())
            .ok_or("Selected block is not a paragraph")?;
        if !editable(p) {
            return Err("Paragraph has inline objects or tracked revisions; editing is unavailable".into())
        }
        if action != "paragraph" {
            let allowed = |key: &str| matches!(key, "action" | "block")
                || (action == "insert_paragraph" && key == "before")
                || (action == "split_paragraph" && key == "start");
            if j.as_object().unwrap().keys().any(|key| !allowed(key)) {
                return Err("Unexpected paragraph operation parameters".into());
            }
            match action {
                "insert_paragraph" => {
                    let before = j["before"].as_bool().ok_or("Missing insertion side")?;
                    let mut blank = Paragraph::with_text("", p.mark.unlinked());
                    blank.props = p.props.formatting();
                    clear_break(&doc, &mut blank);
                    doc.body.insert(index + usize::from(!before), Arc::new(Block::Para(blank)));
                }
                "split_paragraph" => {
                    let cut = offset(&p.text, units(&j, "start", u64::MAX)?)?;
                    if cut == 0 || cut == p.text.len() || p.text.len() > 65536 {
                        return Err("Place the cursor inside a paragraph".into());
                    }
                    let Block::Para(first) = Arc::make_mut(&mut doc.body[index]) else { unreachable!() };
                    let mut second = first.split_off(cut).map_err(|e| e.to_string())?;
                    clear_break(&doc, &mut second);
                    doc.body.insert(index + 1, Arc::new(Block::Para(second)));
                }
                "join_next" if p.section.is_none() => {
                    let next = doc.body.get(index + 1).and_then(|b| b.as_para())
                        .filter(|q| editable(q) && !page_break(&doc, q))
                        .ok_or("Cannot join across a table, page break or protected paragraph")?;
                    if p.text.len() + next.text.len() > 65536 {
                        return Err("Joined paragraph exceeds 64 KiB".into());
                    }
                    let next = next.clone();
                    let Block::Para(first) = Arc::make_mut(&mut doc.body[index]) else { unreachable!() };
                    first.append(next);
                    doc.body.remove(index + 1);
                }
                "duplicate_paragraph" if p.section.is_none() && p.text.len() <= 65536 => {
                    let mut copy = p.clone();
                    copy.touch();
                    doc.body.insert(index + 1, Arc::new(Block::Para(copy)));
                }
                "paragraph_up" | "paragraph_down" if p.section.is_none() => {
                    let other = if action == "paragraph_up" {
                        index.checked_sub(1).ok_or("Already first")?
                    } else { index + 1 };
                    if !doc.body.get(other).and_then(|b| b.as_para())
                        .is_some_and(|neighbor| editable(neighbor) && neighbor.section.is_none()) {
                        return Err("Cannot move across a section, table or protected paragraph".into());
                    }
                    doc.body.swap(index, other);
                }
                _ => return Err("Unsupported paragraph operation".into()),
            }
            return wordcraft_docx::write(&doc).map_err(|e| e.to_string());
        }
        let list = j.get("list").map(|kind| list_reference(&mut doc, index, kind)).transpose()?;
        let Block::Para(p) = Arc::make_mut(&mut doc.body[index]) else {
            return Err("Selected block is not a paragraph".into());
        };
        if let Some(list) = list {
            p.props.numbering = Some(list);
        }
        patch(p,&j)?;
        wordcraft_docx::write(&doc).map_err(|e|e.to_string())
    })
}

fn count_table_lists(doc: &Document, table: &wordcraft_doc::Table, counters: &mut Counters, depth: u8) {
    if depth >= 32 {
        return;
    }
    for block in table.rows.iter().flat_map(|row| &row.cells).flat_map(|cell| &cell.blocks) {
        match block.as_ref() {
            Block::Para(p) => {
                if let Some(reference) = numbering(doc, p) {
                    counters.next_label(&doc.numbering, reference.num, reference.level);
                }
            }
            Block::Table(child) => count_table_lists(doc, child, counters, depth + 1),
        }
    }
}

fn char_preview(props: &CharProps) -> J {
    let mut style = json!({
        "bold": props.bold, "italic": props.italic, "size": props.size,
        "underline": props.underline.is_some_and(|v| v != Underline::None),
        "color": match props.color { Some(TextColor::Rgb(rgb)) => Some(format!("#{}", rgb.hex())), _ => None },
    });
    if let Some(url) = &props.link {
        style["link"] = json!(url);
    }
    if props.strike == Some(true) || props.double_strike == Some(true) {
        style["strike"] = J::Bool(true);
    }
    if let Some(rgb) = props.highlight.and_then(Highlight::rgb) {
        style["highlight"] = json!(format!("#{}", rgb.hex()));
    }
    style
}

pub fn preview(doc:&Document)->Vec<J>{
    let mut styles = HashMap::new();
    let mut counters = Counters::default();
    let writable = !doc.settings.track_changes && doc.settings.protection.is_none() && !doc.settings.protect_formatting;
    let mut remaining = 4096;
    doc.body.iter().enumerate().filter_map(|(index,b)|{
        let p = match b.as_ref() {
            Block::Para(p) => p,
            Block::Table(table) => {
                if !doc.numbering.nums.is_empty() {
                    count_table_lists(doc, table, &mut counters, 0);
                }
                return Some(tables::preview(table, index, writable, &mut remaining));
            }
        };
        let mut off=0usize;
        let mut objects = p.objects.iter();
        let runs:Vec<J>=p.runs.iter().map(|r|{let start=off;off=off.saturating_add(r.len).min(p.text.len());
            let mut run = char_preview(&r.props);
            if r.props.ins.is_some() { run["inserted"]=J::Bool(true); }
            if r.props.del.is_some() { run["deleted"]=J::Bool(true); }
            let raw = p.text.get(start..off).unwrap_or("");
            run["text"] = if raw.contains(wordcraft_doc::para::OBJ) {
                let mut parts = raw.split(wordcraft_doc::para::OBJ);
                let mut shown = parts.next().unwrap_or_default().to_owned();
                for tail in parts {
                    match objects.next() {
                        Some(wordcraft_doc::InlineObject::NoteRef { .. }) => shown.push('⁎'),
                        Some(object) => shown.push_str(object.plain_text()),
                        None => {}
                    }
                    shown.push_str(tail);
                }
                J::String(shown)
            } else {
                json!(raw)
            };
            run
        }).collect();
        let editable = writable && editable(p);
        // Direct outline level 9 suppresses an inherited heading. Resolve each
        // style chain once, including localized/custom styles and defaults.
        let (inherited_outline, inherited_number, inherited_break, inherited_before, inherited_after) = if p.props.outline_level.is_none()
            || p.props.numbering.is_none() || p.props.page_break_before.is_none()
            || p.props.space_before.is_none() || p.props.space_after.is_none()
        {
            let style=p.props.style.as_deref().unwrap_or("Normal");
            *styles.entry(style).or_insert_with(|| {
                let props = doc.styles.para_style_props(style).0;
                (
                    props.outline_level,
                    props.numbering,
                    props.page_break_before,
                    props.space_before,
                    props.space_after,
                )
            })
        } else {
            (None, None, None, None, None)
        };
        let outline = p.props.outline_level.or(inherited_outline).filter(|level| *level < 9);
        let marker = p.props.numbering.or(inherited_number)
            .filter(|reference| reference.num != 0)
            .and_then(|reference| counters.next_label(&doc.numbering, reference.num, reference.level))
            .map(|(label, _)| label);
        let text = if p.text.contains(wordcraft_doc::para::OBJ) {
            Cow::Owned(p.plain_text())
        } else {
            Cow::Borrowed(p.text.as_str())
        };
        let mut block=json!({"block":index,"sectionEnd":p.section.is_some(),"outlineLevel":outline,"text":text,"editable":editable,"runs":runs,
            "align":p.props.align.unwrap_or(Align::Left),"indentLeft":p.props.indent_left.unwrap_or(0.0),
            "indentFirst":p.props.indent_first.unwrap_or(0.0),
            "spaceBefore":p.props.space_before.or(inherited_before).unwrap_or(0.0),
            "spaceAfter":p.props.space_after.or(inherited_after).unwrap_or(9.0),
            "lineSpacing":match p.props.line_spacing {Some(LineSpacing::Multiple(v))=>Some(v),_=>None}});
        revisions::describe(doc,p,&mut block);
        if p.props.page_break_before.or(inherited_break) == Some(true) {
            block["pageBreakBefore"] = J::Bool(true);
        }
        if let Some(marker) = marker.filter(|label| !label.is_empty()) {
            block["listMarker"] = json!(marker);
        }
        if p.text.is_empty() {
            block["emptyStyle"] = char_preview(&p.mark);
        }
        Some(block)
    }).collect()
}

#[cfg(test)]
mod tests{
 use super::*;

 #[test]
 fn comments_in_plain_exports_require_explicit_selection() {
     let raw = crate::office_import::convert(b"Project", "docx", "txt").unwrap();
     let data = edit(&raw, json!({"action":"add_comment","block":0,"start":0,"end":7,"text":"Check totals"})).unwrap();
     for ext in ["txt", "md", "html"] {
         let mut req = json!({"kind":"word","format":ext});
         let plain = crate::office_export::export(&data, &req).unwrap();
         assert!(!std::str::from_utf8(&plain).unwrap().contains("Check totals"));
         req["comments"] = json!(true);
         let marked = crate::office_export::export(&data, &req).unwrap();
         assert!(std::str::from_utf8(&marked).unwrap().contains("Check totals"), "{ext}");
     }
 }

 fn bytes(r:AcResult)->Result<Vec<u8>,String>{let status=r.status;let v=if r.len==0{vec![]}else{unsafe{std::slice::from_raw_parts(r.ptr,r.len).to_vec()}};super::super::ac_result_free(r);if status==0{Ok(v)}else{Err(String::from_utf8_lossy(&v).into())}}
 pub(super) fn edit(input:&[u8],request:J)->Result<Vec<u8>,String>{let request=request.to_string();bytes(ac_docx_edit(input.as_ptr(),input.len(),request.as_ptr(),request.len()))}
 #[test]
 fn docx_citation_and_reused_source_survive_reopening() {
     let mut doc = Document::new();
     doc.body = ["A😀B","Second"].map(|s|Arc::new(Block::Para(Paragraph::with_text(s,CharProps::default())))).into();
     let raw = wordcraft_docx::write(&doc).unwrap();
     let mut add = json!({"action":"cite","block":0,"end":2,"title":"Книга","author":"Автор","year":"2026"});
     assert!(edit(&raw,add.clone()).is_err());
     add["end"]=json!(3);
     let saved = edit(&raw,add).unwrap();
     let reopened = wordcraft_docx::read(&saved).unwrap();
     assert_eq!(references::summary(&reopened)["sources"][0]["title"],"Книга");
     assert_eq!(reopened.body[0].as_para().unwrap().plain_text(),"A😀(Автор, 2026)B");
     assert!(edit(&saved,json!({"action":"cite","block":1,"tag":"missing"})).is_err());
     let tag = &reopened.sources[0].tag;
     let reused = edit(&saved,json!({"action":"cite","block":1,"tag":tag})).unwrap();
     let doc = wordcraft_docx::read(&reused).unwrap();
     assert_eq!(doc.sources.len(),1);
     assert!(matches!(&doc.body[1].as_para().unwrap().objects[0],wordcraft_doc::InlineObject::Field{instr,..} if instr.trim()==format!("CITATION {tag}")));
 }

 #[test]
 fn docx_notes_threads_and_toc_survive_reopening() {
     let mut doc = Document::new();
     let mut heading = Paragraph::with_text("Глава", CharProps::default());
     heading.props.outline_level = Some(0);
     doc.body = vec![Arc::new(Block::Para(heading))];
     for line in ["Text 😀!", "Notes"] {
         doc.body.push(Arc::new(Block::Para(Paragraph::with_text(line, CharProps::default()))));
     }
     let raw = wordcraft_docx::write(&doc).unwrap();
     assert!(edit(&raw, json!({"action":"add_comment","block":1,"start":6,"text":"split"})).is_err());
     let note = edit(&raw, json!({"action":"footnote","block":2,"end":2,"text":"Источник"})).unwrap();
     let comment = edit(&note, json!({"action":"add_comment","block":1,"start":5,"end":7,"text":"Edit?"})).unwrap();
     let first = references::summary(&wordcraft_docx::read(&comment).unwrap());
     let id = first["comments"][0]["id"].as_u64().unwrap();
     let reply = edit(&comment, json!({"action":"reply_comment","id":id,"text":"Да"})).unwrap();
     let closed = edit(&reply, json!({"action":"resolve_comment","id":id,"resolved":true})).unwrap();
     let toc = json!({"action":"insert_toc","text":"Оглавление"});
     let saved = edit(&closed,toc.clone()).unwrap();
     let reopened = wordcraft_docx::read(&saved).unwrap();
     let review = references::summary(&reopened);
     assert_eq!(review["comments"][0]["text"],"Edit?");
     assert_eq!(review["comments"][0]["resolved"],true);
     assert_eq!(review["comments"][1]["parent"],review["comments"][0]["id"]);
     assert_eq!(review["comments"][1]["text"],"Да");
     assert_eq!(review["footnotes"][0]["text"],"Источник");
     assert_eq!(review["hasToc"],true);
     let view = preview(&reopened);
     assert_eq!(view[1]["text"],"Глава");
     assert_eq!(view[review["comments"][0]["block"].as_u64().unwrap() as usize]["text"],"Text 😀!");
     assert!(edit(&saved,toc).is_err());
     assert_eq!(review["canUpdateToc"],true,"{:?}",reopened.body[0]);
     let mut modified=reopened;
     modified.body.push(Arc::new(Block::Para(Paragraph::with_text("Next",CharProps::default()).styled("Heading2"))));
     let updated=edit(&wordcraft_docx::write(&modified).unwrap(), json!({"action":"update_toc"})).unwrap();
     let again=wordcraft_docx::read(&updated).unwrap();
     assert_eq!(preview(&again)[2]["text"],"Next");
     assert_eq!(references::summary(&again)["comments"][0]["text"],"Edit?");
     assert_eq!(references::summary(&again)["canUpdateToc"],true);

 }
 #[test]
 fn image_paragraph_survives_reopen_and_keeps_adjacent_text() {
     let mut doc = Document::new();
     doc.body = ["A","B"].iter().map(|s| Arc::new(Block::Para(
         Paragraph::with_text(s, CharProps::default())))).collect();
     let original = wordcraft_docx::write(&doc).unwrap();
     let mut request = crate::pictures::sample();
     request["block"] = json!(0);
     let saved = edit(&original,request.clone()).unwrap();
     let reopened = wordcraft_docx::read(&saved).unwrap();
     let mut view = preview(&reopened);
     let media = pictures::attach(&reopened, &mut view);
     assert_eq!(view[0]["text"], "A");
     assert_eq!(view[2]["text"], "B");
     assert_eq!(media[view[1]["picture"]["key"].as_str().unwrap()],request["png"]);
     request["png"] = json!("broken");
     assert!(edit(&original,request).is_err());
 }
 #[test]
 fn page_settings_survive_reopening_in_all_sections() {
     let mut doc = Document::new();
     let mut first = Paragraph::with_text("First", CharProps::default());
     first.section = Some(Box::default());
     doc.body = vec![Arc::new(Block::Para(first)),
         Arc::new(Block::Para(Paragraph::with_text("Second", CharProps::default())))];
     let mut bytes = wordcraft_docx::write(&doc).unwrap();
     for (option, value) in [("orientation", json!(true)), ("size", json!("A5")),
                             ("columns", json!(2)), ("margin", json!(15))] {
         bytes = edit(&bytes, json!({"action":"page_setup","option":option,"value":value})).unwrap();
     }
     let reopened = wordcraft_docx::read(&bytes).unwrap();
     for section in [&reopened.last_section, reopened.body[0].as_para().unwrap().section.as_deref().unwrap()] {
         assert!(section.landscape);
         assert!((section.page_h - 419.55).abs() < 0.1);
         assert!((section.margin_left - 42.52).abs() < 0.1);
         assert_eq!(section.columns.count, 2);
     }
     assert!(edit(&bytes,json!({"action":"page_setup","option":"columns","value":0})).is_err());
 }
 #[test]
 fn page_break_before_roundtrips_with_text_and_style_overrides() {
     let mut doc = Document::new();
     let styles = &mut Arc::make_mut(&mut doc.styles).styles;
     let mut parent = wordcraft_doc::styles::Style { id: "PageStart".into(), ..Default::default() };
     parent.para.page_break_before = Some(true);
     styles.push(parent);
     styles.push(wordcraft_doc::styles::Style {
         id: "Chapter".into(), based_on: Some("PageStart".into()), ..Default::default()
     });
     doc.body = [
         Paragraph::with_text("First", CharProps::default()),
         Paragraph::with_text("Second", CharProps::default()),
         Paragraph::with_text("Chapter", CharProps::default()).styled("Chapter"),
     ].into_iter().map(|paragraph| Arc::new(Block::Para(paragraph))).collect();

     let original = wordcraft_docx::write(&doc).unwrap();
     let added = edit(&original, json!({"action":"paragraph","block":1,"text":"Новый абзац 😀","pageBreakBefore":true})).unwrap();
     let reopened = wordcraft_docx::read(&added).unwrap();
     assert_eq!(reopened.body[1].as_para().unwrap().props.page_break_before, Some(true));
     let view = preview(&reopened);
     assert!(view[0].get("pageBreakBefore").is_none());
     assert_eq!(view[1]["text"], "Новый абзац 😀");
     assert_eq!(view[1]["pageBreakBefore"], true);
     assert_eq!(view[2]["pageBreakBefore"], true);

     let inserted = edit(&added, json!({"action":"insert_paragraph","block":2,"before":false})).unwrap();
     let view = preview(&wordcraft_docx::read(&inserted).unwrap());
     assert_eq!(view[2]["pageBreakBefore"], true);
     assert_eq!(view[3]["text"], "");
     assert!(view[3].get("pageBreakBefore").is_none());

     let removed = edit(&added, json!({"action":"paragraph","block":2,"pageBreakBefore":false})).unwrap();
     let reopened = wordcraft_docx::read(&removed).unwrap();
     assert_eq!(reopened.body[2].as_para().unwrap().props.page_break_before, Some(false));
     let view = preview(&reopened);
     assert_eq!(view[1]["pageBreakBefore"], true);
     assert!(view[2].get("pageBreakBefore").is_none());
     assert!(edit(&added, json!({"action":"paragraph","block":1,"pageBreakBefore":"false"})).is_err());
 }
 #[test]
 fn web_links_roundtrip_at_utf16_boundaries_without_losing_style() {
     let mut doc = Document::new();
     let p = Paragraph::with_text("😀 Тест!", CharProps { bold: Some(true), ..Default::default() });
     doc.body = vec![Arc::new(Block::Para(p))];
     let original = wordcraft_docx::write(&doc).unwrap();
     let set = |url: J| json!({"action":"paragraph","block":0,"start":3,"end":7,"char":{"link":url}});
     let url = "https://example.org/info?a=1&b=2";
     let linked = edit(&original, set(json!(url))).unwrap();
     let reopened = wordcraft_docx::read(&linked).unwrap();
     let p = reopened.body[0].as_para().unwrap();
     let at = "😀 ".len();
     assert_eq!(p.props_of_char(at).link.as_deref(), Some(url));
     assert!(p.props_of_char(0).link.is_none());
     assert!(p.props_of_char(p.text.len()-1).link.is_none());
     assert!(preview(&reopened)[0]["runs"].as_array().unwrap().iter().any(|r| r["link"] == url));
     let removed = wordcraft_docx::read(&edit(&linked, set(J::Null)).unwrap()).unwrap();
     let p = removed.body[0].as_para().unwrap();
     assert_eq!(p.text, "😀 Тест!");
     assert_eq!(p.props_of_char(at).bold, Some(true));
     assert!(p.props_of_char(at).link.is_none());
     for bad in ["", "file:///tmp/secret", "https://", "https://bad address", "javascript:x"] {
         assert!(edit(&original, set(json!(bad))).is_err());
     }
     let mut empty = set(json!(url));
     empty["end"] = json!(3);
     assert!(edit(&original, empty).is_err());
 }
 #[test]
 fn split_and_join_preserve_unicode_runs_and_explicit_breaks() {
     let mut doc = Document::new();
     let mut p = Paragraph::with_text("До😀", CharProps::default());
     p.props.page_break_before = Some(true);
     p.insert_text(p.text.len(), "после", &CharProps { bold: Some(true), ..Default::default() }).unwrap();
     doc.body = vec![Arc::new(Block::Para(p))];
     let data = wordcraft_docx::write(&doc).unwrap();
     for cut in [0, 3, 9, 99] {
         assert!(edit(&data, json!({"block":0,"action":"split_paragraph","start":cut})).is_err());
     }
     let cut = edit(&data, json!({"block":0,"action":"split_paragraph","start":4})).unwrap();
     let view = preview(&wordcraft_docx::read(&cut).unwrap());
     assert_eq!(view[0]["text"], "До😀");
     assert_eq!(view[1]["text"], "после");
     assert_eq!(view[0]["pageBreakBefore"], true);
     assert!(view[1].get("pageBreakBefore").is_none());
     let join = json!({"action":"join_next","block":0});
     let protected = edit(&cut, json!({"action":"paragraph","block":1,"pageBreakBefore":true})).unwrap();
     assert!(edit(&protected, join.clone()).is_err());
     let restored = edit(&cut, join.clone()).unwrap();
     let doc = wordcraft_docx::read(&restored).unwrap();
     assert_eq!(doc.body.len(), 1);
     let paragraph = doc.body[0].as_para().unwrap();
     assert_eq!(paragraph.text, "До😀после");
     assert_eq!(paragraph.props_of_char("До😀".len()).bold, Some(true));
     assert!(edit(&restored, join).is_err());
 }
 #[test]
 fn paragraph_spacing_inherits_and_survives_docx_export() {
     let mut doc = Document::new();
     let mut style = wordcraft_doc::styles::Style {
         id: "Spaced".into(),
         ..Default::default()
     };
     style.para.space_before = Some(12.0);
     style.para.space_after = Some(6.0);
     style.para.space_before_auto = Some(true);
     Arc::make_mut(&mut doc.styles).styles.push(style);
     let paragraph = Paragraph::with_text("Абзац", CharProps::default()).styled("Spaced");
     doc.body = vec![Arc::new(Block::Para(paragraph))];
     let original = wordcraft_docx::write(&doc).unwrap();
     let initial = preview(&wordcraft_docx::read(&original).unwrap());
     assert_eq!(initial[0]["spaceBefore"], 12.0);
     assert_eq!(initial[0]["spaceAfter"], 6.0);

     let saved = edit(&original, json!({
         "action": "paragraph", "block": 0, "spaceBefore": 0, "spaceAfter": 18,
     })).unwrap();
     let reopened = wordcraft_docx::read(&saved).unwrap();
     let view = preview(&reopened);
     assert_eq!(view[0]["spaceBefore"], 0.0);
     assert_eq!(view[0]["spaceAfter"], 18.0);
     assert_eq!(reopened.body[0].as_para().unwrap().props.space_before_auto, Some(false));
     assert!(edit(&saved, json!({"action":"paragraph", "block":0, "spaceBefore":-1})).is_err());
 }
 #[test]
 fn list_markers_survive_reopening_and_do_not_change_paragraph_text() {
     let mut doc = Document::new();
     doc.body = ["Первый 😀", "Второй", "Отдельно"]
         .into_iter().map(|text| Arc::new(Block::Para(Paragraph::with_text(text, CharProps::default()))))
         .collect();
     let mut saved = wordcraft_docx::write(&doc).unwrap();
     for (block, list) in [(0, "numbered"), (1, "numbered"), (2, "bullet")] {
         saved = edit(&saved, json!({"action":"paragraph","block":block,"list":list})).unwrap();
     }
     let doc = wordcraft_docx::read(&saved).unwrap();
     let blocks = preview(&doc);
     assert_eq!(blocks[0]["text"], "Первый 😀");
     assert_eq!(blocks[0]["listMarker"], "1.");
     assert_eq!(blocks[1]["listMarker"], "2.");
     assert_eq!(blocks[2]["listMarker"], "•");
     assert_eq!(doc.numbering.nums.len(), 2);
     let without = edit(&saved, json!({"action":"paragraph","block":0,"list":"none"})).unwrap();
     let doc = wordcraft_docx::read(&without).unwrap();
     let blocks = preview(&doc);
     assert!(blocks[0].get("listMarker").is_none());
     assert_eq!(blocks[1]["listMarker"], "1.");
     assert!(edit(&saved, json!({"action":"paragraph","block":0,"list":"other"})).is_err());
 }
 #[test]
 fn reorganize_paragraphs_preserves_styles_and_section_boundaries() {
     let mut doc = Document::new();
     let mut last = Paragraph::with_text("End", CharProps::default());
     last.section = Some(Default::default());
     doc.body = vec![
         Arc::new(Block::Para(Paragraph::with_text("A", CharProps::default()))),
         Arc::new(Block::Para(Paragraph::with_text("Пример 😀", CharProps { bold: Some(true), ..Default::default() }))),
         Arc::new(Block::Para(last)),
         Arc::new(Block::Para(Paragraph::new())),
     ];
     let raw = wordcraft_docx::write(&doc).unwrap();
     let copied = edit(&raw, json!({"action":"duplicate_paragraph","block":1})).unwrap();
     let moved = edit(&copied, json!({"action":"paragraph_up","block":1})).unwrap();
     let opened = wordcraft_docx::read(&moved).unwrap();
     assert_eq!(opened.body.len(), 5);
     assert_eq!(opened.body[0], opened.body[2]);
     let first = opened.body[0].as_para().unwrap();
     assert_eq!(first.text, "Пример 😀");
     assert_eq!(first.runs[0].props.bold, Some(true));
     let restored = edit(&moved, json!({"action":"paragraph_down","block":0})).unwrap();
     assert_eq!(wordcraft_docx::read(&restored).unwrap().body, wordcraft_docx::read(&copied).unwrap().body);
     for (action, block) in [("paragraph_up", 0), ("paragraph_down", 1), ("duplicate_paragraph", 2), ("paragraph_down", 3)] {
         assert!(edit(&raw, json!({"action":action,"block":block})).is_err());
     }
 }
 #[test]fn inserts_blank_paragraphs_without_copying_sections_or_changing_neighbors(){
  let mut doc=wordcraft_doc::Document::new();
  let mut anchor=Paragraph::with_text("Styled 😀 anchor",CharProps{bold:Some(true),size:Some(18.0),..Default::default()});
  anchor.props.align=Some(Align::Center);anchor.props.indent_left=Some(24.0);anchor.section=Some(Default::default());
  doc.body=vec![Arc::new(Block::Para(Paragraph::with_text("Before",CharProps::default()))),Arc::new(Block::Para(anchor)),Arc::new(Block::Para(Paragraph::with_text("After",CharProps::default())))];
  let original=wordcraft_docx::write(&doc).unwrap();let source=wordcraft_docx::read(&original).unwrap();
  for before in [true,false] {
   let output=edit(&original,json!({"action":"insert_paragraph","block":1,"before":before})).unwrap();
   let reopened=wordcraft_docx::read(&output).unwrap();assert_eq!(reopened.body.len(),4);
   let inserted=if before {1}else{2};let Block::Para(p)=reopened.body[inserted].as_ref()else{panic!()};
   assert!(p.text.is_empty() && p.runs.is_empty() && p.objects.is_empty() && p.section.is_none());
   let Block::Para(a)=source.body[1].as_ref()else{panic!()};assert_eq!(p.props,a.props.formatting());assert_eq!(p.mark,a.mark.unlinked());
   assert_eq!(preview(&reopened)[inserted]["emptyStyle"]["bold"],json!(a.mark.bold));
   let remaining:Vec<_>=reopened.body.iter().enumerate().filter(|(i,_)|*i!=inserted).map(|(_,b)|b.clone()).collect();assert_eq!(remaining,source.body);
  }
 }
 #[test]fn insertion_rejects_invalid_requests_and_document_protection(){
  let original=bytes(super::super::ac_docx_create(b"Anchor".as_ptr(),6)).unwrap();
  for request in [json!({"action":"insert_paragraph","block":99,"before":true}),json!({"action":"insert_paragraph","block":0,"before":"true"}),json!({"action":"insert_paragraph","block":0}),json!({"action":"insert_paragraph","block":0,"before":true,"text":"hidden"})] {assert!(edit(&original,request).is_err());}
  for mode in 0..3 {
   let mut doc=wordcraft_docx::read(&original).unwrap();match mode {0=>doc.settings.protection=Some("readOnly".into()),1=>doc.settings.track_changes=true,_=>{doc.settings.protection=Some("none".into());doc.settings.protect_formatting=true}}
   let protected=wordcraft_docx::write(&doc).unwrap();
   let settings=wordcraft_docx::read(&protected).unwrap().settings;
   match mode {0=>assert!(settings.protection.is_some()),1=>assert!(settings.track_changes),_=>assert!(settings.protect_formatting)}
   assert!(edit(&protected,json!({"action":"insert_paragraph","block":0,"before":false})).is_err(),"protection mode {mode}");
  }
  let mut p=Paragraph::with_text("Revised",CharProps::default());p.runs[0].props.ins=Some(0);assert!(!editable(&p));
 }
 #[test]fn unicode_text_and_selected_format_roundtrip(){
  let t="Привет 😀 мир";let input=bytes(super::super::ac_docx_create(t.as_ptr(),t.len())).unwrap();
  let out=edit(&input,json!({"action":"paragraph","block":0,"text":"Привет 😀 мир!","start":0,"end":6,"char":{"bold":true,"size":18},"align":"justify","indentLeft":18,"lineSpacing":1.5})).unwrap();
  let doc=wordcraft_docx::read(&out).unwrap();let Block::Para(p)=doc.body[0].as_ref()else{panic!()};
  assert_eq!(p.text,"Привет 😀 мир!");assert_eq!(p.props.align,Some(Align::Justify));assert_eq!(p.props.indent_left,Some(18.0));
  assert_eq!(p.props_at(1).bold,Some(true));assert_ne!(p.props_of_char("Привет ".len()).bold,Some(true));
 }
 #[test]fn unaffected_runs_survive_replace(){
  let mut p=Paragraph::with_text("До ",CharProps{bold:Some(true),..Default::default()});
  p.insert_text(p.len(),"после",&CharProps{italic:Some(true),..Default::default()}).unwrap();
  replace_text(&mut p,"До слова после").unwrap();assert_eq!(p.props_at(1).bold,Some(true));assert_eq!(p.props_of_char(p.len()-1).italic,Some(true));
 }
 #[test]
 fn case_preserves_styles_unicode_and_surrounding_text() {
     let text = "😀Straße ёЖ!";
     let input = bytes(super::super::ac_docx_create(text.as_ptr(),text.len())).unwrap();
     let styled = edit(&input, json!({"action":"paragraph","block":0,"start":9,"end":11,"char":{"italic":true}})).unwrap();
     let upper = edit(&styled, json!({"action":"paragraph","block":0,"case":"upper","start":2,"end":10})).unwrap();
     let doc = wordcraft_docx::read(&upper).unwrap();
     let p = doc.body[0].as_para().unwrap();
     assert_eq!(p.text, "😀STRASSE ЁЖ!");
     assert_eq!(p.props_of_char("😀STRASSE ".len()).italic, Some(true));
     assert_ne!(p.props_of_char("😀STRAS".len()).italic, Some(true));
     for (mode, expected) in [("lower","😀straße ёж!"), ("toggle","😀sTRASSE Ёж!"), ("title","😀Straße Ёж!")] {
         let data = edit(&styled, json!({"action":"paragraph","block":0,"case":mode})).unwrap();
         assert_eq!(wordcraft_docx::read(&data).unwrap().body[0].as_para().unwrap().text, expected);
     }
     assert!(edit(&input,json!({"action":"paragraph","block":0,"case":"upper","start":1})).is_err());
     assert!(edit(&input,json!({"action":"paragraph","block":0,"case":"unknown"})).is_err());
 }
 #[test]
 fn clean_spaces_and_sentence_case_across_word_styles() {
     let text = "  пРИВЕТ   мИР!  «ёЖ»  ";
     let input = bytes(super::super::ac_docx_create(text.as_ptr(), text.len())).unwrap();
     let styled = edit(&input, json!({"action":"paragraph","block":0,"start":10,"end":14,"char":{"bold":true}})).unwrap();
     let clean = edit(&styled, json!({"action":"paragraph","block":0,"case":"spaces"})).unwrap();
     let out = edit(&clean, json!({"action":"paragraph","block":0,"case":"sentence"})).unwrap();
     let doc = wordcraft_docx::read(&out).unwrap();
     let p = doc.body[0].as_para().unwrap();
     assert_eq!(p.text, "Привет мир! «Ёж»");
     assert_eq!(p.props_of_char("Привет ".len()).bold, Some(true));
     assert_ne!(p.props_of_char(0).bold, Some(true));
     let part = edit(&input, json!({"action":"paragraph","block":0,"case":"spaces","start":8,"end":11})).unwrap();
     assert_eq!(wordcraft_docx::read(&part).unwrap().body[0].as_para().unwrap().text, "  пРИВЕТ мИР!  «ёЖ»  ");
 }
 #[test]fn invalid_selection_and_protected_file_fail(){
  let t="A😀B";let input=bytes(super::super::ac_docx_create(t.as_ptr(),t.len())).unwrap();
  assert!(edit(&input,json!({"action":"paragraph","block":0,"start":2,"end":3,"char":{"bold":true}})).is_err());
  assert!(edit(&input,json!({"action":"paragraph","block":999,"text":"x"})).is_err());
  let mut doc=wordcraft_docx::read(&input).unwrap();doc.settings.protection=Some("readOnly".into());let protected=wordcraft_docx::write(&doc).unwrap();
  assert!(edit(&protected,json!({"action":"paragraph","block":0,"text":"x"})).is_err());
 }

 #[test]fn find_replace_preserves_unicode_and_unaffected_runs(){
  let text="До cat / cat 😀";
  let input=bytes(super::super::ac_docx_create(text.as_ptr(),text.len())).unwrap();
  let bold=edit(&input,json!({"action":"paragraph","block":0,"start":0,"end":3,"char":{"bold":true}})).unwrap();
  let units=text.encode_utf16().count();
  let styled=edit(&bold,json!({"action":"paragraph","block":0,"start":units-2,"end":units,"char":{"italic":true}})).unwrap();
  let out=edit(&styled,json!({"action":"replace_all","find":"cat","replacement":"кот"})).unwrap();
  let doc=wordcraft_docx::read(&out).unwrap();let Block::Para(p)=doc.body[0].as_ref()else{panic!()};
  assert_eq!(p.text,"До кот / кот 😀");assert_eq!(p.props_at(1).bold,Some(true));
  assert_eq!(p.props_of_char(p.text.len()-4).italic,Some(true));
  let one=edit(&styled,json!({"action":"replace_one","block":0,"start":3,"end":6,"find":"cat","replacement":"X"})).unwrap();
  assert_eq!(preview(&wordcraft_docx::read(&one).unwrap())[0]["text"],"До X / cat 😀");
  assert_eq!(preview(&wordcraft_docx::read(&styled).unwrap())[0]["text"],text);
  assert!(edit(&styled,json!({"action":"replace_one","block":0,"start":3,"end":6,"find":"dog","replacement":"X"})).is_err());
 }
 #[test]fn whole_words_apply_to_both_single_and_bulk_replacements() {
  let text="акт контракт акт2";
  let raw=bytes(super::super::ac_docx_create(text.as_ptr(),text.len())).unwrap();
  let out=edit(&raw,json!({"action":"replace_all","find":"акт","replacement":"отчёт","wholeWords":true})).unwrap();
  assert_eq!(preview(&wordcraft_docx::read(&out).unwrap())[0]["text"],"отчёт контракт акт2");
  assert!(edit(&raw,json!({"action":"replace_one","block":0,"start":9,"end":12,
      "find":"акт","replacement":"x","wholeWords":true})).is_err());
 }
 #[test]fn replacement_limits_and_document_protection_are_atomic(){
  let text="a".repeat(10001);let original=bytes(super::super::ac_docx_create(text.as_ptr(),text.len())).unwrap();
  for request in [json!({"action":"replace_all","find":"a","replacement":"b"}),json!({"action":"replace_all","find":"","replacement":"b"})] {
   assert!(edit(&original,request).is_err());
  }
  let mut doc=wordcraft_docx::read(&original).unwrap();doc.settings.protection=Some("readOnly".into());
  let protected=wordcraft_docx::write(&doc).unwrap();
  assert!(edit(&protected,json!({"action":"replace_all","find":"a","replacement":"b"})).is_err());
  assert_eq!(preview(&wordcraft_docx::read(&original).unwrap())[0]["text"],text);
 }

 #[test]fn heading_levels_follow_custom_style_chains_and_body_override() {
  let mut doc=wordcraft_doc::Document::new();doc.body.clear();
  Arc::make_mut(&mut doc.styles).styles.push(wordcraft_doc::styles::Style {
   id:"LocalHeading".into(),based_on:Some("Heading2".into()),..Default::default()
  });
  for (text,style,level) in [("Inherited","LocalHeading",None),("Body override","Heading1",Some(9)),
   ("Direct","Normal",Some(2)),("Bold is not a heading","Normal",None)] {
   let mut p=Paragraph::with_text(text,CharProps::default()).styled(style);
   p.props.outline_level=level;
   doc.body.push(Arc::new(Block::Para(p)));
  }
  let serialized=wordcraft_docx::write(&doc).unwrap();
  let view=preview(&wordcraft_docx::read(&serialized).unwrap());
  assert_eq!(view[0]["outlineLevel"],1);
  assert!(view[1]["outlineLevel"].is_null());
  assert_eq!(view[2]["outlineLevel"],2);
  assert!(view[3]["outlineLevel"].is_null());
 }
 #[test]
 fn clear_formatting_is_limited_to_the_selected_run_and_preserves_paragraph() {
    let text = "А😀Б";
    let original = bytes(super::super::ac_docx_create(text.as_ptr(), text.len())).unwrap();
    let styled = edit(&original, json!({"action":"paragraph","block":0,"indentLeft":24,
        "char":{"bold":true,"strike":true,"highlight":"yellow","size":22}})).unwrap();
    let cleared = edit(&styled, json!({"action":"paragraph","block":0,"start":1,"end":3,
        "char":{"clear":true}})).unwrap();
    let view = preview(&wordcraft_docx::read(&cleared).unwrap());
    assert_eq!(view[0]["indentLeft"], 24.0);
    let runs = view[0]["runs"].as_array().unwrap();
    assert_eq!(runs[1]["text"], "😀");
    assert!(runs[1]["bold"] != true && runs[1]["strike"].is_null());
    assert!(runs[1]["highlight"].is_null() && runs[1]["size"] != 22.0);
    assert_eq!(runs[0]["bold"], true);
    assert_eq!(runs[2]["highlight"], "#FFFF00");
 }

 #[test]
 fn marker_and_strike_reopen_and_clear_without_removing_underline() {
    let text = "До 😀 после";
    let original = bytes(super::super::ac_docx_create(text.as_ptr(), text.len())).unwrap();
    let patch = |style: J| json!({"action":"paragraph","block":0,"start":3,"end":5,"char":style});
    let out = edit(&original, patch(json!({"underline":true,"strike":true,"highlight":"yellow"}))).unwrap();
    let view = preview(&wordcraft_docx::read(&out).unwrap());
    let runs = view[0]["runs"].as_array().unwrap();
    assert_eq!(runs[1]["text"], "😀");
    assert_eq!(runs[1]["strike"], true);
    assert_eq!(runs[1]["highlight"], "#FFFF00");
    assert!(runs[0]["highlight"].is_null() && runs[2]["strike"].is_null());
    let clear = edit(&out, patch(json!({"strike":false,"highlight":"none"}))).unwrap();
    let view = preview(&wordcraft_docx::read(&clear).unwrap());
    let run = &view[0]["runs"][1];
    assert_eq!(run["underline"], true);
    assert!(run["highlight"].is_null() && run["strike"].is_null());
    assert!(edit(&original, patch(json!({"highlight":"invalid"}))).is_err());
 }
 #[test]fn selected_color_indent_and_line_spacing_reopen_and_preview_consistently(){
  let text="До 😀 после";let original=bytes(super::super::ac_docx_create(text.as_ptr(),text.len())).unwrap();
  let out=edit(&original,json!({"action":"paragraph","block":0,"start":3,"end":5,"char":{"color":"#3565CA"},"indentLeft":24,"lineSpacing":2.0})).unwrap();
  let view=preview(&wordcraft_docx::read(&out).unwrap());
  assert_eq!(view[0]["indentLeft"],24.0);assert_eq!(view[0]["lineSpacing"],2.0);
  assert!(view[0]["runs"].as_array().unwrap().iter().any(|r|r["text"]=="😀" && r["color"]=="#3565CA"));
  let cleared=edit(&out,json!({"action":"paragraph","block":0,"start":3,"end":5,"char":{"color":null}})).unwrap();
  let view=preview(&wordcraft_docx::read(&cleared).unwrap());
  assert!(view[0]["runs"].as_array().unwrap().iter().all(|r|r["color"].is_null()));
 }
}
