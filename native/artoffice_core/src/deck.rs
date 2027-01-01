//! DeckCraft PPTX preview and editing through the native core.
use std::sync::Arc;

mod media;
mod tables;
mod design;
mod formatting;
use deckcraft_model::{
    defaults, ColorRef, Fill, Geom, LayoutType, Presentation, Rgba, Shape, ShapeId, ShapeKind,
    SlideId, TextBody, Xfrm,
};
use serde_json::{json, Value as J};
use super::{AcResult, decode, protect, MAX_INPUT_BYTES, MAX_TEXT_BYTES};

const MAX_SLIDE_TEXT_BYTES: usize = 64 * 1024;
const NOTES_PREVIEW_BYTES: usize = 2 * 1024 * 1024;
const MAX_PREVIEW_SHAPES: usize = 120;
const MAX_EDITABLE_SLIDES: usize = 256;

fn load(bytes: &[u8]) -> Result<Presentation, String> {
    deckcraft_pptx::import(bytes).map_err(|e| format!("PPTX read failed: {e}"))
}
pub(super) fn save(p: &Presentation) -> Result<Vec<u8>, String> {
    let problems = p.validate();
    if !problems.is_empty() {
        return Err(format!("PPTX model inconsistency: {}",problems.join("; ")));
    }
    deckcraft_pptx::export(p).map_err(|e| format!("PPTX write failed: {e}"))
}
fn decode_request<'a>(ptr:*const u8, n:usize)->Result<&'a str,String>{
    std::str::from_utf8(decode(ptr,n,MAX_TEXT_BYTES)?)
      .map_err(|_|"Invalid edit request UTF-8".to_string())
}
fn add_text(p: &mut Presentation, index:usize, text:&str, is_title:bool)->Result<u32,String>{
    if text.len()>MAX_SLIDE_TEXT_BYTES {return Err("Text exceeds 64 KiB".into())}
    if index>=p.slides.len(){return Err("Slide index out of bounds".into())}
    if p.slides[index].shapes.len()>=5000 {return Err("Slide contains too many shapes".into())}
    let id=p.alloc_id().ok_or("No free shape identifier")?;
    let w=p.slide_size.width;
    let h=p.slide_size.height;
    let shape=Shape {
        id: ShapeId(id),
        name: if is_title {"Title"} else {"Text Box"}.into(),
        text: Some(TextBody::from_text(text)),
        text_box: true,
        xfrm:Some(if is_title {
            Xfrm::new(w*0.08,h*0.1,w*0.83,h*0.18)
        } else {
            Xfrm::new(w*0.08,h*0.31,w*0.82,h*0.49)
        }),
        ..Default::default()
    };
    Arc::make_mut(&mut p.slides[index]).shapes.push(shape);
    Ok(id)
}
#[unsafe(no_mangle)]
pub extern "C" fn ac_pptx_create(_: *const u8, _:usize)->AcResult {
    protect(||save(&Presentation::default()))
}

fn replace_body(body: &mut TextBody, plan: &mut super::text_edit::Replacement<'_>) -> Result<(), String> {
    use deckcraft_model::{edit, text::RunKind};
    let mut bytes = body.text().len();
    let width = plan.find.chars().count();
    for pi in 0..body.paragraphs.len() {
        let paragraph = &body.paragraphs[pi];
        // Dynamic fields and equations must not become literal display values.
        if paragraph.runs.iter().any(|r| matches!(r.kind, RunKind::Field { .. } | RunKind::Math { .. })) {
            continue;
        }
        let text = paragraph.text();
        let spans = plan.spans(&text)?;
        if spans.is_empty() { continue; }
        bytes = plan.result_len(bytes, spans.len());
        if bytes > MAX_SLIDE_TEXT_BYTES || spans.len() > 1024 {
            return Err("Too many matches; narrow the search".into());
        }
        // DeckCraft offsets are characters. Walk the UTF-8 text once and
        // replace backwards so later edits never invalidate earlier positions.
        let (mut byte, mut ch) = (0, 0);
        let positions = spans.into_iter().map(|(start, _)| {
            ch += text[byte..start].chars().count();
            byte = start;
            ch
        }).collect::<Vec<_>>();
        for start in positions.into_iter().rev() {
            let pos = (pi, start);
            let props = edit::props_at(body, (pi, start + 1));
            edit::delete(body, pos, (pi, start + width));
            if !plan.with.is_empty() {
                edit::insert(body, pos, plan.with, Some(props));
            }
        }
    }
    Ok(())
}

fn solid_rgb(fill: &Fill) -> Option<String> {
    use deckcraft_model::style::ColorBase;
    let Fill::Solid { color } = fill else { return None; };
    match &color.base {
        ColorBase::Rgb { rgb } | ColorBase::System { last: rgb, .. } => Some(format!("#{}", rgb.hex())),
        _ => None,
    }
}

fn read_fill(value: &J) -> Result<Fill, String> {
    let color = value.as_str().filter(|v| v.len() == 7 && v.starts_with('#'))
        .and_then(Rgba::from_hex).ok_or("Invalid shape color")?;
    Ok(Fill::solid(ColorRef::rgb(color)))
}

fn allow_delete(slide: &deckcraft_model::Slide) -> bool {
    slide.shapes.len() <= MAX_PREVIEW_SHAPES && slide.animations.is_empty()
        && slide.comments.is_empty() && !slide.shapes.iter().any(|s| matches!(s.kind,
            ShapeKind::Connector { .. } | ShapeKind::Group { .. } | ShapeKind::Opaque { .. }))
}

fn can_fill(shape: &Shape) -> bool {
    movable(shape) && matches!(shape.kind, ShapeKind::Shape)
}

fn movable(shape: &Shape) -> bool {
    !shape.locked
        && (matches!(shape.kind, ShapeKind::Shape | ShapeKind::Picture { .. }) || tables::editable(shape))
        && shape.xfrm.is_some_and(|rect| {
            [rect.x, rect.y, rect.w, rect.h].into_iter().all(f64::is_finite)
                && rect.w > 0.0 && rect.h > 0.0 && rect.rot == 0.0
        })
}

