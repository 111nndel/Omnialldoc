use super::{Arc, Block, CharProps, Document, J, Paragraph, json};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use wordcraft_doc::para::InlineObject;

pub(super) fn insert(doc: &mut Document, j: &J) -> Result<(), String> {
    let index = j["block"]
        .as_u64()
        .and_then(|v| usize::try_from(v).ok())
        .filter(|&v| v < doc.body.len())
        .ok_or("Missing paragraph")?;
    let anchor = doc.body[index].as_para().ok_or("Not a paragraph")?;
    if anchor.section.is_some() || !super::editable(anchor) {
        return Err("Use an editable paragraph without a section break".into());
    }
    let picture = crate::pictures::Picture::from_request(j)?;
    let sections = doc.sections();
    let section = sections.iter().find(|(end, _)| *end >= index).unwrap().1;
    let width = section
        .column_boxes()
        .iter()
        .map(|&(_, w)| w)
        .fold(section.text_width(), f32::min);
    let (w, h) = picture.fit(width.into(), section.text_height().into())?;
    let media = doc.add_media(picture.data, "png");
    let mut paragraph = Paragraph::with_text("", CharProps::default());
    paragraph.props.align = Some(wordcraft_doc::props::Align::Center);
    paragraph
        .insert_object(
            0,
            InlineObject::Image {
                media,
                w: w as f32,
                h: h as f32,
                alt: String::new(),
                float: Default::default(),
                crop: [0.0; 4],
                fx: Default::default(),
                ole: None,
            },
            &CharProps::default(),
        )
        .map_err(|e| e.to_string())?;
    doc.body.insert(index + 1, Arc::new(Block::Para(paragraph)));
    Ok(())
}

// Keep the JSON preview bounded and store each PNG/JPEG only once.
pub(crate) fn attach(doc: &Document, blocks: &mut [J]) -> J {
    let mut media = serde_json::Map::new();
    let mut budget = 12 * 1024 * 1024;
    for block in blocks {
        let Some(index) = block["block"].as_u64() else {
            continue;
        };
        let Some(p) = doc.body.get(index as usize).and_then(|b| b.as_para()) else {
            continue;
        };
        if p.objects.len() != 1 || p.text.chars().count() != 1 {
            continue;
        }
        let Some(InlineObject::Image {
            media: key,
            w,
            h,
            ole: None,
            ..
        }) = p.object_at(0)
        else {
            continue;
        };
        let Some(bytes) = doc.media.get(key) else {
            continue;
        };
        if !(*w > 0.0 && *h > 0.0)
            || !(bytes.starts_with(b"\x89PNG") || bytes.starts_with(&[255, 216, 255]))
        {
            continue;
        }
        if !media.contains_key(key) {
            if bytes.len() > budget || media.len() >= 128 {
                continue;
            }
            media.insert(key.clone(), J::String(STANDARD.encode(bytes.as_slice())));
            budget -= bytes.len();
        }
        block["picture"] = json!({"key":key, "w":w, "h":h});
    }
    J::Object(media)
}
