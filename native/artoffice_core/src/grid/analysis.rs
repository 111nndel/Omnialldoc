use super::{
    CellRef, Json, RangeRef, Sheet, Value, Workbook, checked_edit_range, command_session, json,
    write,
};
use gridcraft_model::{ChartKind, SparklineKind};
use std::collections::HashSet;

// Previews are computed once per loaded sheet. Never evaluate arbitrary chart formulas.
fn series(sh: &Sheet, source: &str, budget: &mut usize) -> Option<Json> {
    let source = source.trim_start_matches('=');
    let addr = if let Some((sheet, addr)) = source.rsplit_once('!') {
        if sheet != sh.name && sheet != format!("'{}'", sh.name.replace('\'', "''")) {
            return None;
        }
        addr
    } else {
        source
    };
    let r = RangeRef::parse(&addr.replace('$', ""))?;
    if r.width() != 1 && r.height() != 1 {
        return None;
    }
    let n = r.width().max(r.height()) as usize;
    if n > *budget {
        return None;
    }
    *budget -= n;
    let values = r
        .iter()
        .map(|loc| sh.value_ref(loc).and_then(Value::as_f64))
        .collect::<Vec<_>>();
    Some(json!(values))
}

pub(super) fn metadata(sh: &Sheet) -> Json {
    let mut budget = 16384;
    let charts = sh
        .charts
        .iter()
        .take(64)
        .map(|c| {
            let kind = match c.kind {
                ChartKind::ColumnClustered => "column",
                ChartKind::BarClustered => "bar",
                ChartKind::Pie => "pie",
                ChartKind::Doughnut => "doughnut",
                ChartKind::Area => "area",
                ChartKind::Line | ChartKind::LineMarkers => "line",
                _ => "",
            };
            let data = if !kind.is_empty() && c.series.len() <= 8 {
                c.series
                    .iter()
                    .map(|s| series(sh, &s.values, &mut budget))
                    .collect::<Option<Vec<_>>>()
            } else {
                None
            };
            let title = c
                .title
                .as_deref()
                .unwrap_or("")
                .chars()
                .take(128)
                .collect::<String>();
            json!({"id":c.id,"title":title,"at":c.anchor.cell.a1(),"type":kind,"series":data})
        })
        .collect::<Vec<_>>();
    let mut sparks = serde_json::Map::new();
    for s in sh.sparklines.iter().take(512) {
        let kind = match s.kind {
            SparklineKind::Line => "line",
            SparklineKind::Column => "column",
            _ => "winLoss",
        };
        sparks.insert(
            s.cell.a1(),
            json!({"type":kind,"values":series(sh,&s.source,&mut budget)}),
        );
    }
    let pivots = sh
        .pivots
        .iter()
        .take(64)
        .map(|p| json!({"id":p.id,"name":p.name,"at":p.anchor.a1()}))
        .collect::<Vec<_>>();
    json!({"charts":charts,"sparks":sparks,"pivots":pivots})
}

fn headers(sh: &Sheet, r: RangeRef) -> Result<Vec<String>, String> {
    let mut names = HashSet::new();
    (r.start.col..=r.end.col)
        .map(|col| {
            let at = CellRef::new(r.start.row, col);
            let name = sh.value(at).display();
            if name.trim().is_empty()
                || name.len() > 512
                || !names.insert(name.to_lowercase())
                || !matches!(sh.value_ref(at), Some(Value::Text(_)))
                || sh
                    .cell(at)
                    .is_some_and(|c| c.formula.is_some() || c.py.is_some())
                || sh.spill.contains_key(&at)
            {
                return Err("Select unique, plain text headers".into());
            }
            Ok(name)
        })
        .collect()
}

