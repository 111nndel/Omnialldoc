use super::{CellRef, Json, Workbook, checked_edit_range, write};
use gridcraft_model::{CfOperator, Comment, ErrorStyle, Validation, ValidationKind};

fn limits(rule: &Validation) -> Option<(i32, i32)> {
    if rule.kind != ValidationKind::Whole || rule.op != CfOperator::Between {
        return None;
    }
    Some((rule.f1.parse().ok()?, rule.f2.as_ref()?.parse().ok()?))
}

fn options(raw: &str) -> Option<Vec<&str>> {
    if raw.len() > 1024 {
        return None;
    }
    let body = raw.strip_prefix('"')?.strip_suffix('"')?;
    if body.encode_utf16().count() > 255 || body.contains('"') || body.chars().any(char::is_control)
    {
        return None;
    }
    let list = body.split(',').collect::<Vec<_>>();
    list.iter()
        .all(|v| !v.trim().is_empty() && *v == v.trim() && !v.starts_with('='))
        .then_some(list)
}

fn rule_info(rule: &Validation) -> Option<Json> {
    use serde_json::json;
    if rule.kind == ValidationKind::List {
        return Some(
            json!({"kind":"list","items":options(&rule.f1)?,"dropdown":rule.in_cell_dropdown}),
        );
    }
    if rule.op != CfOperator::Between {
        return None;
    }
    let upper = rule.f2.as_ref()?;
    match rule.kind {
        ValidationKind::Whole => Some(json!(limits(rule)?)),
        ValidationKind::Decimal => {
            let lo = rule.f1.parse::<f64>().ok()?;
            let hi = upper.parse::<f64>().ok()?;
            (lo.is_finite() && hi.is_finite() && lo <= hi)
                .then(|| json!({"kind":"decimal","min":lo,"max":hi}))
        }
        ValidationKind::TextLength => {
            let lo = rule.f1.parse::<u32>().ok()?;
            let hi = upper.parse::<u32>().ok()?;
            (lo <= hi && hi <= 32767).then(|| json!({"kind":"length","min":lo,"max":hi}))
        }
        _ => None,
    }
}

// Build once with the layout rather than walking every rule for every cell.
pub(super) fn range_limits(sheet: &gridcraft_model::Sheet) -> Json {
    let mut result = serde_json::Map::new();
    for rule in sheet.validations.iter().take(4096) {
        if let [range] = rule.ranges.as_slice()
            && range.count() <= 4096
            && let Some(bounds) = rule_info(rule)
        {
            let key = format!("{}:{}", range.start.a1(), range.end.a1());
            result.insert(key, serde_json::json!(bounds));
        }
    }
    Json::Object(result)
}

// Check literal bounds without cloning the workbook or evaluating imported formulas.
pub(super) fn check_entry(
    sheet: &gridcraft_model::Sheet,
    at: CellRef,
    input: &str,
    text: bool,
) -> Result<(), String> {
    if sheet.validations.is_empty() || (!text && input.starts_with('=')) {
        return Ok(());
    }
    for rule in &sheet.validations {
        if !rule.show_error
            || rule.error_style != ErrorStyle::Stop
            || (input.is_empty() && rule.allow_blank)
            || !rule.ranges.iter().any(|r| r.contains(at))
        {
            continue;
        }
        let content = input.strip_prefix('\'').unwrap_or(input);
        if rule.kind == ValidationKind::List {
            if let Some(values) = options(&rule.f1) {
                let key = content.to_lowercase();
                if !values.iter().any(|v| v.to_lowercase() == key) {
                    return Err("Value outside list".into());
                }
            }
            continue;
        }
        let Some(bounds) = rule_info(rule) else {
            continue;
        };
        if rule.kind == ValidationKind::TextLength {
            let len = content.encode_utf16().count() as u64;
            if len < bounds["min"].as_u64().unwrap() || len > bounds["max"].as_u64().unwrap() {
                return Err("Invalid text length".into());
            }
        } else if rule.kind == ValidationKind::Decimal {
            if text
                || !input.replace(',', ".").parse::<f64>().is_ok_and(|n| {
                    n >= bounds["min"].as_f64().unwrap() && n <= bounds["max"].as_f64().unwrap()
                })
            {
                return Err("Number outside allowed range".into());
            }
        } else if let Some((lo, hi)) = limits(rule)
            && (text
                || !input
                    .replace(',', ".")
                    .parse::<f64>()
                    .is_ok_and(|n| n.fract() == 0.0 && n >= f64::from(lo) && n <= f64::from(hi)))
        {
            return Err("Integer outside allowed range".into());
        }
    }
    Ok(())
}

