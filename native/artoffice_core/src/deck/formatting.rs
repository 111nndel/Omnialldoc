//! Text range or block-wide formatting. Only explicit changes are written to the model.
//! Inherited theme colours, links and mixed runs survive unrelated edits.
use super::{J, Shape, TextBody, json, read_fill};
use deckcraft_model::{
    edit,
    resolve::{self, Ctx},
    text::{Align, RunKind, RunProps},
};

pub(super) fn editable(shape: &Shape) -> bool {
    !shape.locked
        && shape.text.as_ref().is_some_and(|body| {
            body.paragraphs.iter().all(|p| {
                p.runs
                    .iter()
                    .all(|r| matches!(r.kind, RunKind::Text | RunKind::Break))
            })
        })
}

// Flutter offsets count UTF-16 units. DeckCraft counts characters inside
// each paragraph, with a single newline between adjacent paragraphs.
fn position(body: &TextBody, mut units: u64) -> Result<(usize, usize), String> {
    for (index, p) in body.paragraphs.iter().enumerate() {
        let text = p.text();
        let count = text.encode_utf16().count() as u64;
        if units <= count {
            let at = crate::word_edit::offset(&text, units)?;
            return Ok((index, text[..at].chars().count()));
        }
        units -= count + 1;
    }
    Err("Selection outside text".into())
}

pub(super) fn apply(body: &mut TextBody, request: &J) -> Result<(), String> {
    let Some(patch) = request.get("format") else {
        return Ok(());
    };
    let patch = patch.as_object().ok_or("Invalid text formatting")?;
    if patch.is_empty()
        || patch.keys().any(|k| {
            !matches!(
                k.as_str(),
                "bold" | "italic" | "underline" | "size" | "color" | "align"
            )
        })
    {
        return Err("Invalid text formatting".into());
    }
    let switch = |key| {
        patch
            .get(key)
            .map(|v| v.as_bool().ok_or("Invalid text flag"))
            .transpose()
    };
    let bold = switch("bold")?;
    let italic = switch("italic")?;
    let underline = switch("underline")?;
    let size = patch
        .get("size")
        .map(|v| {
            v.as_f64()
                .filter(|s| (6.0..=144.0).contains(s))
                .ok_or("Invalid font size")
        })
        .transpose()?;
    let fill = patch.get("color").map(read_fill).transpose()?;
    let alignment = patch
        .get("align")
        .map(|v| match v.as_str() {
            Some("left") => Ok(Align::Left),
            Some("right") => Ok(Align::Right),
            Some("center") => Ok(Align::Center),
            Some("justify") => Ok(Align::Justify),
            _ => Err("Invalid paragraph alignment"),
        })
        .transpose()?;

    let selected = if let Some(range) = request.get("selection") {
        let [a, b]: [u64; 2] =
            serde_json::from_value(range.clone()).map_err(|_| "Invalid text selection")?;
        if a >= b {
            return Err("Invalid text selection".into());
        }
        Some((position(body, a)?, position(body, b)?))
    } else {
        None
    };
    let set = |r: &mut RunProps| {
        if let Some(b) = bold {
            r.bold = Some(b);
        }
        if let Some(i) = italic {
            r.italic = Some(i);
        }
        if let Some(u) = underline {
            r.underline = Some(if u { "sng" } else { "none" }.into());
        }
        if size.is_some() {
            r.size = size;
        }
        if let Some(f) = &fill {
            r.fill = Some(f.clone());
        }
    };
    if bold.is_some() || italic.is_some() || underline.is_some() || size.is_some() || fill.is_some()
    {
        if let Some((a, b)) = selected {
            edit::format(body, a, b, &set);
        } else {
            edit::format_all(body, &set);
        }
    }
    if alignment.is_some() {
        for (i, p) in body.paragraphs.iter_mut().enumerate() {
            if selected.is_none_or(|(a, b)| i >= a.0 && (i < b.0 || i == b.0 && b.1 > 0)) {
                p.props.align = alignment;
            }
        }
    }
    Ok(())
}