pub(super) fn edit(
    mut wb: Workbook,
    idx: usize,
    req: &Json,
    action: &str,
) -> Result<Vec<u8>, String> {
    let r = checked_edit_range(&wb, idx, req)?;
    let sh = wb.sheet(idx).ok_or("Missing sheet")?;
    let id = || {
        req["id"]
            .as_u64()
            .and_then(|v| u32::try_from(v).ok())
            .ok_or("Missing object")
    };
    let chart_kind = || {
        req["type"]
            .as_str()
            .filter(|v| matches!(*v, "line" | "column" | "bar" | "pie" | "area" | "doughnut"))
            .ok_or("Unknown chart type")
    };
    let numeric = |loc| sh.value_ref(loc).and_then(Value::as_f64).is_some();
    if matches!(action, "chart" | "pivot" | "table" | "sparkline")
        && sh.merges.iter().any(|m| m.intersects(&r))
    {
        return Err("Merged cells are not supported".into());
    }
    let (cmd, args) = match action {
        "chart" => {
            if r.height() < 2
                || r.width() > 8
                || !r.iter().any(numeric)
                || r.end.col + 2 >= gridcraft_core::MAX_COLS
            {
                return Err("Select numeric data in up to eight columns".into());
            }
            let mut args = json!({"range":r.a1(),"type":chart_kind()?});
            if let Some(title) = req["title"]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                if title.encode_utf16().count() > 128 || title.chars().any(char::is_control) {
                    return Err("Invalid title".into());
                }
                args["title"] = json!(title);
            }
            ("insert.chart", args)
        }
        "delete_chart" => ("chart.delete", json!({"chart":id()?})),
        "table" => {
            if r.height() < 2 || sh.tables.iter().any(|t| t.range.intersects(&r)) {
                return Err("Select an unused range with a header row".into());
            }
            headers(sh, r)?;
            (
                "insert.table",
                json!({"range":r.a1(),"header":true,"style":"TableStyleMedium2"}),
            )
        }
        "pivot" => {
            if r.height() < 2 || r.width() < 2 {
                return Err("Select headers and data".into());
            }
            let names = headers(sh, r)?;
            let field = |key: &str| {
                req[key]
                    .as_u64()
                    .and_then(|v| u32::try_from(v).ok())
                    .filter(|&v| v < r.width())
                    .ok_or("Invalid pivot column")
            };
            let (row, val) = (field("group")?, field("valueColumn")?);
            let func = req["function"]
                .as_str()
                .filter(|v| matches!(*v, "count" | "sum" | "average"))
                .ok_or("Unsupported aggregation")?;
            if row == val
                || (func != "count"
                    && !(r.start.row + 1..=r.end.row)
                        .any(|i| numeric(CellRef::new(i, r.start.col + val))))
            {
                return Err("Select a category and a numeric column".into());
            }
            (
                "insert.pivotTable",
                json!({"source":r.a1(),"destination":"new","rows":[names[row as usize]],
                "values":[{"field":names[val as usize],"func":func}]}),
            )
        }
        "refresh_pivot" => {
            let id = id()?;
            if !sh.pivots.iter().any(|p| p.id == id) {
                return Err("Unknown pivot".into());
            }
            ("pivot.refresh", json!({"pivot":id,"replace":false}))
        }
        "sparkline" => {
            if r.is_single()
                || (r.width() != 1 && r.height() != 1)
                || !r.iter().any(numeric)
                || r.end.col + 1 >= gridcraft_core::MAX_COLS
            {
                return Err("Select one numeric row or column".into());
            }
            let at = CellRef::new(r.start.row, r.end.col + 1);
            if sh.cell(at).is_some_and(|c| c.has_content())
                || sh.merge_at(at).is_some()
                || sh.spill.contains_key(&at)
                || sh.tables.iter().any(|t| t.range.contains(at))
                || sh.sparklines.iter().any(|s| s.cell == at)
            {
                return Err("The cell to the right must be empty".into());
            }
            (
                "insert.sparkline",
                json!({"range":gridcraft_engine::pivot::range_text(&sh.name,r),"location":at.a1(),"type":chart_kind()?}),
            )
        }
        "remove_sparkline" => {
            let sh = wb.sheet_mut(idx).ok_or("Missing sheet")?;
            if !r.is_single() || !sh.sparklines.iter().any(|s| s.cell == r.start) {
                return Err("Select a sparkline".into());
            }
            sh.sparklines.retain(|s| s.cell != r.start);
            return write(&wb);
        }
        _ => return Err("Unknown operation".into()),
    };
    let mut session = command_session(wb, idx, r.start)?;
    session.execute(cmd, args).map_err(|e| e.to_string())?;
    write(&session.doc().map_err(|e| e.to_string())?.wb)
}

// Commit only converged solutions. GridCraft otherwise writes its best
// approximation even when no root was found.
pub(super) fn goal_seek(
    wb: Workbook,
    idx: usize,
    address: &str,
    req: &Json,
) -> Result<Vec<u8>, String> {
    let set = CellRef::parse(address).ok_or("Invalid formula cell")?;
    let change = req["changing"]
        .as_str()
        .and_then(CellRef::parse)
        .ok_or("Invalid changing cell")?;
    let target = req["target"]
        .as_f64()
        .filter(|n| n.is_finite())
        .ok_or("Invalid target")?;
    let sh = wb.sheet(idx).ok_or("Invalid sheet")?;
    if wb.protected_structure || sh.protection.is_some() {
        return Err("Protected sheet cannot be edited".into());
    }
    if set == change
        || sh.merge_at(change).is_some()
        || sh.spill.contains_key(&change)
        || sh.cell(change).is_some_and(|c| {
            c.formula.is_some()
                || c.py.is_some()
                || (c.value != Value::Empty && c.value.as_f64().is_none())
        })
        || wb.styles.get(sh.style_id(change)).num_fmt.as_str() == "@"
        || !sh.cell(set).is_some_and(|c| c.formula.is_some())
    {
        return Err("Invalid goal seek cells".into());
    }
    let mut session = command_session(wb, idx, set)?;
    let result = session
        .execute(
            "data.goalSeek",
            json!({"set":set.a1(),"changing":change.a1(),"to":target}),
        )
        .map_err(|e| e.to_string())?;
    if result["converged"] != true {
        return Err("Goal seek did not converge".into());
    }
    let wb = &session.doc().map_err(|e| e.to_string())?.wb;
    let sheet = wb.sheet(idx).ok_or("Invalid sheet")?;
    let value = sheet
        .value(change)
        .as_f64()
        .filter(|v| v.is_finite())
        .ok_or("Invalid goal seek value")?;
    super::review::check_entry(sheet, change, &value.to_string(), false)?;
    write(wb)
}