pub(super) fn edit(
    mut book: Workbook,
    index: usize,
    address: &str,
    req: &Json,
) -> Result<Vec<u8>, String> {
    if book.protected_structure {
        return Err("Workbook is protected".into());
    }
    let at = CellRef::parse(address).ok_or("Invalid A1 address")?;
    if req["action"] == "cell_note" {
        let sh = book.sheet_mut(index).ok_or("Invalid sheet")?;
        if sh.protection.is_some() {
            return Err("Protected sheet cannot be edited".into());
        }
        let at = sh.merge_at(at).map_or(at, |m| m.start);
        let text = req["text"].as_str().ok_or("Missing note")?;
        if text.encode_utf16().count() > 4096
            || text
                .chars()
                .any(|c| c < ' ' && !matches!(c, '\n' | '\t' | '\r'))
        {
            return Err("Invalid note".into());
        }
        if sh.comments.get(&at).is_some_and(|c| {
            c.threaded || !c.replies.is_empty() || c.text.encode_utf16().count() > 4096
        }) {
            return Err("Read-only note".into());
        }
        if text.trim().is_empty() {
            sh.comments.remove(&at);
        } else if let Some(note) = sh.comments.get_mut(&at) {
            note.text = text.into();
        } else {
            sh.comments.insert(
                at,
                Comment {
                    author: String::new(),
                    text: text.into(),
                    replies: vec![],
                    threaded: false,
                    resolved: false,
                    visible: false,
                    dates: vec![],
                    note_box: None,
                },
            );
        }
    } else {
        let range = checked_edit_range(&book, index, req)?;
        if !range.contains(at) {
            return Err("Invalid active cell".into());
        }
        let rules = &mut book.sheet_mut(index).unwrap().validations;
        let mut existing = None;
        for (i, rule) in rules.iter().enumerate() {
            if !rule.ranges.iter().any(|r| r.intersects(&range)) {
                continue;
            }
            if existing.is_some() || rule.ranges != [range] || rule_info(rule).is_none() {
                return Err("Overlapping validation".into());
            }
            existing = Some(i);
        }
        if req["remove"] == true {
            rules.remove(existing.ok_or("Missing validation")?);
        } else {
            let mut rule = existing.map(|i| rules[i].clone()).unwrap_or_default();
            rule.ranges = vec![range];
            rule.op = CfOperator::Between;
            match req.get("kind").map_or(Some("whole"), Json::as_str) {
                Some("list") => {
                    let items = req["items"]
                        .as_array()
                        .filter(|v| !v.is_empty() && v.len() <= 128)
                        .ok_or("Invalid list")?;
                    let entries = items
                        .iter()
                        .map(|v| {
                            v.as_str()
                                .filter(|s| !s.contains(','))
                                .ok_or("Invalid list")
                        })
                        .collect::<Result<Vec<_>, _>>()?;
                    rule.kind = ValidationKind::List;
                    rule.in_cell_dropdown = true;
                    rule.f1 = format!("\"{}\"", entries.join(","));
                    rule.f2 = None;
                }
                Some("decimal") => {
                    let number = |key: &str| {
                        req[key]
                            .as_f64()
                            .filter(|v| v.is_finite())
                            .ok_or("Invalid decimal limit")
                    };
                    rule.kind = ValidationKind::Decimal;
                    rule.f1 = number("min")?.to_string();
                    rule.f2 = Some(number("max")?.to_string());
                }
                Some("length" | "whole") => {
                    let number = |key: &str| {
                        req[key]
                            .as_i64()
                            .and_then(|n| i32::try_from(n).ok())
                            .ok_or("Invalid integer limit")
                    };
                    let (lo, hi) = (number("min")?, number("max")?);
                    if lo > hi {
                        return Err("Invalid integer limit".into());
                    }
                    rule.kind = if req["kind"] == "length" {
                        ValidationKind::TextLength
                    } else {
                        ValidationKind::Whole
                    };
                    rule.f1 = lo.to_string();
                    rule.f2 = Some(hi.to_string());
                }
                _ => return Err("Unknown validation type".into()),
            }
            rule_info(&rule).ok_or("Invalid validation")?;
            rule.show_error = true;
            rule.error_style = ErrorStyle::Stop;
            if let Some(i) = existing {
                rules[i] = rule;
            } else {
                rules.push(rule);
            }
        }
    }
    write(&book)
}