#[unsafe(no_mangle)]
pub extern "C" fn ac_pptx_inspect(data:*const u8,n:usize)->AcResult {
    protect(|| {
        let presentation = load(decode(data, n, MAX_INPUT_BYTES)?)?;
        let media = media::index(&presentation);
        serde_json::to_vec(&preview(&presentation, &media)).map_err(|e| e.to_string())
    })
}

fn preview(presentation: &Presentation, media: &media::MediaIndex<'_>) -> J {
    let mut slides = Vec::with_capacity(presentation.slides.len());
    let mut table_budget = 512 * 1024;
    let mut note_budget = NOTES_PREVIEW_BYTES;
    let mut style_budget = 8192;
    for (i,slide) in presentation.slides.iter().enumerate() {
        let deletable = allow_delete(slide);
        let background = match &slide.background {
            Some(deckcraft_model::Background::Fill { fill }) => solid_rgb(fill),
            _ => None,
        };
        let ctx = deckcraft_model::resolve::Ctx::for_slide(presentation, slide);
        let shapes:Vec<J>=slide.shapes.iter().take(MAX_PREVIEW_SHAPES).map(|shape|{
            let rect = shape.xfrm.or_else(|| {
                shape.ph.as_ref()?;
                Some(deckcraft_model::resolve::xfrm(ctx.as_ref()?, shape))
            }).map(|r|json!({
                "x":r.x,"y":r.y,"w":r.w,"h":r.h,
            }));
            let fill_rgb = shape.fill.as_ref().and_then(solid_rgb)
                .or_else(|| design::resolved_fill(ctx.as_ref()?, shape));
            let stroke_rgb = shape.line.as_ref().and_then(|l| l.fill.as_ref()).and_then(solid_rgb);
            let image_id = media::picture_id(shape)
                .filter(|id| media.get(id).is_some_and(|item| media::previewable(item)))
                .map(|id| id.0);
            let geometry=serde_json::to_value(&shape.geom).unwrap_or(J::Null);
            json!({
                "id":shape.id.0,
                "name":shape.name,
                "kind":shape.kind_name(),
                "geometry":geometry,
                "imageId":image_id,
                "reusable":image_id.is_some() && !shape.locked && shape.xfrm.is_some(),
                "table":tables::preview(shape, &mut table_budget),
                "fillRgb":fill_rgb,
                "strokeRgb":stroke_rgb,
                "text":shape.text.as_ref().map(|t|t.text()).unwrap_or_default(),
                "rect":rect,
                "movable":movable(shape),
                "canFill":can_fill(shape),
                "canDuplicate":movable(shape) && shape.ph.is_none(),
                "canDelete":deletable && movable(shape) && shape.ph.is_none(),
                "editableText":formatting::editable(shape),
                "textStyle":formatting::preview(ctx.as_ref(),shape,&mut style_budget),
            })
        }).collect();
        let notes = slide.notes_text();
        let notes_editable = notes.len() <= MAX_SLIDE_TEXT_BYTES && notes.len() <= note_budget;
        if notes_editable {
            note_budget -= notes.len();
        }
        slides.push(json!({
            "index":i, "id":slide.id.0, "title":slide.title(),
            "name":slide.name, "shapes":shapes, "hidden":slide.hidden,
            "layout":slide.layout.0,"graphics":slide.show_master_shapes,
            "theme":ctx.as_ref().map(|c| &c.master.theme.name),
            "entrances":design::entrances(slide),
            "transition":slide.transition.as_ref().map(|t| t.kind.as_str()),
            "durationMs":slide.transition.as_ref().map(|t| t.duration_ms),
            "hasNotes":!notes.trim().is_empty(),
            "notes":notes_editable.then_some(notes),
            "backgroundRgb":background, "customBackground":slide.background.is_some(),
            "shapeCount":slide.shapes.len(),
            "canAddShape":slide.shapes.len()<MAX_PREVIEW_SHAPES,
            "truncated":slide.shapes.len()>MAX_PREVIEW_SHAPES,
        }));
    }
    json!({
        "type":"pptx","engine":"deckcraft",
        "width":presentation.slide_size.width,"height":presentation.slide_size.height,
        "slides":slides,
        "themes":design::themes(),
        "layouts":presentation.masters.iter().flat_map(|m| m.layouts.iter().map(move |l|
            json!({"id":l.id.0,"name":l.name,"master":m.name,"theme":m.theme.name})))
            .take(256)
            .collect::<Vec<_>>(),
        "warnings":["Simplified text, rectangular graphics, direct RGB fills/strokes and position preview only. Embedded PNG/JPEG/WebP images are available in the preview; external links, groups, charts, SmartArt, fonts, animations and exact PowerPoint layout are not rendered. DOCX-like round-trip fidelity not guaranteed for complex PPTX files."]
    })
}
#[unsafe(no_mangle)]
pub extern "C" fn ac_pptx_edit(data:*const u8,n:usize, request:*const u8, req_len:usize)->AcResult {
    protect(||{
        let bytes=decode(data,n,MAX_INPUT_BYTES)?;
        let value:J=serde_json::from_str(decode_request(request,req_len)?)
            .map_err(|e|format!("Invalid PPTX edit JSON: {e}"))?;
        let action=value.get("action").and_then(J::as_str).ok_or("Missing action")?;
        let index=value.get("slide").and_then(J::as_u64).unwrap_or(0) as usize;
        let text=value.get("text").and_then(J::as_str).unwrap_or_default();
        if text.len()>MAX_SLIDE_TEXT_BYTES {return Err("Slide text exceeds 64 KiB".into())}
        let mut p=load(bytes)?;
        let add_formatted = |p:&mut Presentation, i, title| -> Result<(),String> {
            let id=ShapeId(add_text(p,i,text,title)?);
            let body=Arc::make_mut(&mut p.slides[i]).shape_mut(id)
                .and_then(|s|s.text.as_mut()).ok_or("Missing text body")?;
            formatting::apply(body,&value)
        };
        match action {
            "add_table" | "edit_table" => tables::apply(&mut p, index, &value, action=="add_table")?,
            "reuse_picture" => tables::reuse(&mut p, index, &value)?,
            "slide_master" => design::set_master(&mut p, index, &value)?,
            "slide_size" => design::resize(&mut p, &value)?,
            "slide_theme" => design::theme(&mut p, index, &value)?,
            "object_animation" => design::animate(&mut p, index, &value)?,
            "insert_layout" => {
                if p.slides.len() >= MAX_EDITABLE_SLIDES {return Err("Too many slides".into());}
                let anchor = p.slides.get(index).ok_or("Missing slide")?.id;
                let id = value["layout"].as_u64().ok_or("Missing layout")?;
                let layout = p.masters.iter().flat_map(|m| &m.layouts)
                    .find(|l| u64::from(l.id.0) == id).ok_or("Unknown layout")?.id;
                let new = defaults::new_slide(&mut p, layout).ok_or("Could not allocate slide")?;
                if let Some(section) = p.section_of(anchor) {
                    let members = &mut p.sections[section].slides;
                    let after = members.iter().position(|&id| id == anchor)
                        .ok_or("Invalid slide sections")? + 1;
                    members.insert(after, new.id);
                }
                p.slides.insert(index + 1, Arc::new(new));
            },
            "add_slide"=>{
                if p.slides.len()>=MAX_EDITABLE_SLIDES {return Err("Preview supports at most 256 slides".into())}
                let layout=defaults::layout_of_kind(&p,LayoutType::Blank)
                    .or_else(||p.slides.first().map(|s|s.layout))
                    .ok_or("Presentation has no valid layout")?;
                let new=defaults::new_slide(&mut p,layout)
                    .ok_or("Could not allocate slide")?;
                p.slides.push(Arc::new(new));
                if !text.is_empty() {
                    let i=p.slides.len()-1;
                    add_formatted(&mut p,i,true)?;
                }
            },
            "add_text"=>{
                if p.slides.get(index).is_none(){return Err("Slide index out of bounds".into())}
                if text.trim().is_empty() {return Err("Text must not be empty".into())}
                add_formatted(&mut p,index,false)?;
            },
            "insert_picture" => {
                let slide = p.slides.get(index).ok_or("Missing slide")?;
                if slide.shapes.len() >= MAX_PREVIEW_SHAPES { return Err("Slide is full".into()); }
                let picture = crate::pictures::Picture::from_request(&value)?;
                let (w,h) = (p.slide_size.width, p.slide_size.height);
                let (sw,sh) = picture.fit(w,h)?;
                let media = p.add_media("picture.png", "image/png", picture.data).ok_or("Missing media id")?;
                let id = ShapeId(p.alloc_id().ok_or("No free shape identifier")?);
                let shape = Shape {
                    id, name: format!("Picture {}", id.0),
                    kind: ShapeKind::Picture { fill: deckcraft_model::style::PictureFill {
                        media, ..Default::default()
                    }},
                    xfrm: Some(Xfrm::new((w-sw)/2.0, (h-sh)/2.0, sw, sh)),
                    ..Default::default()
                };
                Arc::make_mut(&mut p.slides[index]).shapes.push(shape);
            },
            "add_shape" => {
                let (preset, name) = match value["preset"].as_str() {
                    Some("rect") => ("rect", "Rectangle"),
                    Some("roundRect") => ("roundRect", "Rounded Rectangle"),
                    Some("ellipse") => ("ellipse", "Oval"),
                    _ => return Err("Unsupported shape preset".into()),
                };
                let index = value["slide"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .filter(|&i| i < p.slides.len()).ok_or("Slide index out of bounds")?;
                if p.slides[index].shapes.len() >= MAX_PREVIEW_SHAPES {
                    return Err("Slide has reached the preview shape limit".into());
                }
                let id = ShapeId(p.alloc_id().ok_or("No free shape identifier")?);
                let (w, h) = (p.slide_size.width, p.slide_size.height);
                let shape = Shape {
                    id,
                    name: name.into(),
                    geom: Geom::preset(preset),
                    xfrm: Some(Xfrm::new(w * 0.33, h * 0.33, w * 0.34, h * 0.34)),
                    fill: Some(Fill::solid(ColorRef::rgb(Rgba::rgb(204, 98, 67)))),
                    ..Default::default()
                };
                Arc::make_mut(&mut p.slides[index]).shapes.push(shape);
            },
            "replace_text" => {
                let mut plan = super::text_edit::Replacement::parse(&value)?;
                if plan.find.chars().chain(plan.with.chars()).any(char::is_control) {
                    return Err("Expected single-line text".into());
                }
                let notes = value["notes"].as_bool().ok_or("Missing notes choice")?;
                let start = value["slide"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .ok_or("Missing slide index")?;
                let range = super::item_range(&value, start, p.slides.len())?;
                for slide in &mut p.slides[range] {
                    let slide = Arc::make_mut(slide);
                    for shape in slide.shapes.iter_mut().filter(|s| !s.locked) {
                        if let Some(body) = &mut shape.text {
                            replace_body(body, &mut plan)?;
                        }
                    }
                    if notes { replace_body(&mut slide.notes, &mut plan)?; }
                }
                if plan.count == 0 { return Err("No editable matches".into()); }
            },
            "edit_text"=>{
                let text=value.get("text").and_then(J::as_str).ok_or("Missing shape text")?;
                let id=value.get("shape").and_then(J::as_u64)
                    .and_then(|n|u32::try_from(n).ok())
                    .ok_or("Missing shape identifier")?;
                let slide=p.slides.get_mut(index).ok_or("Slide index out of bounds")?;
                let shape=Arc::make_mut(slide).shape_mut(ShapeId(id)).ok_or("Shape not found")?;
                if shape.locked {return Err("Shape is locked".into())}
                if !formatting::editable(shape) {return Err("Unsupported text object".into());}
                let body=shape.text.as_mut().ok_or("Shape is not a text shape")?;
                formatting::replace(body, text);
                formatting::apply(body,&value)?;
            },
            "fill_shape" | "transform_shape" => {
                let id = value["shape"].as_u64().and_then(|n| u32::try_from(n).ok())
                    .ok_or("Missing shape identifier")?;
                let slide = value["slide"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .and_then(|i| p.slides.get_mut(i)).ok_or("Slide index out of bounds")?;
                let shape = Arc::make_mut(slide).shapes.iter_mut().find(|shape| shape.id == ShapeId(id))
                    .filter(|shape| movable(shape)).ok_or("Shape cannot be moved or resized")?;
                if action == "fill_shape" {
                    if !can_fill(shape) { return Err("This object does not support a fill".into()); }
                    shape.fill = Some(read_fill(&value["color"])?);
                } else {
                    let coordinate = |key| value[key].as_f64()
                        .filter(|n| n.is_finite() && n.abs() <= 1_000_000.0)
                        .ok_or("Invalid shape coordinates");
                    let (x, y, w, h) = (coordinate("x")?, coordinate("y")?, coordinate("w")?, coordinate("h")?);
                    if w < 1.0 || h < 1.0 { return Err("Shape size must be positive".into()); }
                    let rect = shape.xfrm.as_mut().ok_or("Missing shape geometry")?;
                    if let ShapeKind::Table(t) = &mut shape.kind {
                        tables::resize(t, w, h);
                    }
                    rect.x = x;
                    rect.y = y;
                    rect.w = w;
                    rect.h = h;
                }
            },
            "slide_background" | "delete_shape" => {
                let slide = value["slide"].as_u64().and_then(|i| usize::try_from(i).ok())
                    .and_then(|i| p.slides.get_mut(i)).ok_or("Slide index out of bounds")?;
                if action == "slide_background" {
                    Arc::make_mut(slide).background = match value.get("color").ok_or("Missing background")? {
                        J::Null => None,
                        color => Some(deckcraft_model::Background::Fill { fill: read_fill(color)? }),
                    };
                } else {
                    if !allow_delete(slide) {return Err("Slide may contain references to this object".into());}
                    let id = value["shape"].as_u64().and_then(|i| u32::try_from(i).ok())
                        .ok_or("Missing shape identifier")?;
                    let at = slide.shapes.iter().position(|s|
                        s.id == ShapeId(id) && s.ph.is_none() && movable(s))
                        .ok_or("This object cannot be deleted")?;
                    Arc::make_mut(slide).shapes.remove(at);
                }
            },
            "duplicate_shape" => {
                let id = value["shape"].as_u64().and_then(|v| u32::try_from(v).ok())
                    .ok_or("Missing shape identifier")?;
                let i = value["slide"].as_u64().and_then(|v| usize::try_from(v).ok())
                    .filter(|&i| i < p.slides.len()).ok_or("Slide index out of bounds")?;
                let slide = &p.slides[i];
                if slide.shapes.len() >= MAX_PREVIEW_SHAPES {
                    return Err("Slide has reached the preview shape limit".into());
                }
                let mut copy = slide.shapes.iter()
                    .find(|s| s.id == ShapeId(id) && movable(s) && s.ph.is_none())
                    .ok_or("Shape cannot be duplicated")?.clone();
                copy.id = ShapeId(p.alloc_id().ok_or("No free shape identifier")?);
                copy.name = format!("{} {}", copy.kind_name(), copy.id.0);
                // Opaque extensions may carry identity data belonging to the original.
                copy.raw_ext = None;
                let rect = copy.xfrm.as_mut().ok_or("Missing shape geometry")?;
                let shift = |pos: f64, size: f64, bound: f64| {
                    let offset = bound * 0.03;
                    if pos + size + offset <= bound { pos + offset } else { (pos - offset).max(0.) }
                };
                rect.x = shift(rect.x, rect.w, p.slide_size.width);
                rect.y = shift(rect.y, rect.h, p.slide_size.height);
                Arc::make_mut(&mut p.slides[i]).shapes.push(copy);
            },
            "reorder_shape" => {
                let front = value["front"].as_bool().ok_or("Missing layer direction")?;
                let id = value["shape"].as_u64().and_then(|n| u32::try_from(n).ok())
                    .ok_or("Missing shape identifier")?;
                let slide = value["slide"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .and_then(|i| p.slides.get_mut(i)).ok_or("Slide index out of bounds")?;
                if slide.shapes.len() > MAX_PREVIEW_SHAPES {
                    return Err("Can't reorder objects on a partially previewed slide".into());
                }
                let shapes = &mut Arc::make_mut(slide).shapes;
                let source = shapes.iter().position(|shape| shape.id == ShapeId(id) && movable(shape))
                    .ok_or("Shape cannot change layers")?;
                let target = match value.get("step") {
                    None | Some(J::Bool(false)) => if front { shapes.len() - 1 } else { 0 },
                    Some(J::Bool(true)) if front => (source + 1).min(shapes.len() - 1),
                    Some(J::Bool(true)) => source.saturating_sub(1),
                    _ => return Err("Invalid layer step".into()),
                };
                if source != target {
                    let shape = shapes.remove(source);
                    shapes.insert(target, shape);
                }
            },
            "edit_notes" => {
                let text = value.get("text").and_then(J::as_str).ok_or("Missing notes text")?;
                let slide = p.slides.get_mut(index).ok_or("Slide index out of bounds")?;
                if slide.notes_text().len() > MAX_SLIDE_TEXT_BYTES {
                    return Err("Existing speaker notes exceed 64 KiB".into());
                }
                let slide = Arc::make_mut(slide);
                deckcraft_model::edit::replace_text(&mut slide.notes, text);
                slide.has_notes_slide |= !slide.notes.is_empty();
            },
            "slide_visibility" | "slide_transition" => {
                let start = value["slide"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .ok_or("Missing slide index")?;
                let range = super::item_range(&value, start, p.slides.len())?;
                if action == "slide_visibility" {
                    let hidden = value["hidden"].as_bool().ok_or("Missing slide visibility")?;
                    for slide in &mut p.slides[range] {
                        Arc::make_mut(slide).hidden = hidden;
                    }
                } else {
                    let (kind, option, duration) = match value["effect"].as_str() {
                        Some("none") => ("none", "", 0),
                        Some("fade") => ("fade", "smoothly", 700),
                        Some("push") => ("push", "l", 1000),
                        Some("wipe") => ("wipe", "r", 1000),
                        _ => return Err("Unsupported slide transition".into()),
                    };
                    for slide in &mut p.slides[range] {
                        let slot = &mut Arc::make_mut(slide).transition;
                        if slot.is_none() && kind == "none" { continue; }
                        // Keep independent timing and embedded audio on imported slides.
                        let effect = slot.get_or_insert_with(Default::default);
                        effect.kind = kind.into();
                        effect.option = option.into();
                        effect.duration_ms = duration;
                        effect.raw = None;
                    }
                }
            },
            "move_slide" | "reverse_slides" => {
                let source = value["slide"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .ok_or("Missing slide index")?;
                if action == "reverse_slides" {
                    let range = super::item_range(&value, source, p.slides.len())?;
                    if range.start() == range.end() { return Err("Select two or more slides".into()); }
                    p.slides[range].reverse();
                } else {
                    super::move_items(&mut p.slides, &value, source)?;
                }
                // Preserve section boundaries by position, even for cross-section moves.
                if !p.sections.is_empty() {
                    let mut slides = p.slides.iter();
                    for section in &mut p.sections {
                        for member in &mut section.slides {
                            *member = slides.next().ok_or("Invalid slide sections")?.id;
                        }
                    }
                    if slides.next().is_some() { return Err("Incomplete slide sections".into()); }
                }
            },
            "duplicate_slide" => {
                let source = value["slide"].as_u64().and_then(|n| usize::try_from(n).ok())
                    .ok_or("Invalid slide index")?;
                let range = super::item_range(&value, source, p.slides.len())?;
                let last = *range.end();
                if p.slides.len() + range.clone().count() > MAX_EDITABLE_SLIDES {
                    return Err("Preview supports at most 256 slides".into());
                }
                // A contiguous copy belongs to the section at its insertion point.
                let anchor = p.slides[last].id;
                let mut copies = Vec::with_capacity(last - source + 1);
                for pos in range {
                    let mut copy = p.slides[pos].as_ref().clone();
                    copy.id = SlideId(p.alloc_id().ok_or("No free slide identifier")?);
                    // Preserve slide-scoped references and reuse package media.
                    copies.push(Arc::new(copy));
                }
                if let Some(section) = p.section_of(anchor) {
                    let members = &mut p.sections[section].slides;
                    let after = members.iter().position(|&id| id == anchor)
                        .ok_or("Invalid slide sections")? + 1;
                    members.splice(after..after, copies.iter().map(|s| s.id));
                }
                p.slides.splice(last + 1..last + 1, copies);
            },
            "delete_slide"=>{
                if p.slides.len()<=1 {return Err("Cannot delete last slide".into())}
                if index>=p.slides.len() {return Err("Slide index out of bounds".into())}
                p.slides.remove(index);
            },
            _=>return Err(format!("Unsupported PPTX action: {action}")),
        }
        save(&p)
    })
}
#[cfg(test)]
mod tests {
    use super::*;
    pub(super) fn bytes(r:AcResult)->Vec<u8>{
        let b=if r.len==0 {Vec::new()} else {unsafe{std::slice::from_raw_parts(r.ptr,r.len).to_vec()}};
        let status=r.status;
        super::super::ac_result_free(r);
        assert_eq!(status,0,"{}",String::from_utf8_lossy(&b));
        b
    }
    pub(super) fn edit(data:&[u8],v:J)->Vec<u8>{
        let j=v.to_string();
        bytes(ac_pptx_edit(data.as_ptr(),data.len(),j.as_ptr(),j.len()))
    }
    #[test]
    fn theme_and_entrances_survive_pptx_and_can_be_removed() {
        let data = bytes(ac_pptx_create(std::ptr::null(),0));
        let with_shape = edit(&data,json!({"action":"add_shape","slide":0,"preset":"rect"}));
        let mut current = edit(&with_shape,json!({"action":"slide_theme","slide":0,"theme":"Harbor"}));
        for effect in ["fade","zoom","appear","fly","none"] {
            let model = load(&current).unwrap();
            let id = model.slides[0].shapes.last().unwrap().id.0;
            let mut req=json!({"action":"object_animation","slide":0,"shape":id,"effect":effect});
            if effect=="fly"{req["direction"]=json!("r");req["ms"]=json!(1000);}
            current = edit(&current,req);
            let reopened = load(&current).unwrap();
            let view = preview(&reopened,&media::index(&reopened));
            assert_eq!(view["slides"][0]["theme"],"Harbor");
            let animations = view["slides"][0]["entrances"].as_array().unwrap();
            if effect == "none" {
                assert!(animations.is_empty());
            } else {
                assert_eq!(animations.len(),1);
                assert_eq!(animations[0]["effect"],effect);
                if effect=="fly" {
                    assert_eq!(animations[0]["direction"],"r");
                    assert_eq!(animations[0]["ms"],1000);
                }
            }
        }
    }
    #[test]
    fn inserted_picture_keeps_ratio_and_media_through_export() {
        let mut request = crate::pictures::sample();
        request["slide"] = json!(0);
        let doc = bytes(ac_pptx_create(std::ptr::null(),0));
        let result = edit(&doc,request);
        let deck = load(&result).unwrap();
        let shape = deck.slides[0].shapes.last().unwrap();
        let item = deck.media(media::picture_id(shape).unwrap()).unwrap();
        assert!(media::previewable(item));
        let rect = shape.xfrm.unwrap();
        assert!((rect.w - rect.h * 2.0).abs() < 0.01);
        assert!(movable(shape));
    }
    #[test]
    fn insert_slide_uses_the_decks_own_placeholders() {
        let data = bytes(ac_pptx_create(std::ptr::null(), 0));
        let p = load(&data).unwrap();
        let layout = p.masters.iter().flat_map(|m| &m.layouts)
            .find(|l| l.shapes.iter().any(|s| s.ph.as_ref().is_some_and(|ph| !ph.kind.is_footer_kind()))).unwrap();
        let updated = edit(&data, json!({"action":"insert_layout","slide":0,"layout":layout.id.0}));
        let q = load(&updated).unwrap();
        assert_eq!(q.slides.len(), p.slides.len() + 1);
        assert!(q.slides[1].shapes.iter().any(|s| s.ph.is_some()));
    }
    #[test]
    fn inserted_shapes_export_as_visible_movable_presets() {
        let mut data = bytes(ac_pptx_create(std::ptr::null(), 0));
        let existing = load(&data).unwrap().slides[0].shapes.len();
        let presets = ["rect", "roundRect", "ellipse"];
        for preset in presets {
            data = edit(&data, json!({"action":"add_shape","slide":0,"preset":preset}));
        }
        let reopened = load(&data).unwrap();
        assert_eq!(reopened.slides[0].shapes.len(), existing + presets.len());
        let report = preview(&reopened, &media::index(&reopened));
        let shapes = report["slides"][0]["shapes"].as_array().unwrap();
        for (shape, preset) in shapes[existing..].iter().zip(presets) {
            assert_eq!(shape["geometry"]["name"], preset);
            assert_eq!(shape["fillRgb"], "#CC6243");
            assert_eq!(shape["movable"], true);
        }
        let id = reopened.slides[0].shapes.last().unwrap().id;
        let moved = edit(&data, json!({"action":"transform_shape","slide":0,"shape":id.0,
            "x":50,"y":65,"w":170,"h":85}));
        let filled = edit(&moved, json!({"action":"fill_shape","slide":0,"shape":id.0,"color":"#3565CA"}));
        let reopened = load(&filled).unwrap();
        let report = preview(&reopened, &media::index(&reopened));
        let last = report["slides"][0]["shapes"].as_array().unwrap().last().unwrap();
        assert_eq!(last["fillRgb"], "#3565CA");
        assert_eq!(last["canFill"], true);
        let shape = reopened.slides[0].shape(id).unwrap();
        let rect = shape.xfrm.as_ref().unwrap();
        assert_eq!(shape.geom.preset_name(), Some("ellipse"));
        assert_eq!((rect.x, rect.y, rect.w, rect.h), (50.0, 65.0, 170.0, 85.0));
    }

    #[test]
    fn layer_order_round_trips_without_changing_shape_identifiers() {
        let original = bytes(ac_pptx_create(std::ptr::null(), 0));
        let original = edit(&original, json!({"action":"add_text","slide":0,"text":"Text"}));
        let original = edit(&original, json!({"action":"add_shape","slide":0,"preset":"ellipse"}));
        let shape_ids = |data: &[u8]| {
            load(data).unwrap().slides[0].shapes.iter().map(|shape| shape.id.0).collect::<Vec<_>>()
        };
        let mut expected = shape_ids(&original);
        let text_id = expected[expected.len() - 2];
        let copied = edit(&original, json!({"action":"duplicate_shape","slide":0,"shape":text_id}));
        let copied_id = *shape_ids(&copied).last().unwrap();
        assert!(!expected.contains(&copied_id));
        let removed = edit(&copied, json!({"action":"delete_shape","slide":0,"shape":copied_id}));
        assert_eq!(shape_ids(&removed),expected);
        let change_bg = |data: &[u8], color: J| edit(data,
            json!({"action":"slide_background","slide":0,"color":color}));
        let colored = change_bg(&removed, json!("#3565CA"));
        let shown = load(&colored).unwrap();
        assert_eq!(preview(&shown, &media::index(&shown))["slides"][0]["backgroundRgb"],"#3565CA");
        let cleared = load(&change_bg(&colored,J::Null)).unwrap();
        assert!(cleared.slides[0].background.is_none());
        let changed = edit(&copied, json!({"action":"edit_text","slide":0,"shape":copied_id,"text":"Copy"}));
        let saved = load(&changed).unwrap();
        let shapes = &saved.slides[0].shapes;
        let source = shapes.iter().find(|s| s.id.0 == text_id).unwrap();
        assert_eq!(source.text.as_ref().unwrap().text(), "Text");
        assert_eq!(shapes.last().unwrap().text.as_ref().unwrap().text(), "Copy");
        assert_ne!(source.xfrm.unwrap().x, shapes.last().unwrap().xfrm.unwrap().x);
        let last = expected.len() - 1;
        let top = expected[last];
        let step = |data: &[u8], front: bool| edit(data,
            json!({"action":"reorder_shape","slide":0,"shape":top,"front":front,"step":true}));
        let lower = step(&original, false);
        let mut one_layer = expected.clone();
        one_layer.swap(last, last - 1);
        assert_eq!(shape_ids(&lower), one_layer);
        assert_eq!(shape_ids(&step(&lower, true)), expected);
        let id = expected.pop().unwrap();
        let behind = edit(&original, json!({"action":"reorder_shape","slide":0,"shape":id,"front":false}));
        expected.insert(0, id);
        assert_eq!(shape_ids(&behind), expected);
        let front = edit(&behind, json!({"action":"reorder_shape","slide":0,"shape":id,"front":true}));
        assert_eq!(shape_ids(&front), shape_ids(&original));
        let reordered = load(&behind).unwrap();
        assert_eq!(reordered.slides[0].shapes[0].geom.preset_name(), Some("ellipse"));
        assert!(reordered.slides[0].shapes.iter().any(|shape| {
            shape.text.as_ref().is_some_and(|text| text.text() == "Text")
        }));
    }

    #[test]
    fn hidden_slides_and_transitions_survive_pptx_reopen() {
        let initial = save(&Presentation::default()).unwrap();
        let deck = edit(&initial, json!({"action":"add_slide","text":"Second"}));
        let deck = edit(&deck, json!({"action":"slide_visibility","slide":1,"hidden":true}));
        for effect in ["fade","push","wipe"] {
            let out = edit(&deck, json!({"action":"slide_transition","slide":0,"through":1,"effect":effect}));
            let p = load(&out).unwrap();
            assert!(!p.slides[0].hidden);
            assert!(p.slides[1].hidden);
            for slide in &p.slides {
                assert_eq!(slide.transition.as_ref().unwrap().kind, effect);
            }
            let out = edit(&out, json!({"action":"slide_transition","slide":1,"effect":"none"}));
            let out = edit(&out, json!({"action":"slide_visibility","slide":1,"hidden":false}));
            let p = load(&out).unwrap();
            assert!(!p.slides[1].hidden);
            assert_eq!(p.slides[0].transition.as_ref().unwrap().kind, effect);
            assert!(p.slides[1].transition.as_ref().is_none_or(|t| t.kind == "none"));
        }
    }

    #[test]
    fn replace_slide_text_preserves_other_runs_and_limits_scope() {
        use deckcraft_model::text::{Run, RunProps};
        let mut deck = Presentation::default();
        let id = ShapeId(add_text(&mut deck, 0, "X", false).unwrap());
        let slide = Arc::make_mut(&mut deck.slides[0]);
        slide.notes = TextBody::from_text("До");
        slide.has_notes_slide = true;
        slide.shape_mut(id).unwrap().text.as_mut().unwrap().paragraphs[0].runs = vec![
            Run::new("😀 Д"),
            Run::new("о"),
            Run::with(" после ", RunProps { bold: Some(true), ..Default::default() }),
            Run::new("До"),
        ];
        let raw = edit(&save(&deck).unwrap(), json!({"action":"duplicate_slide","slide":0}));
        let mut request = json!({"action":"replace_text","slide":0,"find":"До","replacement":"Январь","notes":false});
        let changed = load(&edit(&raw, request.clone())).unwrap();
        let body = changed.slides[0].shape(id).unwrap().text.as_ref().unwrap();
        assert_eq!(body.text(), "😀 Январь после Январь");
        assert!(body.paragraphs[0].runs.iter().any(|r| r.props.bold == Some(true) && r.text.contains("после")));
        assert_eq!(changed.slides[0].notes_text(), "До");
        assert_eq!(changed.slides[1].shape(id).unwrap().text.as_ref().unwrap().text(), "😀 До после До");
        request["notes"] = json!(true);
        request["wholeWords"] = json!(true);
        request["through"] = json!(1);
        let mut words = deck;
        Arc::make_mut(&mut words.slides[0]).notes = TextBody::from_text("До Договор");
        let filtered = load(&edit(&save(&words).unwrap(), json!({
            "action":"replace_text","slide":0,"notes":true,"find":"До",
            "replacement":"X","wholeWords":true
        }))).unwrap();
        assert_eq!(filtered.slides[0].notes_text(), "X Договор");
        assert_eq!(filtered.slides[0].shape(id).unwrap().text.as_ref().unwrap().text(), "😀 X после X");
        let both = load(&edit(&raw, request)).unwrap();
        assert!(both.slides.iter().all(|s| s.notes_text() == "Январь"));
    }

    #[test]
    fn editing_part_of_shape_text_preserves_untouched_runs_and_insets() {
        use deckcraft_model::text::{Run, RunProps};

        let mut deck = Presentation::default();
        let id = ShapeId(add_text(&mut deck, 0, "До текста после", false).unwrap());
        let slide = Arc::make_mut(&mut deck.slides[0]);
        let body = slide.shape_mut(id).unwrap().text.as_mut().unwrap();
        body.body.inset_l = Some(24.0);
        body.paragraphs[0].runs = vec![
            Run::with("До ", RunProps { bold: Some(true), ..Default::default() }),
            Run::new("текста"),
            Run::with(" после", RunProps { italic: Some(true), ..Default::default() }),
        ];
        let original = save(&deck).unwrap();
        let edited = edit(&original, json!({"action":"edit_text","slide":0,"shape":id.0,"text":"До правки 😀 после"}));
        let reopened = load(&edited).unwrap();
        let body = reopened.slides[0].shape(id).unwrap().text.as_ref().unwrap();
        assert_eq!(body.text(), "До правки 😀 после");
        assert_eq!(body.body.inset_l, Some(24.0));
        let runs = &body.paragraphs[0].runs;
        assert_eq!(runs.first().unwrap().props.bold, Some(true));
        assert_eq!(runs.last().unwrap().props.italic, Some(true));
    }

    #[test]
    fn deck_round_trip_create_add_slide_add_text_change_delete(){
        let initial=bytes(ac_pptx_create(std::ptr::null(),0));
        assert!(initial.starts_with(b"PK"));
        let deck=load(&initial).unwrap();
        assert_eq!(deck.slides.len(),1);
        let added=edit(&initial,json!({"action":"add_slide","text":"Sprint review"}));
        let p=load(&added).unwrap();
        assert_eq!(p.slides.len(),2);
        let edited=edit(&added,json!({"action":"add_text","slide":1,"text":"Roadmap item"}));
        let s=load(&edited).unwrap();
        assert!(s.slides[1].shapes.iter().any(|sh| sh.text.as_ref().is_some_and(|t| t.text()=="Roadmap item")));
        let id=s.slides[1].shapes.iter().find(|sh| sh.text.as_ref().is_some_and(|t| t.text()=="Roadmap item")).unwrap().id.0;
        let changed=edit(&edited,json!({"action":"edit_text","slide":1,"shape":id,"text":"Updated roadmap"}));
        let view=bytes(ac_pptx_inspect(changed.as_ptr(),changed.len()));
        let j:J=serde_json::from_slice(&view).unwrap();
        assert_eq!(j["slides"].as_array().unwrap().len(),2);
        assert!(j["slides"][1]["shapes"].as_array().unwrap().iter().any(|v|v["text"]=="Updated roadmap"));
        let deleted=edit(&changed,json!({"action":"delete_slide","slide":1}));
        assert_eq!(load(&deleted).unwrap().slides.len(),1);
    }
    #[test]
    fn exports_actual_rgb_fill_for_slide_graphics(){
        let mut deck=Presentation::default();
        let id=add_text(&mut deck,0,"Colored shape",true).unwrap();
        let shape=Arc::make_mut(&mut deck.slides[0])
            .shape_mut(ShapeId(id)).unwrap();
        shape.fill=Some(serde_json::from_value(json!({
            "kind":"solid",
            "color":{"base":{"kind":"rgb",
                "rgb":{"r":21,"g":48,"b":90,"a":255}}}
        })).unwrap());
        let data=save(&deck).unwrap();
        let info=bytes(ac_pptx_inspect(data.as_ptr(),data.len()));
        let parsed:J=serde_json::from_slice(&info).unwrap();
        let shapes=parsed["slides"][0]["shapes"].as_array().unwrap();
        let colored=shapes.iter().find(|v|v["text"]=="Colored shape").unwrap();
        assert_eq!(colored["fillRgb"],"#15305A");
        assert!(!colored["geometry"].is_null());
    }

    #[test]
    fn duplicate_keeps_notes_layout_and_section_but_edits_independently() {
        let mut deck = Presentation::default();
        add_text(&mut deck, 0, "Оригинал", true).unwrap();
        let first = Arc::make_mut(&mut deck.slides[0]);
        first.notes = TextBody::from_text("Заметки для копии");
        first.has_notes_slide = true;
        let id = first.id;
        deck.sections.push(deckcraft_model::Section { name: "Demo".into(), slides: vec![id] });
        let source = save(&deck).unwrap();
        let copied = edit(&source, json!({"action":"duplicate_slide","slide":0}));
        let copy = load(&copied).unwrap();
        assert_eq!(copy.slides.len(), 2);
        let (a, b) = (&copy.slides[0], &copy.slides[1]);
        assert_ne!(a.id, b.id);
        assert_eq!(a.layout, b.layout);
        assert_eq!(a.notes_text(), b.notes_text());
        assert_eq!(b.notes_text(), "Заметки для копии");
        assert_eq!(copy.sections[0].slides, vec![a.id, b.id]);
        let original = |slide: &deckcraft_model::Slide| {
            slide.shapes.iter()
                .find(|shape| shape.text.as_ref().is_some_and(|text| text.text() == "Оригинал"))
                .map(|shape| shape.id)
        };
        assert!(original(a).is_some());
        let shape = original(b).unwrap();
        let changed = edit(&copied, json!({
            "action":"edit_text","slide":1,"shape":shape.0,"text":"Копия"
        }));
        let changed = load(&changed).unwrap();
        assert!(original(&changed.slides[0]).is_some());
        assert!(original(&changed.slides[1]).is_none());
        assert!(changed.slides[1].shapes.iter().any(|shape| {
            shape.text.as_ref().is_some_and(|text| text.text() == "Копия")
        }));
    }

    #[test]
    fn copying_and_reversing_ranges_keep_notes_and_surrounding_slides() {
        let a = save(&Presentation::default()).unwrap();
        let b = edit(&a, json!({"action":"add_slide"}));
        let c = edit(&b, json!({"action":"add_slide"}));
        let mut deck = load(&c).unwrap();
        for (slide, label) in deck.slides.iter_mut().zip(["A", "B", "C"]) {
            let slide = Arc::make_mut(slide);
            slide.notes = TextBody::from_text(label);
            slide.has_notes_slide = true;
        }
        deck.sections = vec![deckcraft_model::Section {
            name: "Test".into(), slides: deck.slides.iter().map(|s| s.id).collect(),
        }];
        let original = save(&deck).unwrap();
        let copied = edit(&original, json!({"action":"duplicate_slide","slide":0,"through":1}));
        let reversed = edit(&copied, json!({"action":"reverse_slides","slide":2,"through":3}));
        let result = load(&reversed).unwrap();
        assert_eq!(result.slides.iter().map(|s| s.notes_text()).collect::<Vec<_>>(), ["A","B","B","A","C"]);
        assert_eq!(result.sections[0].slides, result.slides.iter().map(|s| s.id).collect::<Vec<_>>());
        assert!(result.validate().is_empty());
        for action in ["duplicate_slide", "reverse_slides"] {
            let req = json!({"action":action,"slide":1,"through":3}).to_string();
            let invalid = ac_pptx_edit(original.as_ptr(), original.len(), req.as_ptr(), req.len());
            assert_ne!(invalid.status, 0);
            super::super::ac_result_free(invalid);
        }
    }

    #[test]
    fn errors_reject_invalid_input(){
        let r=ac_pptx_inspect(b"not-pptx".as_ptr(),8);
        assert_ne!(r.status,0);
        super::super::ac_result_free(r);
    }

    #[test]
    fn reordering_slides_preserves_content_and_geometry() {
        let mut p=Presentation::default();
        add_text(&mut p,0,"First 😀",true).unwrap();
        let initial=save(&p).unwrap();
        let two=edit(&initial,json!({"action":"add_slide","text":"Second"}));
        let three=edit(&two,json!({"action":"add_slide","text":"Third"}));
        let before=load(&three).unwrap();
        let moved=edit(&three,json!({"action":"move_slide","slide":0,"to":2}));
        let after=load(&moved).unwrap();
        // PPTX import allocates model identifiers anew; compare slide content,
        // rather than treating transient in-memory ids as file identities.
        for (new,old) in [(0,1),(1,2),(2,0)] {
            let a=&after.slides[new];let b=&before.slides[old];
            assert_eq!(a.shapes.len(),b.shapes.len());
            for (x,y) in a.shapes.iter().zip(&b.shapes) {
                assert_eq!(x.text.as_ref().map(|t|t.text()),y.text.as_ref().map(|t|t.text()));
                assert_eq!(x.xfrm,y.xfrm);
            }
            assert_eq!(a.notes_text(),b.notes_text());
        }
        assert!(after.validate().is_empty());
        let grouped = edit(&three, json!({"action":"move_slide","slide":1,"through":2,"to":0}));
        let reordered = load(&grouped).unwrap();
        for (actual, expected) in reordered.slides.iter().zip(&after.slides) {
            assert_eq!(actual.shapes.iter().map(|s| s.text.as_ref().map(|t| t.text())).collect::<Vec<_>>(),
                       expected.shapes.iter().map(|s| s.text.as_ref().map(|t| t.text())).collect::<Vec<_>>());
        }
        let mut items = [0,1,2,3,4];
        super::super::move_items(&mut items, &json!({"through":2,"to":3}), 1).unwrap();
        assert_eq!(items, [0,3,4,1,2]);
        for req in [json!({"through":5,"to":0}), json!({"through":2,"to":4}), json!({"through":0,"to":0})] {
            assert!(super::super::move_items(&mut items, &req, 1).is_err());
            assert_eq!(items, [0,3,4,1,2]);
        }
        let request=json!({"action":"move_slide","slide":0,"to":999}).to_string();
        let invalid=ac_pptx_edit(three.as_ptr(),three.len(),request.as_ptr(),request.len());
        assert_ne!(invalid.status,0);super::super::ac_result_free(invalid);
    }
}
