//! Bounded range edits using GridCraft's fill and duplicate removal commands.
use gridcraft_core::{CellRef, RangeRef};
use gridcraft_model::Workbook;
use serde_json::{Value as Json, json};
use super::grid::{checked_edit_range, command_session, put, write};

pub(super) fn edit(mut wb: Workbook, sheet: usize, address: &str, request: &Json) -> Result<Vec<u8>, String> {
    let range = checked_edit_range(&wb, sheet, request)?;
    let active = CellRef::parse(address).ok_or("Invalid A1 reference")?;
    let totals = request["action"] == "range_totals";
    let targets = if totals {
        Some(match request["axis"].as_str() {
            Some("columns") if range.end.row + 1 < gridcraft_core::MAX_ROWS => RangeRef::new(
                CellRef::new(range.end.row + 1, range.start.col),
                CellRef::new(range.end.row + 1, range.end.col)),
            Some("rows") if range.end.col + 1 < gridcraft_core::MAX_COLS => RangeRef::new(
                CellRef::new(range.start.row, range.end.col + 1),
                CellRef::new(range.end.row, range.end.col + 1)),
            _ => return Err("Invalid totals destination".into()),
        })
    } else { None };
    check_area(&wb, sheet, targets.map_or(range, |dest| range.union(&dest)))?;
    let pending = request.get("value");
    if let Some(value) = pending {
        if !range.contains_range(&RangeRef::cell(active)) {
            return Err("Pending input must be inside the selected range".into());
        }
        put(&mut wb, sheet, address, value.as_str().ok_or("Cell input must be text")?)?;
    }
    if request["action"] == "transform_text" || request["action"] == "number_series" {
        if request["action"] == "transform_text" {
            let edit = super::text_edit::TextEdit::parse(request["mode"].as_str())?;
            if !transform_cells(&mut wb, sheet, range, edit)? && pending.is_none() {
                return Err("No visible text changed".into());
            }
        } else {
            fill_series(&mut wb, sheet, range)?;
        }
        gridcraft_calc::Calc::new().recalc_all(&mut wb);
        return write(&wb);
    }
    if let Some(dest) = targets {
        let function = super::grid::aggregate_name(request.get("function"))?;
        let sh = wb.sheet(sheet).unwrap();
        let area = range.union(&dest);
        if (area.start.row..=area.end.row).any(|i| sh.is_row_hidden(i)) ||
            (area.start.col..=area.end.col).any(|i| sh.is_col_hidden(i)) {
            return Err("Totals require visible cells".into());
        }
        if dest.iter().any(|at| sh.cell_pictures.contains_key(&at) ||
            sh.cell(at).is_some_and(|c| c.formula.is_some() || c.py.is_some() ||
                c.value != gridcraft_core::Value::Empty)) {
            return Err("Totals destination is occupied".into());
        }
        let sh = wb.sheet_mut(sheet).unwrap();
        for at in dest.iter() {
            let source = if at.row > range.end.row {
                RangeRef::new(CellRef::new(range.start.row, at.col), CellRef::new(range.end.row, at.col))
            } else {
                RangeRef::new(CellRef::new(at.row, range.start.col), CellRef::new(at.row, range.end.col))
            };
            let formula = gridcraft_model::Formula::new(&format!("={function}({})",source.a1()));
            let style = sh.style_id(at);
            sh.set_cell(at, gridcraft_model::Cell { style, ..gridcraft_model::Cell::formula(formula) });
        }
        gridcraft_calc::Calc::new().recalc_all(&mut wb);
        return write(&wb);
    }
    let mut params = json!({"sheet": sheet, "range": range.a1()});
    let deduplicate = request["action"] == "remove_duplicates";
    let command = if deduplicate {
        let header = request["header"].as_bool().ok_or("Missing header choice")?;
        if range.height() < 2 + u32::from(header) {
            return Err("Select at least two data rows".into());
        }
        params["header"] = json!(header);
        "data.removeDuplicates"
    } else {
        match request["direction"].as_str() {
            Some("down") if range.height() > 1 => "edit.fillDown",
            Some("up") if range.height() > 1 => "edit.fillUp",
            Some("right") if range.width() > 1 => "edit.fillRight",
            Some("left") if range.width() > 1 => "edit.fillLeft",
            _ => return Err("Select the source and at least one destination row or column".into()),
        }
    };
    if deduplicate {
        let sh = wb.sheet(sheet).unwrap();
        // The engine compacts cells verbatim. Moving formulas would leave stale relative references.
        if (range.start.row..=range.end.row).any(|i| sh.is_row_hidden(i)) ||
            (range.start.col..=range.end.col).any(|i| sh.is_col_hidden(i)) ||
            range.iter().any(|at| sh.cell(at).is_some_and(|c| c.formula.is_some()) || sh.cell_pictures.contains_key(&at)) {
            return Err("Duplicate removal requires visible values only".into());
        }
    }
    let mut session = command_session(wb, sheet, active)?;
    let result = session.execute(command, params).map_err(|e| e.to_string())?;
    if deduplicate && result["removed"] == 0 {
        return Err("No duplicate rows found".into());
    }
    let doc = session.doc_mut().map_err(|e| e.to_string())?;
    if deduplicate || pending.is_some() {
        gridcraft_calc::Calc::new().recalc_all(std::sync::Arc::make_mut(&mut doc.wb));
    }
    write(&doc.wb)
}

