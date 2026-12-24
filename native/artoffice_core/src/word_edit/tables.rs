use super::{Arc, Block, Document, J, Paragraph, editable, json, replace_text};
use wordcraft_doc::{Table, props::VMerge};

const MAX_ROWS: usize = 100;
const MAX_COLS: usize = 16;
const MAX_CELLS: usize = 512;
const MAX_CHARS: usize = 4096;

fn fits(rows: usize, cols: usize) -> bool {
    (1..=MAX_ROWS).contains(&rows) && (1..=MAX_COLS).contains(&cols) && rows * cols <= MAX_CELLS
}

// Structural edits require a rectangular grid with no merged or protected content.
fn simple(table: &Table) -> bool {
    let cols = table.grid.len();
    fits(table.rows.len(), cols) && table.controls.is_empty() && table.props.fmt_change.is_none() &&
        table.rows.iter().all(|row| row.controls.is_empty() && row.props.fmt_change.is_none() &&
            row.first_grid() == 0 && row.grid_after() == 0 && row.cells.len() == cols &&
            row.cells.iter().all(|cell| {
                cell.span() == 1 && cell.props.vmerge == VMerge::None &&
                cell.controls.is_empty() && cell.props.fmt_change.is_none() &&
                cell.props.merge_change.is_none() && cell.props.picture.is_none() &&
                cell.blocks.len() == 1 && cell.blocks[0].as_para().is_some_and(|p|
                    editable(p) && p.section.is_none() && p.props.fmt_change.is_none() &&
                    p.text.chars().count() <= MAX_CHARS)
            }))
}

pub(super) fn preview(table: &Table, index: usize, writable: bool, budget: &mut usize) -> J {
    let rows = table.rows.len();
    let cols = table.cols();
    let mut result = json!({"block":index,"editable":false,"text":"","rows":rows,"columns":cols});
    if !fits(rows, cols) || rows * cols > *budget {
        result["cells"] = J::Null;
        return result;
    }
    *budget -= rows * cols;
    let can_edit = writable && simple(table);
    result["tableEditable"] = json!(can_edit);
    result["addRow"] = json!(can_edit && fits(rows+1, cols));
    result["addColumn"] = json!(can_edit && fits(rows, cols+1));
    result["cells"] = J::Array(table.rows.iter().map(|row| {
        let mut cells = vec![J::Null; cols];
        let mut col = row.first_grid();
        for cell in &row.cells {
            if col >= cols { break; }
            let mut text = String::new();
            for block in &cell.blocks {
                if !text.is_empty() { text.push('\n'); }
                if let Some(p) = block.as_para() { text.push_str(&p.plain_text()); }
                else { text.push('…'); }
                if text.len() > MAX_CHARS * 4 { break; }
            }
            if let Some((at, _)) = text.char_indices().nth(MAX_CHARS) {
                text.truncate(at);
                text.push('…');
            }
            cells[col] = J::String(text);
            col += cell.span();
        }
        J::Array(cells)
    }).collect());
    result
}

