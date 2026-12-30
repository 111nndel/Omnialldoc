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

pub(super) struct Highlight {
    range: RangeRef,
    op: &'static str,
    threshold: f64,
    pub color: String,
}

impl Highlight {
    pub fn matches(&self, loc: CellRef, n: f64) -> bool {
        self.range.contains(loc)
            && match self.op {
                "gt" => n > self.threshold,
                "lt" => n < self.threshold,
                _ => n == self.threshold,
            }
    }
}

// Never turn an imported expression, multi-range or compound style into a simple fill.
fn simple(format: &CondFormat) -> Option<Highlight> {
    let [range] = format.ranges.as_slice() else {
        return None;
    };
    let CfRule::CellIs {
        op,
        a,
        b: None,
        style,
    } = &format.rule
    else {
        return None;
    };
    let Color::Rgb(rgb) = style.fill.fg else {
        return None;
    };
    if format.stop_if_true
        || range.count() > 4096
        || **style
            != (Style {
                fill: Fill::solid(Color::Rgb(rgb)),
                ..Style::default()
            })
    {
        return None;
    }
    let op = match op {
        CfOperator::Greater => "gt",
        CfOperator::Less => "lt",
        CfOperator::Equal => "eq",
        _ => return None,
    };
    let threshold = a.parse::<f64>().ok().filter(|n| n.is_finite())?;
    Some(Highlight {
        range: *range,
        op,
        threshold,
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
        values.insert(key, json!([h.op, h.threshold, h.color]));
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
    let op = match req["operator"].as_str() {
        Some("gt") => CfOperator::Greater,
        Some("lt") => CfOperator::Less,
        Some("eq") => CfOperator::Equal,
        _ => return Err("Invalid comparison".into()),
    };
    let threshold = req["threshold"]
        .as_f64()
        .filter(|n| n.is_finite())
        .ok_or("Invalid threshold")?;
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
    let rule = CfRule::CellIs {
        op,
        a: threshold.to_string(),
        b: None,
        style: Box::new(style),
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
