use super::{CellRef, Color, Fill, Json, RangeRef, Sheet, Workbook, checked_edit_range, json};
use gridcraft_model::{CfOperator, CfRule, CondFormat, Style};

pub(super) fn configure(wb: &mut Workbook, req: &Json) -> Result<(), String> {
    let count = req["iterations"]
        .as_u64()
        .filter(|n| (1..=1000).contains(n))
        .ok_or("Invalid iteration count")?;
    let change = req["change"]
        .as_f64()
        .filter(|v| v.is_finite() && *v >= 0.0)
        .ok_or("Invalid maximum change")?;
    wb.calc.iterative = req["iterative"]
        .as_bool()
        .ok_or("Missing iteration switch")?;
    wb.calc.set_max_iterations(count as u32);
    wb.calc.set_max_change(change);
    Ok(())
}

enum Condition {
    Numeric(CfOperator, f64, Option<f64>),
    Text(&'static str, String, String),
    Error,
}

pub(super) struct Highlight {
    range: RangeRef,
    when: Condition,
    pub color: String,
}

impl Highlight {
    pub fn matches(&self, loc: CellRef, value: &super::Value) -> bool {
        if !self.range.contains(loc) {
            return false;
        }
        match &self.when {
            Condition::Numeric(op, a, b) => value.as_f64().is_some_and(|n| match op {
                CfOperator::Greater => n > *a,
                CfOperator::Less => n < *a,
                CfOperator::Equal => n == *a,
                CfOperator::GreaterOrEqual => n >= *a,
                CfOperator::LessOrEqual => n <= *a,
                CfOperator::NotEqual => n != *a,
                CfOperator::Between => b.is_some_and(|hi| *a <= n && n <= hi),
                CfOperator::NotBetween => b.is_some_and(|hi| n < *a || n > hi),
            }),
            Condition::Text(op, _, needle) => value.as_text().is_some_and(|v| {
                let v = v.to_lowercase();
                match *op {
                    "contains" => v.contains(needle),
                    "notContains" => !v.contains(needle),
                    "starts" => v.starts_with(needle),
                    "ends" => v.ends_with(needle),
                    _ => false,
                }
            }),
            Condition::Error => value.is_error(),
        }
    }

