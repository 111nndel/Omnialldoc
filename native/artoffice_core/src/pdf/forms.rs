use super::{Document, J, json};
use pdfcraft_forms::{Field, FieldKind, FieldValue, flags};
use std::collections::{HashMap, HashSet};

const LIMIT: usize = 256;
const MAX_TEXT: usize = 4096;

// Only AcroForms that we can safely round-trip through the full writer.
// In particular, never turn a form fill into a rewrite of a signed PDF.
fn available(doc: &Document) -> Result<Vec<Field>, &'static str> {
    let Some(form) = pdfcraft_forms::acroform(doc) else {
        return Ok(vec![]);
    };
    if doc.permissions().is_some_and(|p| !p.fill_forms()) {
        return Err("restricted");
    }
    if form.get(b"XFA").is_some() {
        return Err("xfa");
    }
    if doc.root().is_some_and(|root| {
        doc.get(root)
            .as_dict()
            .is_some_and(|d| d.get(b"Perms").is_some())
    }) {
        return Err("signed");
    }
    let fields = pdfcraft_forms::fields(doc);
    if fields.iter().any(|f| {
        f.kind == FieldKind::Signature
            && doc
                .get(f.obj)
                .as_dict()
                .is_some_and(|d| d.get(b"V").is_some())
    }) {
        return Err("signed");
    }
    if fields.iter().any(|f| !f.actions.unsupported.is_empty()) {
        return Err("script");
    }
    Ok(fields)
}

fn controls(doc: &Document) -> Result<(Vec<J>, bool), &'static str> {
    let fields = available(doc)?;
    let mut names = HashMap::new();
    for f in &fields {
        *names.entry(&f.name).or_insert(0usize) += 1;
    }
    let mut result = vec![];
    let mut budget: usize = 128 * 1024;
    let mut limited = false;
    for f in &fields {
        if result.len() == LIMIT {
            limited = true;
            break;
        }
        if f.name.is_empty()
            || f.name.len() > 512
            || names[&f.name] != 1
            || f.read_only()
            || f.locked()
            || f.widgets.iter().any(|w| w.hidden || w.read_only)
        {
            continue;
        }
        let Some(page) = f.widgets.iter().find_map(|w| w.page) else {
            continue;
        };
        let (kind, current, options) = match f.kind {
            FieldKind::Text if !f.has(flags::PASSWORD | flags::RICH_TEXT | flags::FILE_SELECT) => {
                let text = f.value.first().map_or("", String::as_str);
                if text.encode_utf16().count() > MAX_TEXT {
                    limited = true;
                    continue;
                }
                ("text", json!(text), J::Null)
            }
            FieldKind::CheckBox if f.widgets.len() == 1 && f.widgets[0].on_state.is_some() => {
                ("check", json!(f.widget_on(0)), J::Null)
            }
            FieldKind::Radio if f.widgets.len() <= 128 => {
                let opts = (0..f.widgets.len())
                    .map(|i| {
                        f.export_of(i)
                            .map(|v| v.chars().take(128).collect::<String>())
                    })
                    .collect::<Option<Vec<_>>>();
                let Some(opts) = opts else { continue };
                (
                    "radio",
                    json!((0..opts.len()).find(|&i| f.widget_on(i))),
                    json!(opts),
                )
            }
            FieldKind::Combo | FieldKind::List
                if !f.has(flags::MULTI_SELECT) && (1..=128).contains(&f.options.len()) =>
            {
                let options = f
                    .options
                    .iter()
                    .map(|(export, label)| if label.is_empty() { export } else { label })
                    .map(|s| s.chars().take(128).collect::<String>())
                    .collect::<Vec<_>>();
                let selected =
                    pdfcraft_forms::selected_options(&f.options, &f.value, Some(&f.selected));
                if selected.is_empty() && f.value.iter().any(|v| !v.is_empty()) {
                    continue;
                }
                ("choice", json!(selected.first()), json!(options))
            }
            _ => continue,
        };
        let undrawn = f.widgets.iter().any(|w| {
            doc.get(w.obj)
                .as_dict()
                .and_then(pdfcraft_fonts::undrawn_mark)
                .is_some()
        });
        let item = json!({"name":f.name,"page":page,"kind":kind,"current":current,"options":options,"undrawn":undrawn,
            "multiline":f.has(flags::MULTILINE),"limit":f.max_len.unwrap_or(MAX_TEXT).min(MAX_TEXT)});
        let Some(rest) = budget.checked_sub(item.to_string().len()) else {
            limited = true;
            break;
        };
        budget = rest;
        result.push(item);
    }
    Ok((result, limited))
}

pub(super) fn preview(doc: &Document) -> J {
    match controls(doc) {
        Ok((items, limited)) => json!({"items":items,"limited":limited}),
        Err(reason) => json!({"blocked":reason}),
    }
}

