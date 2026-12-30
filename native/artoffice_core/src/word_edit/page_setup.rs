use super::{Arc, Block, Document, J};
use wordcraft_doc::SectionProps;

fn apply(section: &mut SectionProps, j: &J) -> Result<(), String> {
    match j["option"].as_str() {
        Some("orientation") => {
            let landscape = j["value"].as_bool().ok_or("Missing orientation")?;
            if landscape != section.landscape {
                std::mem::swap(&mut section.page_w, &mut section.page_h);
                section.landscape = landscape;
            }
        }
        Some("size") => {
            let (w,h) = match j["value"].as_str() {
                Some("A4") => (595.3, 841.9),
                Some("A5") => (419.55, 595.3),
                Some("Letter") => (612.0, 792.0),
                _ => return Err("Invalid page size".into()),
            };
            (section.page_w, section.page_h) = if section.landscape { (h,w) } else { (w,h) };
        }
        Some("margin") => {
            let mm = j["value"].as_u64().filter(|n| matches!(n, 10 | 15 | 20 | 25 | 30))
                .ok_or("Invalid margins")?;
            let points = mm as f32 * 72.0 / 25.4;
            section.margin_left = points;
            section.margin_right = points;
            section.margin_top = points;
            section.margin_bottom = points;
        }
        Some("columns") => {
            let count = j["value"].as_u64().filter(|n| (1..=3).contains(n))
                .ok_or("Invalid column count")?;
            section.columns.count = count as u32;
            section.columns.widths.clear();
            if count == 1 { section.columns.separator = false; }
        }
        _ => return Err("Invalid page option".into()),
    }
    let columns = &section.columns;
    let width = section.page_w - section.margin_left - section.margin_right - section.gutter;
    let height = section.page_h - section.margin_top.abs() - section.margin_bottom.abs();
    let required = if columns.widths.is_empty() {
        let n = columns.count.max(1) as f32;
        n * 36.0 + (n - 1.0) * columns.space
    } else {
        columns.widths.iter().enumerate().map(|(i, &(w, space))|
            if i + 1 == columns.widths.len() { w } else { w + space }).sum()
    };
    if height < 36.0 || width + 0.1 < required {
        return Err("Not enough space for page settings".into());
    }
    Ok(())
}

pub(super) fn edit(doc: &mut Document, j: &J) -> Result<(), String> {
    apply(&mut doc.last_section, j)?;
    for block in &mut doc.body {
        if block.as_para().is_some_and(|p| p.section.is_some())
            && let Block::Para(p) = Arc::make_mut(block)
            && let Some(section) = p.section.as_mut() {
                apply(section, j)?;
                p.touch();
            }
    }
    Ok(())
}
