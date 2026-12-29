use super::{Document, J, Meta, NewAnnotation, Page, Shape, Style, add_annotation};

/// The viewer sends normalized top-left display coordinates. PDF annotations are
/// in user space, including crop origin, clockwise rotation and the page unit.
pub(super) fn draw(doc: &mut Document, page: &Page, index: usize, drawing: &J)
    -> Result<(), String>
{
    let (width, height) = page.display_size(doc);
    let [a,b,c,d,e,f] = page.view_matrix(doc);
    let unit = page.user_unit(doc);
    let input = drawing["strokes"].as_array().filter(|v| (1..=128).contains(&v.len()))
        .ok_or("Expected 1 to 128 strokes")?;
    let mut budget = 8192usize;
    let mut strokes = Vec::with_capacity(input.len());
    for line in input {
        let points = line.as_array().filter(|v| v.len() >= 2 && v.len() <= budget)
            .ok_or("Invalid PDF stroke length")?;
        budget -= points.len();
        let mut stroke = Vec::with_capacity(points.len());
        for point in points {
            let axis = |i: usize| point[i].as_f64().filter(|n| (0.0..=1.0).contains(n))
                .ok_or("Point outside PDF page");
            let x = width * axis(0)?;
            let y = height * (1.0 - axis(1)?);
            stroke.push([a*x + c*y + e, b*x + d*y + f]);
        }
        if stroke.iter().all(|p| *p == stroke[0]) { return Err("Empty stroke".into()); }
        strokes.push(stroke);
    }
    let shape = match drawing["pen"].as_str() {
        Some("ink" | "mark") => Shape::Ink { strokes },
        Some("highlight") => Shape::FreehandHighlight { strokes },
        Some("signature") => Shape::Signature { strokes },
        _ => return Err("Unknown PDF pen".into()),
    };
    let mut style = Style::default_for(&shape);
    style.width /= unit;
    let annotation = NewAnnotation {
        page: index, style, shape, contents: String::new(), author: String::new(),
    };
    add_annotation(doc, &annotation, &Meta::default()).map_err(|e| e.to_string())?;
    Ok(())
}