pub(super) fn fill(doc: &mut Document, req: &J) -> Result<(), String> {
    let changes = req["changes"]
        .as_array()
        .filter(|v| !v.is_empty() && v.len() <= LIMIT)
        .ok_or("Invalid form change count")?;
    let (controls, _) = controls(doc).map_err(|why| format!("Form cannot be edited: {why}"))?;
    let mut used = HashSet::new();
    let mut values = Vec::new();
    for change in changes {
        let name = change["name"].as_str().ok_or("Missing field")?;
        if !used.insert(name) {
            return Err("Duplicate form field".into());
        }
        let field = controls
            .iter()
            .find(|f| f["name"] == name)
            .ok_or("Field is not available")?;
        let v = &change["value"];
        let value = match field["kind"].as_str() {
            Some("text") => {
                let s = v.as_str().ok_or("Invalid text")?;
                if s.encode_utf16().count() > field["limit"].as_u64().unwrap_or(0) as usize
                    || s.chars()
                        .any(|c| c.is_control() && !(c == '\n' && field["multiline"] == true))
                {
                    return Err("Invalid field text".into());
                }
                FieldValue::Text(s.to_owned())
            }
            Some("check") => FieldValue::Check(v.as_bool().ok_or("Invalid checkbox")?),
            Some("radio" | "choice") => {
                let i = v
                    .as_u64()
                    .and_then(|n| usize::try_from(n).ok())
                    .filter(|&i| field["options"].get(i).is_some())
                    .ok_or("Invalid choice")?;
                if field["kind"] == "radio" {
                    FieldValue::Widget(i)
                } else {
                    FieldValue::ChoiceIndices(vec![i])
                }
            }
            _ => return Err("Unsupported form field".into()),
        };
        values.push((name.to_owned(), value));
    }
    // One form read and one recalculation for the whole batch. No script runtime.
    for result in pdfcraft_forms::set_values(doc, &values).map_err(|e| e.to_string())? {
        result.map_err(|e| e.to_string())?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::super::{blank_page, parse, save, set_order};
    use super::*;
    use pdfcraft_forms::{NewField, add_field};
    fn sample() -> Document {
        let mut d = Document::new_empty();
        let p = blank_page(&mut d, 595., 842.);
        set_order(&mut d, &[p]).unwrap();
        for (i, (name, field)) in [
            ("name", NewField::Text { multiline: false }),
            ("subscribe", NewField::CheckBox),
            (
                "city",
                NewField::Combo {
                    options: vec!["One".into(), "Two".into()],
                    editable: false,
                },
            ),
            (
                "pick",
                NewField::Radio {
                    group: Some("pick".into()),
                    export: "first".into(),
                },
            ),
            (
                "pick",
                NewField::Radio {
                    group: Some("pick".into()),
                    export: "second".into(),
                },
            ),
        ]
        .into_iter()
        .enumerate()
        {
            let y = 20.0 + i as f64 * 40.;
            add_field(&mut d, 0, [10., y, 210., y + 24.], &field, Some(name)).unwrap();
        }
        parse(&save(&d).unwrap()).unwrap()
    }
    #[test]
    fn text_choice_checkbox_and_radio_survive_one_save() {
        let mut d = sample();
        let changes = json!({"changes":[{"name":"name","value":"Анна"},{"name":"subscribe","value":true},{"name":"city","value":1},{"name":"pick","value":1}]});
        fill(&mut d, &changes).unwrap();
        let view = preview(&parse(&save(&d).unwrap()).unwrap());
        for item in changes["changes"].as_array().unwrap() {
            let f = view["items"]
                .as_array()
                .unwrap()
                .iter()
                .find(|f| f["name"] == item["name"])
                .unwrap();
            assert_eq!(f["current"], item["value"]);
        }
    }
    #[test]
    fn read_only_fields_are_excluded_and_rechecked_during_apply() {
        let mut d = sample();
        pdfcraft_forms::set_props(
            &mut d,
            "name",
            &pdfcraft_forms::FieldProps {
                read_only: Some(true),
                ..Default::default()
            },
        )
        .unwrap();
        assert!(
            !preview(&d)["items"]
                .as_array()
                .unwrap()
                .iter()
                .any(|f| f["name"] == "name")
        );
        assert!(
            fill(
                &mut d,
                &json!({"changes":[{"name":"name","value":"Not allowed"}]})
            )
            .is_err()
        );
    }
    #[test]
    fn validate_complete_batch_before_writing() {
        let mut d = sample();
        let before = preview(&d);
        for bad in [
            json!({"name":"name","value":"x"}),
            json!({"name":"unknown","value":""}),
            json!({"name":"city","value":9}),
        ] {
            assert!(
                fill(
                    &mut d,
                    &json!({"changes":[{"name":"name","value":"A"},bad]})
                )
                .is_err()
            );
            assert_eq!(preview(&d), before);
        }
    }
}
