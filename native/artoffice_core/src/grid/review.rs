use super::{CellRef, Json, Workbook, checked_edit_range, write};
use gridcraft_model::{CfOperator, Comment, ErrorStyle, Validation, ValidationKind};

fn limits(rule: &Validation) -> Option<(i32, i32)> {
    if rule.kind != ValidationKind::Whole || rule.op != CfOperator::Between {
        return None;
    }
    Some((rule.f1.parse().ok()?, rule.f2.as_ref()?.parse().ok()?))
}

// Build once with the layout rather than walking every rule for every cell.
pub(super) fn range_limits(sheet: &gridcraft_model::Sheet) -> Json {
    let mut result = serde_json::Map::new();
    for rule in sheet.validations.iter().take(4096) {
        if let [range] = rule.ranges.as_slice()
            && range.count() <= 4096
            && let Some(bounds) = limits(rule) {
                let key = format!("{}:{}", range.start.a1(), range.end.a1());
                result.insert(key, serde_json::json!(bounds));
        }
    }
    Json::Object(result)
}

// Check literal bounds without cloning the workbook or evaluating imported formulas.
pub(super) fn check_entry(sheet: &gridcraft_model::Sheet, at: CellRef, input: &str, text: bool)
    -> Result<(), String>
{
    if sheet.validations.is_empty() || (!text && input.starts_with('=')) {
        return Ok(());
    }
    for rule in &sheet.validations {
        if !rule.show_error || rule.error_style != ErrorStyle::Stop ||
            (input.is_empty() && rule.allow_blank) || !rule.ranges.iter().any(|r| r.contains(at)) {
            continue;
        }
        let Some((lo, hi)) = limits(rule) else { continue };
        if text || !input.replace(',', ".").parse::<f64>().is_ok_and(|n|
            n.fract() == 0.0 && n >= f64::from(lo) && n <= f64::from(hi)) {
            return Err("Integer outside allowed range".into());
        }
    }
    Ok(())
}

pub(super) fn edit(mut book: Workbook, index: usize, address: &str, req: &Json)
    -> Result<Vec<u8>, String>
{
    if book.protected_structure { return Err("Workbook is protected".into()); }
    let at = CellRef::parse(address).ok_or("Invalid A1 address")?;
    if req["action"] == "cell_note" {
        let sh = book.sheet_mut(index).ok_or("Invalid sheet")?;
        if sh.protection.is_some() { return Err("Protected sheet cannot be edited".into()); }
        let at = sh.merge_at(at).map_or(at, |m| m.start);
        let text = req["text"].as_str().ok_or("Missing note")?;
        if text.encode_utf16().count() > 4096 ||
            text.chars().any(|c| c < ' ' && !matches!(c, '\n' | '\t' | '\r')) {
            return Err("Invalid note".into());
        }
        if sh.comments.get(&at).is_some_and(|c| c.threaded || !c.replies.is_empty() ||
            c.text.encode_utf16().count() > 4096) {
            return Err("Read-only note".into());
        }
        if text.trim().is_empty() {
            sh.comments.remove(&at);
        } else if let Some(note) = sh.comments.get_mut(&at) {
            note.text = text.into();
        } else {
            sh.comments.insert(at, Comment {
                author: String::new(), text: text.into(), replies: vec![], threaded: false,
                resolved: false, visible: false, dates: vec![], note_box: None,
            });
        }
    } else {
        let range = checked_edit_range(&book, index, req)?;
        if !range.contains(at) { return Err("Invalid active cell".into()); }
        let rules = &mut book.sheet_mut(index).unwrap().validations;
        let mut existing = None;
        for (i, rule) in rules.iter().enumerate() {
            if !rule.ranges.iter().any(|r| r.intersects(&range)) { continue; }
            if existing.is_some() || rule.ranges != [range] || limits(rule).is_none() {
                return Err("Overlapping validation".into());
            }
            existing = Some(i);
        }
        if req["remove"] == true {
            rules.remove(existing.ok_or("Missing validation")?);
        } else {
            let number = |key: &str| req[key].as_i64().and_then(|n| i32::try_from(n).ok())
                .ok_or("Invalid integer limit");
            let (lo, hi) = (number("min")?, number("max")?);
            if lo > hi { return Err("Invalid integer limit".into()); }
            let mut rule = existing.map(|i| rules[i].clone()).unwrap_or_default();
            rule.ranges = vec![range];
            rule.kind = ValidationKind::Whole;
            rule.op = CfOperator::Between;
            rule.f1 = lo.to_string();
            rule.f2 = Some(hi.to_string());
            rule.show_error = true;
            rule.error_style = ErrorStyle::Stop;
            if let Some(i) = existing { rules[i] = rule; } else { rules.push(rule); }
        }
    }
    write(&book)
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::{workbook, put};
    use serde_json::json;

    #[test]
    fn note_and_integer_rule_round_trip_and_protect_other_ranges() {
        let bytes = edit(Workbook::new(), 0, "A1", &json!({"action":"cell_note","text":"Счёт"})).unwrap();
        let req = json!({"action":"validation","range":"A1:B2","min":-1,"max":5});
        let bytes = edit(workbook(&bytes).unwrap(), 0, "A1", &req).unwrap();
        let mut wb = workbook(&bytes).unwrap();
        let at = CellRef::parse("A1").unwrap();
        assert_eq!(wb.sheet(0).unwrap().comments[&at].text, "Счёт");
        assert_eq!(range_limits(wb.sheet(0).unwrap())["A1:B2"], json!([-1, 5]));
        for bad in ["-2", "6", "1,5", "bad"] { assert!(put(&mut wb, 0, "B2", bad).is_err()); }
        put(&mut wb, 0, "A1", "-1").unwrap();
        let mut remove = json!({"action":"validation","remove":true,"range":"A1"});
        assert!(edit(wb.clone(), 0, "A1", &remove).is_err());
        remove["range"] = json!("A1:B2");
        let bytes = edit(wb, 0, "A1", &remove).unwrap();
        let bytes = edit(workbook(&bytes).unwrap(), 0, "A1", &json!({"action":"cell_note","text":""})).unwrap();
        let wb = workbook(&bytes).unwrap();
        assert!(wb.sheet(0).unwrap().comments.is_empty());
        assert!(wb.sheet(0).unwrap().validations.is_empty());
        assert_eq!(wb.sheet(0).unwrap().input_text(at), "-1");
    }
}