// Resolve defaults for display only. Expose a control as active only when
// the whole object agrees. Avoid duplicating the text in the preview.
pub(super) fn preview(ctx: Option<&Ctx<'_>>, shape: &Shape, budget: &mut usize) -> J {
    let (Some(ctx), Some(body)) = (ctx, &shape.text) else {
        return J::Null;
    };
    let count = body
        .paragraphs
        .iter()
        .map(|p| p.runs.len().max(1))
        .sum::<usize>();
    if count == 0 || count > 512 || count > *budget {
        return J::Null;
    }
    *budget -= count;
    let mut shared: Option<J> = None;
    let mut runs = Vec::new();
    let mut end = 0;
    for (i, p) in body.paragraphs.iter().enumerate() {
        let align = resolve::para(ctx, shape, p).align.unwrap_or(Align::Left);
        if i > 0 {
            end += 1;
        }
        for r in p
            .runs
            .iter()
            .map(Some)
            .chain(p.runs.is_empty().then_some(None))
        {
            let raw = r.map(|r| &r.props).unwrap_or(&p.end_props);
            let resolved = resolve::run(ctx, shape, p, raw);
            let color = resolve::text_color(ctx, &resolved);
            let style = json!({
                "align":align, "bold":resolved.bold.unwrap_or(false),
                "italic":resolved.italic.unwrap_or(false),
                "underline":resolved.underline.as_deref().is_some_and(|s|s!="none"),
                "size":resolved.size.unwrap_or(18.0),
                "color":format!("#{}", color.hex()),
            });
            if let Some(J::Object(props)) = &mut shared {
                props.retain(|key, value| style[key] == *value);
            } else {
                shared = Some(style.clone());
            }
            if let Some(run) = r {
                end += run.content().encode_utf16().count();
            }
            runs.push(json!([end, style]));
        }
    }
    let mut style = shared.unwrap_or(J::Null);
    if style.as_object().is_some_and(|m| m.len() < 6) {
        style["runs"] = J::Array(runs);
    }
    style
}

// DeckCraft deliberately inserts plain text when none of the old text remains.
// For the slide editor, carry the initial typography and paragraph layout over
// a full replacement. Do not assign a discarded hyperlink to unrelated text.
pub(super) fn replace(body: &mut TextBody, text: &str) {
    let old = body.text();
    if old == text {
        return;
    }
    if !old.is_empty()
        && (old.chars().next() == text.chars().next() || old.chars().last() == text.chars().last())
    {
        edit::replace_text(body, text);
        return;
    }
    let mut props = edit::props_at(body, (0, 0));
    props.link = None;
    props.hover = None;
    let end = edit::end(body);
    edit::delete(body, (0, 0), end);
    if let Some(p) = body.paragraphs.first_mut() {
        p.end_props = props.clone();
        p.def_props.link = None;
        p.def_props.hover = None;
    }
    if !text.is_empty() {
        edit::insert(body, (0, 0), text, Some(props));
    }
}

#[cfg(test)]
mod tests {
    use super::super::{
        Presentation, ShapeId, ac_pptx_create, ac_pptx_inspect, add_text, load, save,
        tests::{bytes, edit as update},
    };
    use super::*;
    use deckcraft_model::text::Run;
    use std::sync::Arc;

    fn shape(data: &[u8], slide: usize) -> J {
        let v: J =
            serde_json::from_slice(&bytes(ac_pptx_inspect(data.as_ptr(), data.len()))).unwrap();
        v["slides"][slide]["shapes"]
            .as_array()
            .unwrap()
            .last()
            .unwrap()
            .clone()
    }

