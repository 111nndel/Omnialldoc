use super::*;
use deckcraft_model::{
    Table,
    text::{Run, RunKind},
};

const MAX_COLS: usize = 8;
const MAX_ROWS: usize = 12;
const MAX_CELL: usize = 1024;

fn valid_text(s: &str) -> bool {
    s.len() <= MAX_CELL
        && !s
            .chars()
            .any(|c| c.is_control() || matches!(c, '\u{fffe}' | '\u{ffff}'))
}

// Only plain, rectangular tables are round-trippable through the small editor.
// Keep cell styling and every run's properties when replacing its contents.
pub(super) fn editable(shape: &Shape) -> bool {
    let ShapeKind::Table(table) = &shape.kind else {
        return false;
    };
    if shape.locked
        || shape.ph.is_some()
        || table.rtl == Some(true)
        || !(1..=MAX_ROWS).contains(&table.rows.len())
        || !(1..=MAX_COLS).contains(&table.cols.len())
        || !table
            .cols
            .iter()
            .all(|v| v.is_finite() && *v > 0.0 && *v <= 1e6)
    {
        return false;
    }
    table.rows.iter().all(|row| {
        row.height.is_finite()
            && row.height > 0.0
            && row.height <= 1e6
            && row.cells.len() == table.cols.len()
            && row.cells.iter().all(|cell| {
                !cell.is_covered()
                    && cell.grid_span == 1
                    && cell.row_span == 1
                    && cell.vertical.is_none()
                    && cell.text.paragraphs.len() <= 1
                    && cell.text.paragraphs.iter().all(|para| {
                        para.runs.len() <= 1
                            && para.runs.iter().all(|run| {
                                matches!(run.kind, RunKind::Text)
                                    && run.props.link.is_none()
                                    && run.props.hover.is_none()
                                    && valid_text(&run.text)
                            })
                    })
            })
    })
}

pub(super) fn preview(shape: &Shape, budget: &mut usize) -> Option<J> {
    let ShapeKind::Table(t) = &shape.kind else {
        return None;
    };
    if !editable(shape) {
        return None;
    }
    let mut bytes = 0;
    let mut rows = Vec::new();
    for row in &t.rows {
        let mut cells = Vec::new();
        for cell in &row.cells {
            let value = cell.text.text();
            bytes += value.len() + 4;
            if bytes > *budget || bytes > MAX_SLIDE_TEXT_BYTES {
                return None;
            }
            cells.push(value);
        }
        rows.push(cells);
    }
    *budget -= bytes;
    Some(
        json!({"cells":rows,"widths":t.cols,"heights":t.rows.iter().map(|r|r.height).collect::<Vec<_>>(),
        "header":t.first_row,"banded":t.band_row}),
    )
}

pub(super) fn resize(t: &mut Table, w: f64, h: f64) {
    let sx = w / t.cols.iter().sum::<f64>();
    let sy = h / t.rows.iter().map(|r| r.height).sum::<f64>();
    for col in &mut t.cols {
        *col *= sx
    }
    for row in &mut t.rows {
        row.height *= sy
    }
}

fn index_arg(v: &J) -> Result<usize, String> {
    v.as_u64()
        .and_then(|i| usize::try_from(i).ok())
        .ok_or_else(|| "Invalid object index".into())
}

pub(super) fn apply(p: &mut Presentation, i: usize, v: &J, insert: bool) -> Result<(), String> {
    let source = v["cells"]
        .as_array()
        .filter(|a| (1..=MAX_ROWS).contains(&a.len()))
        .ok_or("Invalid table height")?;
    let cols = source[0]
        .as_array()
        .map(Vec::len)
        .filter(|n| (1..=MAX_COLS).contains(n))
        .ok_or("Invalid table width")?;
    let mut bytes = 0;
    let mut values = Vec::new();
    for row in source {
        for cell in row
            .as_array()
            .filter(|a| a.len() == cols)
            .ok_or("Ragged table")?
        {
            let s = cell
                .as_str()
                .filter(|s| valid_text(s))
                .ok_or("Invalid table cell")?;
            bytes += s.len() + 4;
            if bytes > MAX_SLIDE_TEXT_BYTES {
                return Err("Table too large".into());
            }
            values.push(s);
        }
    }
    let slide = p.slides.get(i).ok_or("Missing slide")?;
    let pos = if insert {
        if slide.shapes.len() >= MAX_PREVIEW_SHAPES {
            return Err("Slide is full".into());
        }
        let (w, h) = (p.slide_size.width, p.slide_size.height);
        let width = w * 0.84;
        let height = (h * 0.105 * source.len() as f64).min(h * 0.80);
        if !(1.0..=1e6).contains(&width) || !(1.0..=1e6).contains(&height) {
            return Err("Invalid slide size".into());
        }
        let id = p.alloc_id().ok_or("No free shape identifier")?;
        let shapes = &mut Arc::make_mut(&mut p.slides[i]).shapes;
        shapes.push(Shape {
            id: ShapeId(id),
            name: format!("Table {id}"),
            kind: ShapeKind::Table(Table::new(
                source.len(),
                cols,
                width,
                height / source.len() as f64,
            )),
            xfrm: Some(Xfrm::new(
                (w - width) / 2.0,
                (h - height) / 2.0,
                width,
                height,
            )),
            ..Default::default()
        });
        shapes.len() - 1
    } else {
        let id = index_arg(&v["shape"])?;
        slide
            .shapes
            .iter()
            .take(MAX_PREVIEW_SHAPES)
            .position(|s| s.id.0 as usize == id && editable(s))
            .ok_or("Table not editable")?
    };
    let shape = &mut Arc::make_mut(&mut p.slides[i]).shapes[pos];
    let ShapeKind::Table(table) = &mut shape.kind else {
        return Err("Missing table".into());
    };
    if table.rows.len() != source.len() || table.cols.len() != cols {
        return Err("Table size changed".into());
    }
    for (cell, s) in table
        .rows
        .iter_mut()
        .flat_map(|row| &mut row.cells)
        .zip(values)
    {
        if cell.text.text() == s {
            continue;
        }
        if let Some(para) = cell.text.paragraphs.first_mut() {
            if let Some(run) = para.runs.first_mut() {
                run.text = s.to_owned()
            } else {
                para.runs.push(Run::new(s))
            }
        } else {
            cell.text.paragraphs = TextBody::from_text(s).paragraphs
        }
    }
    Ok(())
}