#[cfg(test)]
mod tests {
    use super::super::{put, workbook};
    use super::*;
    use serde_json::json;

    #[test]
    fn note_and_integer_rule_round_trip_and_protect_other_ranges() {
        let bytes = edit(
            Workbook::new(),
            0,
            "A1",
            &json!({"action":"cell_note","text":"Счёт"}),
        )
        .unwrap();
        let req = json!({"action":"validation","range":"A1:B2","min":-1,"max":5});
        let bytes = edit(workbook(&bytes).unwrap(), 0, "A1", &req).unwrap();
        let mut wb = workbook(&bytes).unwrap();
        let at = CellRef::parse("A1").unwrap();
        assert_eq!(wb.sheet(0).unwrap().comments[&at].text, "Счёт");
        assert_eq!(range_limits(wb.sheet(0).unwrap())["A1:B2"], json!([-1, 5]));
        for bad in ["-2", "6", "1,5", "bad"] {
            assert!(put(&mut wb, 0, "B2", bad).is_err());
        }
        put(&mut wb, 0, "A1", "-1").unwrap();
        let mut remove = json!({"action":"validation","remove":true,"range":"A1"});
        assert!(edit(wb.clone(), 0, "A1", &remove).is_err());
        remove["range"] = json!("A1:B2");
        let bytes = edit(wb, 0, "A1", &remove).unwrap();
        let bytes = edit(
            workbook(&bytes).unwrap(),
            0,
            "A1",
            &json!({"action":"cell_note","text":""}),
        )
        .unwrap();
        let wb = workbook(&bytes).unwrap();
        assert!(wb.sheet(0).unwrap().comments.is_empty());
        assert!(wb.sheet(0).unwrap().validations.is_empty());
        assert_eq!(wb.sheet(0).unwrap().input_text(at), "-1");
    }

    #[test]
    fn list_decimal_and_length_survive_xlsx_and_reject_invalid_entries() {
        let mut book = Workbook::new();
        for (mut rule, good, bad) in [
            (
                json!({"kind":"list","items":["Done","В работе"]}),
                "В работе",
                "Other",
            ),
            (json!({"kind":"decimal","min":0.5,"max":1.25}), "1,2", "1.3"),
            (json!({"kind":"length","min":2,"max":3}), "🪴", "Long"),
        ] {
            rule["range"] = json!("A1:A2");
            let bytes = edit(book, 0, "A1", &rule).unwrap();
            book = workbook(&bytes).unwrap();
            let info = range_limits(book.sheet(0).unwrap());
            assert_eq!(info["A1:A2"]["kind"], rule["kind"]);
            if rule["kind"] == "list" {
                assert_eq!(info["A1:A2"]["dropdown"], true);
            }
            assert!(put(&mut book, 0, "A2", bad).is_err());
            put(&mut book, 0, "A2", good).unwrap();
            put(&mut book, 0, "A3", bad).unwrap();
        }
        assert!(
            edit(
                book,
                0,
                "A1",
                &json!({"range":"A1:A2","kind":"list","items":["=SUM(A1)"]})
            )
            .is_err()
        );
    }
}