pub(super) fn edit(doc: &mut Document, j: &J) -> Result<(), String> {
    let number = |key: &str| j[key].as_u64().and_then(|i| usize::try_from(i).ok())
        .ok_or_else(|| format!("Missing or invalid {key}"));
    let block = number("block")?;
    let op = j["operation"].as_str().ok_or("Missing table operation")?;
    if op == "insert" {
        let (rows, cols) = (number("rows")?, number("columns")?);
        if !fits(rows, cols) { return Err("Table size outside editing limits".into()); }
        let anchor = doc.body.get(block).and_then(|b| b.as_para()).ok_or("Missing paragraph")?;
        if !editable(anchor) { return Err("Protected paragraph".into()); }
        if doc.body.iter().filter_map(|b| b.as_table()).map(|t| t.rows.len().saturating_mul(t.cols()))
            .fold(0usize, usize::saturating_add).saturating_add(rows * cols) > 4096 {
            return Err("Document table preview limit reached".into());
        }
        doc.body.insert(block+1, Arc::new(Block::Table(Table::new(rows, cols, 432.))));
        if !matches!(doc.body.get(block+2).map(AsRef::as_ref), Some(Block::Para(_))) {
            doc.body.insert(block+2, Arc::new(Block::Para(Paragraph::new())));
        }
        return Ok(());
    }
    let Block::Table(table) = Arc::make_mut(doc.body.get_mut(block).ok_or("Missing table")?) else {
        return Err("Expected table".into());
    };
    if !simple(table) { return Err("This table is read-only".into()); }
    let (row, col) = (number("row")?, number("column")?);
    let (rows, cols) = (table.rows.len(), table.grid.len());
    if row >= rows || col >= cols { return Err("Missing table cell".into()); }
    if op == "delete_table" {
        doc.body.remove(block);
        if doc.body.is_empty() {
            doc.body.push(Arc::new(Block::Para(Paragraph::new())));
        }
        return Ok(());
    }
    let width = table.total_width();
    match op {
        "text" => {
            let text = j["text"].as_str().filter(|s| s.chars().count() <= MAX_CHARS)
                .ok_or("Invalid table cell text")?;
            let Block::Para(p) = Arc::make_mut(&mut table.rows[row].cells[col].blocks[0]) else {
                return Err("Expected paragraph in cell".into());
            };
            replace_text(p, text)?;
        }
        "add_row" if fits(rows+1, cols) => table.insert_row(row+1, row),
        "add_column" if fits(rows, cols+1) => {
            if !table.insert_col(col + 1) { return Err("Cannot insert table column".into()); }
        }
        "delete_row" if rows > 1 => table.delete_row(row),
        "delete_column" if cols > 1 => table.delete_col(col),
        _ => return Err("Unsupported table operation or size".into()),
    }
    if cols != table.grid.len() {
        let ratio = width / table.total_width();
        if !ratio.is_finite() || ratio <= 0. { return Err("Invalid table width".into()); }
        for w in &mut table.grid { *w *= ratio; }
        for cell in table.rows.iter_mut().flat_map(|r| &mut r.cells) {
            if let Some(w) = cell.props.width.as_mut() { *w *= ratio; }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn roundtrip(d: &mut Document, req: J) {
        edit(d,&req).unwrap();
        *d = wordcraft_docx::read(&wordcraft_docx::write(d).unwrap()).unwrap();
    }
    #[test]
    fn word_table_roundtrips_and_protects_content() {
        let mut doc = Document::new();
        if doc.body.is_empty() { doc.body.push(Arc::new(Block::Para(Paragraph::new()))); }
        let insert=json!({"operation":"insert","block":0,"rows":2,"columns":2});
        roundtrip(&mut doc,insert);
        let at=|op:&str| json!({"operation":op,"row":0,"column":0,"block":1});
        let text=json!({"operation":"text","row":1,"column":1,"block":1,"text":"Москва 😀"});
        roundtrip(&mut doc,text.clone());
        roundtrip(&mut doc,at("add_row"));
        roundtrip(&mut doc,at("add_column"));
        let blocks=super::super::preview(&doc);
        assert_eq!(blocks[1]["cells"][2][2],"Москва 😀");
        assert_eq!(blocks[1]["cells"][1][1],"");
        assert_eq!(blocks[2]["editable"],true);
        for op in ["delete_row","delete_column","delete_row","delete_column"] {
            roundtrip(&mut doc,at(op));
        }
        let blocks=super::super::preview(&doc);
        assert_eq!(blocks[1]["cells"],json!([["Москва 😀"]]));
        assert!((doc.body[1].as_table().unwrap().total_width()-432.).abs()<1.);
        for req in [text,at("delete_column"),at("delete_row"),json!({"operation":"insert","block":0,"rows":101,"columns":3})] {
            assert!(edit(&mut doc,&req).is_err());
        }
        let mut deleted = doc.clone();
        roundtrip(&mut deleted, at("delete_table"));
        assert!(deleted.body.iter().all(|b| b.as_table().is_none()));
        if let Block::Table(t)=Arc::make_mut(&mut doc.body[1]){
            t.rows[0].cells[0].props.vmerge=VMerge::Restart;
        }
        assert!(!simple(doc.body[1].as_table().unwrap()));
        assert!(edit(&mut doc,&at("add_row")).is_err());
    }
}