// Reuse the embedded part by ID. Copy no links, click actions or animations.
pub(super) fn reuse(p: &mut Presentation, i: usize, v: &J) -> Result<(), String> {
    if p.slides
        .get(i)
        .is_none_or(|s| s.shapes.len() >= MAX_PREVIEW_SHAPES)
    {
        return Err("Missing or full slide".into());
    }
    let src = index_arg(&v["source"])?;
    let id = index_arg(&v["shape"])?;
    let image = index_arg(&v["imageId"])?;
    let shape = p
        .slides
        .get(src)
        .and_then(|s| {
            s.shapes
                .iter()
                .take(MAX_PREVIEW_SHAPES)
                .find(|s| s.id.0 as usize == id && !s.locked)
        })
        .ok_or("Source picture not available")?;
    let media_id = media::picture_id(shape)
        .filter(|m| m.0 as usize == image)
        .ok_or("Missing picture")?;
    let item = p
        .media
        .iter()
        .find(|m| m.id == media_id)
        .filter(|m| media::previewable(m))
        .ok_or("Unknown picture")?;
    media::raster(item)?;
    let r = shape.xfrm.ok_or("Missing picture dimensions")?;
    let fill = match &shape.kind {
        ShapeKind::Picture { fill } => fill.clone(),
        _ => deckcraft_model::style::PictureFill {
            media: media_id,
            ..Default::default()
        },
    };
    let (w, h) = (p.slide_size.width, p.slide_size.height);
    if ![w, h, r.w, r.h].iter().all(|v| (1.0..=1e6).contains(v)) {
        return Err("Invalid picture size".into());
    }
    let scale = (0.8 * w / r.w).min(0.8 * h / r.h).min(1.0);
    let (sw, sh) = (r.w * scale, r.h * scale);
    let id = p.alloc_id().ok_or("Missing picture id")?;
    Arc::make_mut(&mut p.slides[i]).shapes.push(Shape {
        id: ShapeId(id),
        name: format!("Picture {id}"),
        kind: ShapeKind::Picture { fill },
        xfrm: Some(Xfrm::new((w - sw) / 2.0, (h - sh) / 2.0, sw, sh)),
        ..Default::default()
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::super::tests::{bytes, edit};
    use super::*;

    #[test]
    fn native_table_round_trip_resize_edit_and_reject_ragged() {
        let doc = bytes(ac_pptx_create(std::ptr::null(), 0));
        let out = edit(
            &doc,
            json!({"action":"add_table","slide":0,"cells":[["Цена","Шт"],["€","2"]]}),
        );
        let mut p = load(&out).unwrap();
        let shape = p.slides[0].shapes.last().unwrap();
        let id = shape.id.0;
        assert_eq!(preview(shape, &mut 8192).unwrap()["cells"][0][0], "Цена");
        assert!(apply(&mut p, 0, &json!({"cells":[["a","b"],["c"]]}), true).is_err());
        assert!(apply(&mut p, 0, &json!({"shape":id,"cells":[["new"]]}), false).is_err());
        let out = edit(
            &out,
            json!({"action":"edit_table","shape":id,"slide":0,"cells":[["Цена","Шт"],["€","30"]]}),
        );
        let out = edit(
            &out,
            json!({"action":"transform_shape","shape":id,"slide":0,"x":1,"y":1,"w":300,"h":104}),
        );
        let p = load(&out).unwrap();
        let t = preview(p.slides[0].shapes.last().unwrap(), &mut 8192).unwrap();
        assert_eq!(t["cells"][1][1], "30");
        assert!((t["widths"][0].as_f64().unwrap() - 150.).abs() < 0.1);
        assert!((t["heights"][1].as_f64().unwrap() - 52.).abs() < 0.1);
    }
    #[test]
    fn picture_reuse_is_local_and_shares_one_part() {
        let mut req = crate::pictures::sample();
        req["slide"] = json!(0);
        let doc = edit(&bytes(ac_pptx_create(std::ptr::null(), 0)), req);
        let doc = edit(&doc, json!({"action":"add_slide","text":"Slide 2"}));
        let mut p = load(&doc).unwrap();
        let src = p.slides[0].shapes.last().unwrap();
        let req = json!({"action":"reuse_picture","slide":1,"shape":src.id.0,"source":0,"imageId":media::picture_id(src).unwrap().0});
        assert!(
            reuse(
                &mut p,
                1,
                &json!({"source":0,"shape":req["shape"],"imageId":9999})
            )
            .is_err()
        );
        let out = edit(&doc, req);
        let p = load(&out).unwrap();
        assert_eq!(p.media.len(), 1);
        assert!(media::picture_id(p.slides[1].shapes.last().unwrap()).is_some());
    }
}