fn transform_cells(
    wb: &mut Workbook, sheet: usize, range: RangeRef, edit: super::text_edit::TextEdit,
) -> Result<bool, String> {
    use gridcraft_core::Value;
    let sh = wb.sheet_mut(sheet).unwrap();
    let mut changed = false;
    for at in range.iter() {
        if sh.is_row_hidden(at.row) || sh.is_col_hidden(at.col) || sh.cell_pictures.contains_key(&at) {
            continue;
        }
        let Some(cell) = sh.cell(at) else { continue };
        if cell.formula.is_some() || cell.py.is_some() { continue; }
        let Value::Text(text) = &cell.value else { continue };
        let mut output = String::with_capacity(text.len());
        edit.start(text, 0..text.len()).append(text, 0, &mut output);
        if output == text.as_ref() { continue; }
        if output.len() > 65535 || output.encode_utf16().count() > 32767 {
            return Err("Cell text too long".into());
        }
        // Keep literal identifiers and strings beginning with '=' as text.
        sh.set_value(at, if output.is_empty() { Value::Empty } else { Value::text(output) });
        changed = true;
    }
    Ok(changed)
}

// A single seed means +1. A second seed supplies the step, including negatives.
fn fill_series(wb: &mut Workbook, sheet: usize, range: RangeRef) -> Result<(), String> {
    use gridcraft_core::Value;
    let sh = wb.sheet_mut(sheet).unwrap();
    if (range.width() != 1 && range.height() != 1) || range.start == range.end
        || range.iter().any(|at| sh.is_row_hidden(at.row) || sh.is_col_hidden(at.col)
            || sh.cell_pictures.contains_key(&at)
            || sh.cell(at).is_some_and(|c| c.formula.is_some() || c.py.is_some())) {
        return Err("Series requires a visible line of plain cells".into());
    }
    let mut cells = range.iter();
    let number = |at| match sh.cell(at).map(|c| &c.value) {
        Some(Value::Number(n)) if n.is_finite() => Ok(Some(*n)),
        None | Some(Value::Empty) => Ok(None),
        _ => Err("Invalid series seed"),
    };
    let first = number(cells.next().unwrap())?.ok_or("Invalid series seed")?;
    let second_at = cells.next().unwrap();
    let second = number(second_at)?;
    let step = second.map_or(1.0, |n| n - first);
    let mut destinations = second.is_none().then_some(second_at).into_iter().chain(cells).peekable();
    if destinations.peek().is_none() {
        return Err("Series destination is occupied".into());
    }
    for (i, at) in destinations.enumerate() {
        if sh.cell(at).is_some_and(|c| c.value != Value::Empty) {
            return Err("Series destination is occupied".into());
        }
        let offset = i + 1 + usize::from(second.is_some());
        let next = step.mul_add(offset as f64, first);
        if !next.is_finite() { return Err("Invalid series seed".into()); }
        let style = sh.style_id(at);
        sh.set_cell(at, gridcraft_model::Cell::styled(Value::number(next), style));
    }
    Ok(())
}

