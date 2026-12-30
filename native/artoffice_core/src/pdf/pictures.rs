use super::{Dict, Document, J, Object, Page, json};
use crate::pictures::Picture;
use pdfcraft_cos::{ObjRef, Stream};
use pdfcraft_edit::{AddedImage, Content, ImageChange, page_images};

fn check(doc: &Document) -> Result<(), String> {
    if doc.permissions().is_some_and(|p| !p.modify()) {
        return Err("This PDF restricts content editing".into());
    }
    Ok(())
}

pub(super) fn list(doc: &Document, index: usize) -> Result<Vec<u8>, String> {
    check(doc)?;
    let images = page_images(doc, index).map_err(|e| e.to_string())?;
    let mut raster = images
        .iter()
        .enumerate()
        .filter(|(_, im)| !im.is_form && im.object.is_some());
    let visible: Vec<_> = raster
        .by_ref()
        .take(128)
        .map(|(id, im)| json!({"id":id,"width":im.width,"height":im.height}))
        .collect();
    serde_json::to_vec(&json!({"images":visible,"limited":raster.next().is_some()}))
        .map_err(|e| e.to_string())
}

fn image_ref(doc: &mut Document, picture: &Picture) -> ObjRef {
    let source = &picture.raster;
    let dict = |colors: &str| {
        let mut d = Dict::new();
        d.set(b"Type".to_vec(), Object::name("XObject"));
        d.set(b"Subtype".to_vec(), Object::name("Image"));
        d.set(b"Width".to_vec(), Object::Int(source.w as i64));
        d.set(b"Height".to_vec(), Object::Int(source.h as i64));
        d.set(b"BitsPerComponent".to_vec(), Object::Int(8));
        d.set(b"ColorSpace".to_vec(), Object::name(colors));
        d
    };
    let channels = source.channels;
    let colors = if channels <= 2 { 1 } else { 3 };
    let mut d = dict(if colors == 1 {
        "DeviceGray"
    } else {
        "DeviceRGB"
    });
    let mut pixels = Vec::new();
    let data = if channels == colors {
        source.buffer.as_slice()
    } else {
        let count = source.buffer.len() / channels;
        let mut mask = Vec::with_capacity(count);
        pixels.reserve(count * colors);
        for px in source.buffer.chunks_exact(channels) {
            pixels.extend_from_slice(&px[..colors]);
            mask.push(px[colors]);
        }
        if mask.iter().any(|&a| a != 255) {
            let alpha = doc.add(Object::Stream(Stream::flate(dict("DeviceGray"), &mask)));
            d.set(b"SMask".to_vec(), Object::Ref(alpha));
        }
        &pixels[..]
    };
    doc.add(Object::Stream(Stream::flate(d, data)))
}

pub(super) fn edit(doc: &mut Document, page: &Page, index: usize, j: &J) -> Result<(), String> {
    check(doc)?;
    if j["action"] == "insert_picture" {
        let picture = Picture::from_request(j)?;
        let (pw, ph) = page.display_size(doc);
        let (w, h) = picture.fit(pw, ph)?;
        let rect = [
            (pw - w) / 2.0,
            (ph - h) / 2.0,
            (pw + w) / 2.0,
            (ph + h) / 2.0,
        ];
        let image = image_ref(doc, &picture);
        let content = Content::Image(AddedImage::new(rect, image));
        pdfcraft_edit::add_content(doc, index, &content).map_err(|e| e.to_string())?;
        return Ok(());
    }
    let id = j["image"]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
        .ok_or("Missing image")?;
    let images = page_images(doc, index).map_err(|e| e.to_string())?;
    let image = images
        .get(id)
        .filter(|im| !im.is_form && im.object.is_some())
        .ok_or("Missing raster image")?;
    let change = match j["operation"].as_str() {
        Some("delete") => ImageChange::Delete,
        Some("replace") => ImageChange::Replace(image_ref(doc, &Picture::from_request(j)?)),
        Some("turn") => ImageChange::Transform(pdfcraft_edit::turn_about_centre(
            image.rect, 1, false, false,
        )),
        _ => return Err("Unknown image operation".into()),
    };
    pdfcraft_edit::change_image(doc, index, id, &change).map_err(|e| e.to_string())
}