    fn details(&self) -> Json {
        match &self.when {
            Condition::Numeric(op, a, b) => {
                let name = match op {
                    CfOperator::Greater => "gt",
                    CfOperator::Less => "lt",
                    CfOperator::Equal => "eq",
                    CfOperator::NotEqual => "ne",
                    CfOperator::GreaterOrEqual => "ge",
                    CfOperator::LessOrEqual => "le",
                    CfOperator::Between => "between",
                    CfOperator::NotBetween => "outside",
                };
                if b.is_some() {
                    json!([name, a, self.color, b])
                } else {
                    json!([name, a, self.color])
                }
            }
            Condition::Text(op, text, _) => json!([op, text, self.color]),
            Condition::Error => json!(["error", null, self.color]),
        }
    }
}

fn valid_text(text: &str) -> bool {
    !text.trim().is_empty()
        && text.encode_utf16().count() <= 255
        && !text.chars().any(char::is_control)
}

// Never simplify compound styles, expressions, or multi-range imports.
fn simple(format: &CondFormat) -> Option<Highlight> {
    let [range] = format.ranges.as_slice() else {
        return None;
    };
    if format.stop_if_true || range.count() > 4096 {
        return None;
    }
    let literal = |op, text: &String| {
        valid_text(text).then(|| Condition::Text(op, text.clone(), text.to_lowercase()))
    };
    let (when, style) = match &format.rule {
        CfRule::CellIs { op, a, b, style } => {
            let number = |s: &str| s.parse::<f64>().ok().filter(|n| n.is_finite());
            let low = number(a)?;
            let high = match (op, b) {
                (CfOperator::Between | CfOperator::NotBetween, Some(b)) => {
                    Some(number(b).filter(|n| *n >= low)?)
                }
                (CfOperator::Between | CfOperator::NotBetween, None) | (_, Some(_)) => return None,
                _ => None,
            };
            (Condition::Numeric(*op, low, high), style)
        }
        CfRule::ContainsText { text, style } => (literal("contains", text)?, style),
        CfRule::NotContainsText { text, style } => (literal("notContains", text)?, style),
        CfRule::BeginsWith { text, style } => (literal("starts", text)?, style),
        CfRule::EndsWith { text, style } => (literal("ends", text)?, style),
        CfRule::Errors { style } => (Condition::Error, style),
        _ => return None,
    };
    let Color::Rgb(rgb) = style.fill.fg else {
        return None;
    };
    if **style
        != (Style {
            fill: Fill::solid(Color::Rgb(rgb)),
            ..Style::default()
        })
    {
        return None;
    }
    Some(Highlight {
        range: *range,
        when,
        color: format!("#{rgb:06X}"),
    })
}

const MAX_RULES: usize = 256;

pub(super) fn highlights(sh: &Sheet) -> Vec<Highlight> {
    let mut rules = sh.cond_formats.iter().take(MAX_RULES).collect::<Vec<_>>();
    rules.sort_by_key(|r| r.priority);
    rules.into_iter().filter_map(simple).collect()
}

pub(super) fn metadata(sh: &Sheet) -> Json {
    let mut values = serde_json::Map::new();
    for h in highlights(sh) {
        let key = format!("{}:{}", h.range.start.a1(), h.range.end.a1());
        values.insert(key, h.details());
    }
    Json::Object(values)
}

pub(super) fn apply(wb: &mut Workbook, idx: usize, req: &Json) -> Result<(), String> {
    let range = checked_edit_range(wb, idx, req)?;
    let formats = &mut wb.sheet_mut(idx).ok_or("Missing sheet")?.cond_formats;
    let mut old = None;
    let mut priority = 0;
    for (i, format) in formats.iter().enumerate() {
        priority = priority.max(format.priority);
        if !format.ranges.iter().any(|r| r.intersects(&range)) {
            continue;
        }
        if i >= MAX_RULES || old.is_some() || !simple(format).is_some_and(|r| r.range == range) {
            return Err("Selection overlaps another conditional format".into());
        }
        old = Some(i);
    }
    if req["remove"] == true {
        formats.remove(old.ok_or("No matching conditional format")?);
        return Ok(());
    }
    let rgb = req["color"]
        .as_str()
        .and_then(|s| s.strip_prefix('#'))
        .filter(|s| s.len() == 6 && s.bytes().all(|c| c.is_ascii_hexdigit()))
        .and_then(|s| u32::from_str_radix(s, 16).ok())
        .ok_or("Invalid highlight color")?;
    let style = Style {
        fill: Fill::solid(Color::Rgb(rgb)),
        ..Style::default()
    };
    let style = Box::new(style);
    let text = || {
        req["text"]
            .as_str()
            .filter(|t| valid_text(t))
            .map(str::to_owned)
            .ok_or("Invalid conditional text")
    };
    let rule = match req["operator"].as_str() {
        Some("contains") => CfRule::ContainsText {
            text: text()?,
            style,
        },
        Some("notContains") => CfRule::NotContainsText {
            text: text()?,
            style,
        },
        Some("starts") => CfRule::BeginsWith {
            text: text()?,
            style,
        },
        Some("ends") => CfRule::EndsWith {
            text: text()?,
            style,
        },
        Some("error") => CfRule::Errors { style },
        key => {
            let op = match key {
                Some("gt") => CfOperator::Greater,
                Some("lt") => CfOperator::Less,
                Some("eq") => CfOperator::Equal,
                Some("ne") => CfOperator::NotEqual,
                Some("ge") => CfOperator::GreaterOrEqual,
                Some("le") => CfOperator::LessOrEqual,
                Some("between") => CfOperator::Between,
                Some("outside") => CfOperator::NotBetween,
                _ => return Err("Invalid comparison".into()),
            };
            let low = req["threshold"]
                .as_f64()
                .filter(|n| n.is_finite())
                .ok_or("Invalid threshold")?;
            let high = if matches!(op, CfOperator::Between | CfOperator::NotBetween) {
                Some(
                    req["upper"]
                        .as_f64()
                        .filter(|n| n.is_finite() && *n >= low)
                        .ok_or("Invalid upper bound")?
                        .to_string(),
                )
            } else {
                None
            };
            CfRule::CellIs {
                op,
                a: low.to_string(),
                b: high,
                style,
            }
        }
    };
    if let Some(i) = old {
        formats[i].rule = rule;
    } else {
        if formats.len() >= MAX_RULES {
            return Err("Too many rules".into());
        }
        formats.push(CondFormat {
            ranges: vec![range],
            rule,
            stop_if_true: false,
            priority: priority.checked_add(1).ok_or("No free priority")?,
        });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::super::{Value, put, workbook, write};
    use super::*;

    fn roundtrip(req: Json, values: &[&str]) -> (Workbook, Highlight) {
        let mut wb = Workbook::new();
        for (i, v) in values.iter().enumerate() {
            put(&mut wb, 0, &format!("A{}", i + 1), v).unwrap();
        }
        let mut req = req;
        req["range"] = json!("A1:A4");
        req["color"] = json!("#C6EFCE");
        apply(&mut wb, 0, &req).unwrap();
        let wb = workbook(&write(&wb).unwrap()).unwrap();
        let sh = &wb.sheets[0];
        let h = highlights(sh).pop().unwrap();
        assert_eq!(h.details()[0], req["operator"]);
        assert_eq!(h.details()[2], "#C6EFCE");
        (wb, h)
    }
    #[test]
    fn numeric_conditions_include_both_boundaries_and_exclude_text() {
        for (op, expected) in [
            ("between", [true, true, false]),
            ("outside", [false, false, true]),
            ("ge", [true, true, false]),
            ("le", [true, false, true]),
            ("ne", [false, true, true]),
        ] {
            let (wb, h) = roundtrip(
                json!({"operator":op,"threshold":-2.5,"upper":6.0}),
                &["-2.5", "6", "-3", "test"],
            );
            let sh = &wb.sheets[0];
            for (i, expected) in expected.into_iter().chain([false]).enumerate() {
                let loc = CellRef::parse(&format!("A{}", i + 1)).unwrap();
                assert_eq!(
                    h.matches(loc, sh.value_ref(loc).unwrap()),
                    expected,
                    "{op}: {i}"
                );
            }
            if matches!(op, "between" | "outside") {
                assert_eq!(metadata(sh)["A1:A4"][3], 6.);
            }
        }
    }

    #[test]
    fn text_conditions_preserve_case_but_match_unicode_case_insensitively() {
        for (op, want) in [
            ("contains", [true, true, false]),
            ("notContains", [false, false, true]),
            ("starts", [true, false, false]),
            ("ends", [false, true, false]),
        ] {
            let (wb, h) = roundtrip(
                json!({"operator":op,"text":"ДОМ"}),
                &["Домик", "Мой дом", "Поле"],
            );
            assert_eq!(h.details()[1], "ДОМ");
            for (i, expected) in want.into_iter().enumerate() {
                let loc = CellRef::parse(&format!("A{}", i + 1)).unwrap();
                assert_eq!(
                    h.matches(loc, wb.sheets[0].value_ref(loc).unwrap()),
                    expected,
                    "{op}: {i}"
                );
            }
        }
    }

    #[test]
    fn error_rule_ignores_literal_error_text_and_invalid_updates() {
        let (mut wb, h) = roundtrip(json!({"operator":"error"}), &[]);
        let a = CellRef::parse("A1").unwrap();
        assert!(h.matches(a, &Value::Error(gridcraft_core::CellError::Div0)));
        assert!(!h.matches(a, &Value::Text("#DIV/0!".into())));
        assert!(!h.matches(
            CellRef::parse("B1").unwrap(),
            &Value::Error(gridcraft_core::CellError::Div0)
        ));
        let old = wb.sheets[0].cond_formats.clone();
        let mut req =
            json!({"range":"A1:A4","operator":"between","threshold":2,"upper":1,"color":"#FFC7CE"});
        assert!(apply(&mut wb, 0, &req).is_err());
        req["operator"] = json!("contains");
        for bad in [" ".to_string(), "X".repeat(256), "a\nb".to_string()] {
            req["text"] = json!(bad);
            assert!(apply(&mut wb, 0, &req).is_err());
        }
        assert_eq!(wb.sheets[0].cond_formats, old);
        wb.sheet_mut(0).unwrap().cond_formats[0].stop_if_true = true;
        req["remove"] = json!(true);
        assert!(apply(&mut wb, 0, &req).is_err());
        assert_eq!(wb.sheets[0].cond_formats.len(), 1);
    }
}
