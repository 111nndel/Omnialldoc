use super::{Arc, Fill, J, Presentation, ShapeId, json, movable};
use deckcraft_model::{AnimClass, AnimStart, Animation, Slide, anim, theme::builtin_themes};

pub(super) fn themes() -> J {
    J::Array(
        builtin_themes()
            .into_iter()
            .map(|t| {
                let colors = t
                    .colors
                    .colors
                    .iter()
                    .skip(4)
                    .take(4)
                    .map(|c| format!("#{}", c.hex()))
                    .collect::<Vec<_>>();
                json!({"name":t.name, "colors":colors, "font":t.fonts.minor.latin})
            })
            .collect(),
    )
}

pub(super) fn theme(p: &mut Presentation, index: usize, request: &J) -> Result<(), String> {
    let name = request["theme"].as_str().ok_or("Missing theme")?;
    let theme = builtin_themes()
        .into_iter()
        .find(|t| t.name == name)
        .ok_or("Unknown theme")?;
    let layout = p.slides.get(index).ok_or("No slide")?.layout;
    let master = p
        .masters
        .iter_mut()
        .find(|m| m.layout(layout).is_some())
        .ok_or("Missing master")?;
    let master = Arc::make_mut(master);
    master.name = theme.name.clone();
    master.theme = theme;
    master.color_map.clear();
    Ok(())
}

pub(super) fn resolved_fill(
    ctx: &deckcraft_model::resolve::Ctx<'_>,
    shape: &deckcraft_model::Shape,
) -> Option<String> {
    let (fill, placeholder) = deckcraft_model::resolve::fill(ctx, shape);
    let Fill::Solid { color } = fill? else {
        return None;
    };
    Some(format!("#{}", ctx.color(&color, placeholder).hex()))
}

fn supported(effect: &str) -> bool {
    matches!(effect, "appear" | "fade" | "zoom" | "fly")
}

// Only replace a single whole-object entrance. Never discard an imported sequence.
fn simple(a: &Animation) -> bool {
    a.class == AnimClass::Entrance
        && a.start == AnimStart::OnClick
        && supported(&a.effect)
        && a.delay_ms == 0
        && a.repeat <= 1
        && a.trigger.is_none()
        && a.paragraph.is_none()
        && a.path.is_none()
        && a.sound.is_none()
        && a.after.is_none()
        && !a.rewind
        && !a.auto_reverse
        && a.text_build == anim::TextBuild::AsOne
        && a.smooth_start == 0.0
        && a.smooth_end == 0.0
        && a.bounce_end == 0.0
        && (a.effect != "fly" || matches!(a.option.as_str(), "l" | "r" | "b" | "t"))
        && (a.effect != "zoom" || matches!(a.option.as_str(), "" | "in"))
}

pub(super) fn entrances(slide: &Slide) -> Option<Vec<J>> {
    if slide.animations.len() > super::MAX_PREVIEW_SHAPES {
        return None;
    }
    let mut ids = std::collections::HashSet::new();
    let mut steps = Vec::new();
    for a in &slide.animations {
        if !simple(a) || !ids.insert(a.shape.0) {
            return None;
        }
        steps.push(
            json!({"shape":a.shape.0, "effect":a.effect, "ms":a.duration_ms,"direction":a.option}),
        );
    }
    Some(steps)
}

pub(super) fn animate(p: &mut Presentation, index: usize, request: &J) -> Result<(), String> {
    let id = ShapeId(
        request["shape"]
            .as_u64()
            .and_then(|v| u32::try_from(v).ok())
            .ok_or("Invalid shape")?,
    );
    let effect = request["effect"].as_str().ok_or("Missing effect")?;
    let slide = Arc::make_mut(p.slides.get_mut(index).ok_or("No slide")?);
    if !slide
        .shapes
        .iter()
        .take(super::MAX_PREVIEW_SHAPES)
        .any(|s| s.id == id && movable(s))
    {
        return Err("Select an unlocked shape or picture".into());
    }
    if entrances(slide).is_none() {
        return Err("Complex animation sequence".into());
    }
    let existing = slide.animations.iter().position(|a| a.shape == id);
    if effect == "none" {
        slide.animations.remove(existing.ok_or("Missing entrance")?);
        return Ok(());
    }
    if !supported(effect) {
        return Err("Unknown entrance".into());
    }
    let info = anim::animation_info(effect, AnimClass::Entrance).ok_or("Invalid effect")?;
    let option = if effect == "fly" {
        request["direction"]
            .as_str()
            .filter(|v| matches!(*v, "l" | "r" | "b" | "t"))
            .ok_or("Unknown animation direction")?
    } else {
        info.5.first().copied().unwrap_or("")
    };
    let duration = if let Some(ms) = request.get("ms") {
        ms.as_u64()
            .filter(|n| (100..=2500).contains(n))
            .ok_or("Invalid effect duration")? as u32
    } else {
        info.4
    };
    let animation = Animation {
        shape: id,
        class: info.2,
        effect: info.0.into(),
        duration_ms: duration,
        preset_id: Some(info.3),
        option: option.into(),
        ..Animation::default()
    };
    if let Some(i) = existing {
        slide.animations[i] = animation;
    } else if slide.animations.len() < super::MAX_PREVIEW_SHAPES {
        slide.animations.push(animation);
    } else {
        return Err("Too many animations".into());
    }
    Ok(())
}