fn check_area(wb: &Workbook, sheet: usize, range: RangeRef) -> Result<(), String> {
    let sh = wb.sheet(sheet).unwrap();
    if sh.merges.iter().any(|r| r.intersects(&range)) ||
        sh.tables.iter().any(|t| t.range.intersects(&range)) {
        return Err("Fill requires an unmerged range outside Excel tables".into());
    }
    if sh.spill_ranges.values().any(|r| r.intersects(&range)) ||
        sh.cells.iter().any(|(at, c)| c.formula.as_ref().is_some_and(|f|
            f.array.is_some_and(|r| r.intersects(&range)) ||
            f.dynamic && range.contains_range(&RangeRef::cell(at)))) {
        return Err("Array and spilled formula ranges cannot be filled in this preview".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use gridcraft_core::Value;
    use gridcraft_model::{Cell, Formula};
    use gridcraft_model::style::Style;
    use crate::grid::{ac_xlsx_set_cell, workbook};

    fn at(s: &str) -> CellRef { CellRef::parse(s).unwrap() }
    fn invoke(bytes: &[u8], mut req: Json) -> Result<Vec<u8>, String> {
        if req.get("action").is_none() { req["action"] = json!("fill_range"); }
        req["sheet"] = json!(0);
        if req.get("address").is_none() { req["address"] = json!("B1"); }
        let text = req.to_string();
        let r = ac_xlsx_set_cell(bytes.as_ptr(), bytes.len(), text.as_ptr(), text.len());
        let out = unsafe { std::slice::from_raw_parts(r.ptr, r.len) }.to_vec();
        let status = r.status; crate::ac_result_free(r);
        if status == 0 { Ok(out) } else { Err(String::from_utf8_lossy(&out).into_owned()) }
    }
    fn source() -> Workbook {
        let mut wb = Workbook::new();
        let mut style = Style::default(); style.font.bold = true;
        let id = wb.styles.intern(style);
        let sh = wb.sheet_mut(0).unwrap();
        for (address, value) in [("A1", 10.0), ("A2", 20.0), ("A3", 30.0), ("C2", 123.0)] {
            sh.set_value(at(address), Value::number(value));
        }
        sh.set_cell(at("B1"), Cell::styled(Value::text("original"), id));
        wb
    }
    #[test]
    fn text_edits_preserve_literal_values_styles_and_formulas() {
        let mut wb = source();
        let sh = wb.sheet_mut(0).unwrap();
        sh.set_value(at("B2"), Value::text("  =1+2  "));
        sh.set_value(at("B3"), Value::text(" 00123 "));
        sh.set_cell(at("C1"), Cell::formula(Formula::new("=A1+2")));
        let raw = write(&wb).unwrap();
        let out = invoke(&raw, json!({"action":"transform_text","mode":"spaces","range":"A1:C3",
            "value":"  аБв   гД\u{a0}е  "})).unwrap();
        let book = workbook(&out).unwrap();
        let sh = book.sheet(0).unwrap();
        assert_eq!(sh.cell(at("B1")).unwrap().value, Value::text("аБв гД\u{a0}е"));
        assert!(book.styles.get(sh.style_id(at("B1"))).font.bold);
        assert_eq!(sh.cell(at("B2")).unwrap().value, Value::text("=1+2"));
        assert!(sh.cell(at("B2")).unwrap().formula.is_none());
        assert_eq!(sh.cell(at("B3")).unwrap().value, Value::text("00123"));
        assert_eq!(sh.cell(at("A1")).unwrap().value, Value::number(10.0));
        assert!(sh.cell(at("C1")).unwrap().formula.is_some());
        let upper = invoke(&out, json!({"action":"transform_text","mode":"upper","range":"B1:B3"})).unwrap();
        assert_eq!(workbook(&upper).unwrap().sheet(0).unwrap().cell(at("B1")).unwrap().value, Value::text("АБВ ГД\u{a0}Е"));
        assert!(invoke(&out, json!({"action":"transform_text","mode":"upper","range":"A1:A2"})).is_err());
        assert!(invoke(&out, json!({"action":"transform_text","mode":"invalid","range":"B1:B2"})).is_err());
    }
    #[test]
    fn number_series_uses_pending_input_and_keeps_style_after_reopen() {
        let mut wb = source();
        let sh = wb.sheet_mut(0).unwrap();
        let style = sh.style_id(at("B1"));
        sh.set_cell(at("B3"), Cell::styled(Value::Empty, style));
        sh.set_value(at("B2"), Value::number(1.5));
        let raw = write(&wb).unwrap();
        let out = invoke(&raw, json!({"action":"number_series","range":"B1:B5","value":"2,5"})).unwrap();
        let book = workbook(&out).unwrap();
        let sh = book.sheet(0).unwrap();
        assert_eq!(sh.cell(at("B5")).unwrap().value, Value::number(-1.5));
        assert!(book.styles.get(sh.style_id(at("B3"))).font.bold);
        let row = invoke(&raw, json!({"action":"number_series","range":"D1:G1","address":"D1","value":"7"})).unwrap();
        assert_eq!(workbook(&row).unwrap().sheet(0).unwrap().cell(at("G1")).unwrap().value, Value::number(10.0));
    }
    #[test]
    fn number_series_rejects_occupied_and_non_linear_ranges() {
        let raw = write(&source()).unwrap();
        for range in ["A1:A4", "A1:B2", "A1:A2", "A1", "B1:B4", "D1:D3"] {
            assert!(invoke(&raw, json!({"action":"number_series","range":range})).is_err());
        }
        assert!(invoke(&raw, json!({"action":"number_series","range":"B1:B4","value":"=1+1"})).is_err());
    }
    #[test]
    fn range_totals_save_formulas_and_never_overwrite() {
        let original = write(&source()).unwrap();
        let mut request = json!({"action":"range_totals","range":"A1:B3","axis":"columns","value":"15"});
        let out = invoke(&original, request.clone()).unwrap();
        let saved = workbook(&out).unwrap();
        let sh = saved.sheet(0).unwrap();
        assert_eq!(sh.input_text(at("A4")), "=SUM(A1:A3)");
        assert_eq!(sh.input_text(at("B4")), "=SUM(B1:B3)");
        assert_eq!(sh.value(at("A4")), Value::number(60.));
        assert_eq!(sh.value(at("B4")), Value::number(15.));
        request["axis"]=json!("rows");
        assert_eq!(invoke(&original,request.clone()).unwrap_err(),"Totals destination is occupied");
        request["range"]=json!("A1:B1");
        for (func,expected) in [("MEDIAN",12.5),("PRODUCT",150.),("COUNTA",2.)] {
            request["function"]=json!(func);
            let out = invoke(&original,request.clone()).unwrap();
            let saved=workbook(&out).unwrap();
            assert_eq!(saved.sheet(0).unwrap().value(at("C1")), Value::number(expected));
        }
        request["function"]=json!("FOO");
        assert!(invoke(&original,request).is_err());
        for (range,axis) in [("XFD1:XFD2","rows"),("A1048576:B1048576","columns")] {
            assert!(invoke(&original,json!({"action":"range_totals","range":range,"axis":axis})).is_err());
        }
    }

    #[test]
    fn down_and_right_rebase_mixed_references_and_keep_format_on_saved_xlsx() {
        let mut wb = source();
        wb.sheet_mut(0).unwrap().set_cell(at("D1"), Cell::formula(Formula::new("=SUM(B1:B3)")));
        let original = write(&wb).unwrap();
        let out = invoke(&original, json!({"range":"B1:B3", "direction":"down", "value":"=A1+$A$1+A$1+$A1"})).unwrap();
        let saved = workbook(&out).unwrap(); let sh = saved.sheet(0).unwrap();
        assert_eq!(sh.input_text(at("B2")), "=A2+$A$1+A$1+$A2");
        assert_eq!(sh.input_text(at("B3")), "=A3+$A$1+A$1+$A3");
        assert_eq!(sh.value(at("B3")), Value::number(80.0));
        assert_eq!(sh.value(at("D1")), Value::number(180.0));
        assert!(saved.styles.get(sh.style_id(at("B3"))).font.bold);
        assert_eq!(sh.value(at("C2")), Value::number(123.0));
        assert_eq!(workbook(&original).unwrap().sheet(0).unwrap().input_text(at("B1")), "original");
        let out = invoke(&write(&source()).unwrap(), json!({"range":"B1:D1", "direction":"right", "value":"=A1+$A$1+A$1+$A1"})).unwrap();
        let saved = workbook(&out).unwrap(); let sh = saved.sheet(0).unwrap();
        assert_eq!(sh.input_text(at("C1")), "=B1+$A$1+B$1+$A1");
        assert_eq!(sh.value(at("D1")), Value::number(220.0));
        assert!(saved.styles.get(sh.style_id(at("D1"))).font.bold);
    }
    #[test]
    fn reverse_fill_rebases_from_the_last_row_or_column() {
        let original = write(&source()).unwrap();
        for (direction, range, address, value) in [
            ("up", "B1:B3", "B3", "=A3+$A$1"),
            ("left", "B1:D1", "D1", "=C1+$A$1"),
        ] {
            let out = invoke(&original, json!({"range":range, "direction":direction, "address":address, "value":value})).unwrap();
            let saved = workbook(&out).unwrap();
            let sh = saved.sheet(0).unwrap();
            assert_eq!(sh.input_text(at("B1")), "=A1+$A$1");
            assert_eq!(sh.value(at("B1")), Value::number(20.0));
        }
    }
    #[test]
    fn duplicate_removal_keeps_first_displayed_row_header_and_neighbors() {
        let mut wb = source();
        let sh = wb.sheet_mut(0).unwrap();
        for (row, label, number) in [(1,"Name",1.),(2,"Name",1.),(3,"NAME",1.),(4,"Name",2.)] {
            sh.set_value(at(&format!("A{row}")), Value::text(label));
            sh.set_value(at(&format!("B{row}")), Value::number(number));
        }
        let req = json!({"action":"remove_duplicates","range":"A1:B4","header":true});
        let original = write(&wb).unwrap();
        let saved = workbook(&invoke(&original, req.clone()).unwrap()).unwrap();
        let sh = saved.sheet(0).unwrap();
        assert_eq!(sh.value(at("A2")), Value::text("Name"));
        assert_eq!(sh.value(at("B3")), Value::number(2.));
        assert!(sh.cell(at("B4")).is_none());
        assert_eq!(sh.value(at("C2")), Value::number(123.));
        let unique = json!({"action":"remove_duplicates","range":"A1:B3","header":true});
        assert_eq!(invoke(&write(&saved).unwrap(), unique).unwrap_err(), "No duplicate rows found");
        let mut draft = req.clone();
        draft["value"] = json!("=A1");
        assert!(invoke(&original, draft).is_err());
        wb.sheet_mut(0).unwrap().rows.entry(2).or_default().hidden = true;
        assert!(invoke(&write(&wb).unwrap(), req).is_err());
    }
    #[test]
    fn fill_keeps_filtered_rows_and_the_saved_filter() {
        let mut wb = source(); let sh = wb.sheet_mut(0).unwrap();
        for (address, text) in [("A1","Name"), ("B1","Value"), ("A2","keep"), ("A3","hide"), ("A4","keep")] {
            sh.set_value(at(address), Value::text(text));
        }
        sh.set_value(at("B2"), Value::number(7.0));
        sh.set_value(at("B3"), Value::number(99.0));
        let filtered = crate::grid_filter::edit(wb, 0, &json!({"range":"A1:B4","column":"A","values":["keep"]})).unwrap();
        let out = invoke(&filtered, json!({"address":"B2","range":"B2:B4","direction":"down"})).unwrap();
        let saved = workbook(&out).unwrap(); let sh = saved.sheet(0).unwrap();
        assert_eq!(sh.value(at("B3")), Value::number(99.0));
        assert_eq!(sh.value(at("B4")), Value::number(7.0));
        assert!(sh.is_row_filtered(2)); assert!(sh.autofilter.is_some());
    }
    #[test]
    fn invalid_protected_merged_array_and_table_ranges_are_refused() {
        let original = write(&source()).unwrap();
        for req in [json!({"range":"A1:A4097","direction":"down"}),
                    json!({"range":"A1","direction":"down"}),
                    json!({"range":"A1:A3","direction":"right"}),
                    json!({"range":"A1:A3","direction":"left"}),
                    json!({"range":"A1:A3","direction":"down","value":"outside"})] {
            assert!(invoke(&original, req).is_err());
        }
        for workbook_lock in [true, false] {
            let mut wb = source();
            if workbook_lock { wb.protected_structure = true; }
            else { wb.sheet_mut(0).unwrap().protection = Some(Default::default()); }
            assert!(invoke(&write(&wb).unwrap(), json!({"range":"B1:B3","direction":"down"})).is_err());
        }
        let area = RangeRef::parse("B1:B3").unwrap();
        let mut wb = source(); wb.sheet_mut(0).unwrap().merges.push(area);
        assert!(invoke(&write(&wb).unwrap(), json!({"range":"B1:B3","direction":"down"})).is_err());
        for dynamic in [true, false] {
            let mut wb = source(); let mut f = Formula::new("=1");
            f.dynamic = dynamic; if !dynamic { f.array = Some(area); }
            wb.sheet_mut(0).unwrap().set_cell(at("B1"), Cell::formula(f));
            assert!(edit(wb, 0, "B1", &json!({"range":"B1:B3","direction":"down"})).is_err());
        }
        let mut session = command_session(source(), 0, at("A1")).unwrap();
        session.execute("insert.table", json!({"range":"A1:B3","header":true,"name":"Data"})).unwrap();
        assert!(invoke(&write(&session.doc().unwrap().wb).unwrap(), json!({"range":"B1:B3","direction":"down"})).is_err());
    }
}