#[cfg(test)]
mod tests {
    use super::super::{put, workbook};
    use super::*;

    fn sample() -> Workbook {
        let mut wb = Workbook::new();
        for (addr, v) in [
            ("A1", "Город"),
            ("B1", "Сумма"),
            ("A2", "Москва"),
            ("A3", "Казань"),
            ("A4", "Москва"),
            ("B2", "2"),
            ("B3", "7"),
            ("B4", "3"),
        ] {
            put(&mut wb, 0, addr, v).unwrap();
        }
        wb
    }
    fn save(wb: Workbook, action: &str, request: Json) -> Workbook {
        workbook(&edit(wb, 0, &request, action).unwrap()).unwrap()
    }

    #[test]
    fn goal_seek_commits_only_valid_solutions() {
        let mut wb = Workbook::new();
        super::super::put(&mut wb, 0, "B2", "1").unwrap();
        super::super::put(&mut wb, 0, "B5", "=B2*3+4").unwrap();
        let req = json!({"changing":"B2","target":25});
        let data = goal_seek(wb, 0, "B5", &req).unwrap();
        let mut wb = workbook(&data).unwrap();
        assert!(
            (wb.sheet(0)
                .unwrap()
                .value(CellRef::parse("B2").unwrap())
                .as_f64()
                .unwrap()
                - 7.0)
                .abs()
                < 0.001
        );
        super::super::put(&mut wb, 0, "B5", "=1").unwrap();
        assert!(goal_seek(wb, 0, "B5", &req).is_err());
    }

    #[test]
    fn additional_chart_types_round_trip() {
        for kind in ["bar", "area", "pie", "doughnut"] {
            let wb = save(sample(), "chart", json!({"range":"A1:B4","type":kind}));
            let data = metadata(&wb.sheets[0]);
            assert_eq!(data["charts"][0]["type"], kind);
            assert!(data["charts"][0]["series"].is_array());
        }
    }

    #[test]
    fn chart_and_sparkline_reopen_with_live_source_values() {
        let wb = save(
            sample(),
            "chart",
            json!({"range":"A1:B4","type":"line","title":"Доход"}),
        );
        let mut wb = save(wb, "sparkline", json!({"range":"B2:B4","type":"column"}));
        put(&mut wb, 0, "B2", "-10").unwrap();
        let data = metadata(wb.sheet(0).unwrap());
        let chart = &data["charts"][0];
        assert_eq!(chart["title"], "Доход");
        assert_eq!(chart["series"], json!([[-10.0, 7.0, 3.0]]));
        assert_eq!(data["sparks"]["C2"]["values"], chart["series"][0]);
        let wb = save(wb, "delete_chart", json!({"range":"A1","id":chart["id"]}));
        let wb = save(wb, "remove_sparkline", json!({"range":"C2"}));
        assert!(wb.sheets[0].charts.is_empty() && wb.sheets[0].sparklines.is_empty());
    }
    #[test]
    fn pivot_reopens_on_new_sheet_and_refreshes() {
        let mut wb = save(
            sample(),
            "pivot",
            json!({"range":"A1:B4","group":0,"valueColumn":1,"function":"sum"}),
        );
        assert_eq!(wb.sheets.len(), 2);
        let id = wb.sheets[0].pivots[0].id;
        assert!(
            wb.sheets[0]
                .cells
                .iter()
                .any(|(_, c)| c.value.as_f64() == Some(5.0))
        );
        put(&mut wb, 1, "B2", "50").unwrap();
        let wb = save(wb, "refresh_pivot", json!({"range":"A3","id":id}));
        assert!(
            wb.sheets[0]
                .cells
                .iter()
                .any(|(_, c)| c.value.as_f64() == Some(53.0))
        );
    }
    #[test]
    fn table_preserves_headers_and_existing_data() {
        let wb = save(sample(), "table", json!({"range":"A1:B4"}));
        assert_eq!(wb.sheets[0].tables[0].range.a1(), "A1:B4");
        assert_eq!(wb.sheets[0].value(CellRef::new(0, 0)).display(), "Город");
        assert!(edit(wb, 0, &json!({"range":"A1:B4"}), "table").is_err());
    }
    #[test]
    fn guard_existing_cells_and_formula_headers() {
        let mut wb = sample();
        put(&mut wb, 0, "C2", "=B2").unwrap();
        assert!(edit(wb, 0, &json!({"range":"B2:B4","type":"line"}), "sparkline").is_err());
        let mut wb = sample();
        put(&mut wb, 0, "B1", "=B2").unwrap();
        assert!(edit(wb, 0, &json!({"range":"A1:B4"}), "table").is_err());
        assert!(
            edit(
                sample(),
                0,
                &json!({"range":"A1:B5000","type":"line"}),
                "chart"
            )
            .is_err()
        );
    }
}