    #[test]
    fn selected_runs_span_paragraphs_and_keep_neighbours() {
        let original = bytes(ac_pptx_create(std::ptr::null(), 0));
        let text = "a😀b\ncd";
        let result = update(
            &original,
            json!({"action":"add_text","slide":0,"text":text,"selection":[1,6],"format":{"bold":true,"color":"#007723"}}),
        );
        let loaded = load(&result).unwrap();
        let body = loaded.slides[0]
            .shapes
            .last()
            .unwrap()
            .text
            .as_ref()
            .unwrap();
        assert_eq!(body.text(), text);
        for (i, p) in body.paragraphs.iter().enumerate() {
            assert_eq!(p.runs.len(), 2);
            assert_eq!(p.runs[1 - i].props.bold, Some(true));
            assert_ne!(p.runs[i].props.bold, Some(true));
        }
        for range in [[1, 2], [4, 3], [0, 9]] {
            assert!(
                apply(
                    &mut body.clone(),
                    &json!({"selection":range,"format":{"italic":true}})
                )
                .is_err()
            );
        }
    }

    #[test]
    fn styled_title_and_text_keep_their_format_after_full_replacement() {
        let original = bytes(ac_pptx_create(std::ptr::null(), 0));
        for (command, page) in [("add_slide", 1), ("add_text", 0)] {
            let style = json!({"align":"center","size":36.0,"color":"#3565CA","bold":true,"italic":true,"underline":true});
            let created = update(
                &original,
                json!({"action":command,"slide":0,"text":"План 😀\nЯнварь","format":style}),
            );
            let first = shape(&created, page);
            assert_eq!(first["textStyle"], style);
            let changed = update(
                &created,
                json!({"action":"edit_text","slide":page,"shape":first["id"],"text":"Итог\nФевраль!","format":{"bold":false,"align":"right"}}),
            );
            let out = shape(&changed, page);
            assert_eq!(out["text"], "Итог\nФевраль!");
            assert_eq!(
                out["textStyle"],
                json!({"align":"right","size":36.0,"color":"#3565CA","bold":false,"italic":true,"underline":true})
            );
        }
    }

    #[test]
    fn alignment_only_keeps_mixed_runs_and_utf16_boundaries() {
        let mut p = Presentation::default();
        let id = ShapeId(add_text(&mut p, 0, "Text", false).unwrap());
        let body = Arc::make_mut(&mut p.slides[0])
            .shape_mut(id)
            .unwrap()
            .text
            .as_mut()
            .unwrap();
        body.paragraphs[0].runs = vec![
            Run::with(
                "Я😀",
                RunProps {
                    bold: Some(true),
                    ..Default::default()
                },
            ),
            Run::with(
                " текст",
                RunProps {
                    bold: Some(false),
                    italic: Some(true),
                    ..Default::default()
                },
            ),
        ];
        let saved = update(
            &save(&p).unwrap(),
            json!({"action":"edit_text","shape":id.0,"slide":0,"text":"Я😀 текст","format":{"align":"center"}}),
        );
        let s = shape(&saved, 0);
        let style = &s["textStyle"];
        assert_eq!(style["align"], "center");
        assert!(style.get("bold").is_none());
        assert_eq!(style["runs"][0][0], 3);
        assert_eq!(style["runs"][0][1]["bold"], true);
        assert_eq!(style["runs"][1][1]["italic"], true);
        let restored = load(&saved).unwrap();
        let runs = &restored.slides[0]
            .shape(id)
            .unwrap()
            .text
            .as_ref()
            .unwrap()
            .paragraphs[0]
            .runs;
        assert_eq!(runs[0].props.bold, Some(true));
        assert_eq!(runs[1].props.italic, Some(true));
    }

    #[test]
    fn malformed_format_is_rejected_before_any_changes() {
        let mut body = TextBody::from_text("No edits");
        let before = body.clone();
        for bad in [
            json!({"bold":1}),
            json!({"align":"middle","bold":true}),
            json!({"size":145}),
            json!({"size":5}),
            json!({"color":"#ZZ1234"}),
            json!({"action":"delete_slide"}),
        ] {
            assert!(apply(&mut body, &json!({"format":bad})).is_err());
            assert_eq!(before, body);
        }
    }
}