pub(super) fn set_master(p: &mut Presentation, index: usize, request: &J) -> Result<(), String> {
    let layout = request["layout"].as_u64().ok_or("Missing layout")?;
    let id = p
        .masters
        .iter()
        .flat_map(|m| &m.layouts)
        .find(|l| u64::from(l.id.0) == layout)
        .ok_or("Unknown layout")?
        .id;
    let show = request["graphics"]
        .as_bool()
        .ok_or("Missing master visibility")?;
    let slide = Arc::make_mut(p.slides.get_mut(index).ok_or("Missing slide")?);
    slide.layout = id;
    slide.show_master_shapes = show;
    Ok(())
}

// Scale in points. Keep the aspect ratio of pictures and other objects and
// transform inherited placeholders once at their source, not on every slide.
pub(super) fn resize(p: &mut Presentation, request: &J) -> Result<(), String> {
    let (width, height) = match request["preset"].as_str() {
        Some("16:9") => (960., 540.),
        Some("4:3") => (720., 540.),
        Some("16:10") => (720., 450.),
        Some("1:1") => (540., 540.),
        Some("9:16") => (540., 960.),
        _ => return Err("Unknown slide size".into()),
    };
    let old = p.slide_size;
    if ![old.width, old.height]
        .iter()
        .all(|n| (72.0..=4032.0).contains(n))
    {
        return Err("Invalid source dimensions".into());
    }
    let factor = (width / old.width).min(height / old.height);
    let dx = (width - old.width * factor) / 2.;
    let dy = (height - old.height * factor) / 2.;
    let fit_text = |text: &mut deckcraft_model::TextBody| {
        deckcraft_model::edit::format_all(text, &|props| {
            if let Some(size) = &mut props.size {
                *size = (*size * factor).max(1.0);
            }
        });
    };
    let fit = |shapes: &mut [deckcraft_model::Shape]| {
        for shape in shapes {
            if let Some(r) = &mut shape.xfrm {
                r.x = r.x * factor + dx;
                r.y = r.y * factor + dy;
                r.w *= factor;
                r.h *= factor;
            }
            if let Some(body) = &mut shape.text {
                fit_text(body);
            }
            if let deckcraft_model::ShapeKind::Table(t) = &mut shape.kind {
                for col in &mut t.cols {
                    *col *= factor;
                }
                for row in &mut t.rows {
                    row.height *= factor;
                    for cell in &mut row.cells {
                        fit_text(&mut cell.text);
                        if let Some(margins) = &mut cell.margins {
                            for n in margins {
                                *n *= factor;
                            }
                        }
                    }
                }
            }
        }
    };
    for master in &mut p.masters {
        let master = Arc::make_mut(master);
        fit(&mut master.shapes);
        for layout in &mut master.layouts {
            fit(&mut layout.shapes);
        }
    }
    for slide in &mut p.slides {
        fit(&mut Arc::make_mut(slide).shapes);
    }
    p.slide_size.width = width;
    p.slide_size.height = height;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::super::{load, save, tests::edit};
    use super::*;

    #[test]
    fn slide_master_visibility_layout_and_size_survive_export() {
        let original = save(&Presentation::default()).unwrap();
        let data = edit(
            &original,
            json!({"action":"add_shape","slide":0,"preset":"rect"}),
        );
        let p = load(&data).unwrap();
        let layout = p.masters[0]
            .layouts
            .iter()
            .find(|l| l.id != p.slides[0].layout)
            .unwrap();
        let before = p.slides[0].shapes.last().unwrap().xfrm.unwrap();
        let changed = edit(
            &data,
            json!({"action":"slide_master","layout":layout.id.0,"graphics":false}),
        );
        let resized = edit(&changed, json!({"action":"slide_size","preset":"4:3"}));
        let q = load(&resized).unwrap();
        assert_eq!(q.slide_size, deckcraft_model::defaults::STANDARD);
        assert_eq!(q.layout(q.slides[0].layout).unwrap().1.name, layout.name);
        assert!(!q.slides[0].show_master_shapes);
        let r = q.slides[0].shapes.last().unwrap().xfrm.unwrap();
        assert!((r.w - before.w * 0.75).abs() < 0.01);
        assert!((r.y - before.y * 0.75 - 67.5).abs() < 0.01);
        assert!(p.slides[0].show_master_shapes);
    }

    #[test]
    fn unknown_preset_or_layout_is_ignored_without_mutation() {
        let mut p = Presentation::default();
        let old = p.clone();
        assert!(resize(&mut p, &json!({"preset":"large"})).is_err());
        assert!(set_master(&mut p, 0, &json!({"layout":999999,"graphics":false})).is_err());
        assert_eq!(p.slide_size, old.slide_size);
        assert_eq!(p.slides, old.slides);
    }
}
