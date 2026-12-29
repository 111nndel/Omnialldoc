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
    matches!(effect, "appear" | "fade" | "zoom")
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
        steps.push(json!({"shape":a.shape.0, "effect":a.effect, "ms":a.duration_ms}));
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
    let animation = Animation {
        shape: id,
        class: info.2,
        effect: info.0.into(),
        duration_ms: info.4,
        preset_id: Some(info.3),
        option: info.5.first().copied().unwrap_or("").into(),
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
