//! Page labels use displayed coordinates, including on cropped and rotated pages.
use super::{
    Dict, Document, J, Metrics, Object, Page, document_latin_fonts, stamp_text, write_text_hex,
};
use pdfcraft_fonts::embedding;

fn has_mark(doc: &Document, page: &Page, tag: &[u8]) -> bool {
    let Some(contents) = page.dict.get(b"Contents") else {
        return false;
    };
    let contents = doc.resolve(contents);
    let matches = |s: &Object| {
        doc.resolve(s)
            .as_dict()
            .is_some_and(|d| d.name(b"PCMark") == Some(tag))
    };
    contents
        .as_array()
        .map_or_else(|| matches(&contents), |streams| streams.iter().any(matches))
}

pub(super) fn apply(
    doc: &mut Document,
    all: &[Page],
    first: usize,
    action: &str,
    request: &J,
) -> Result<(), String> {
    if doc.security().is_some()
        || pdfcraft_sign::has_signatures(doc)
        || doc.permissions().is_some_and(|p| !p.modify())
    {
        return Err("Protected or signed PDF".into());
    }
    let indices = crate::item_range(request, first, all.len())?.collect::<Vec<_>>();
    let watermark = action == "watermark";
    let tag = if watermark {
        "Watermark"
    } else {
        "HeaderFooter"
    };
    for &i in &indices {
        let page = &all[i];
        if has_mark(doc, page, tag.as_bytes()) {
            return Err(if watermark {
                "PDF already has a watermark"
            } else {
                "PDF already has a header or footer"
            }
            .into());
        }
        let (w, h) = page.display_size(doc);
        if ![w, h]
            .into_iter()
            .all(|v| v.is_finite() && v > 0. && v <= 10_000_000.)
        {
            return Err("Invalid PDF page dimensions".into());
        }
    }
    if watermark {
        return add_watermark(doc, all, &indices, request);
    }
    let mut hf = pdfcraft_edit::HeaderFooter {
        font_size: 10.0,
        margins: [18.0; 4],
        start_number: first as u32 + 1,
        ..Default::default()
    };
    if let Some(start) = request.get("startNumber") {
        hf.start_number = start
            .as_u64()
            .filter(|n| (1..=99999).contains(n))
            .ok_or("Invalid PDF start number")? as u32;
    }
    let slot = match request.get("position").map(J::as_str) {
        Some(Some("topLeft")) => 0,
        Some(Some("topCenter")) => 1,
        Some(Some("topRight")) => 2,
        Some(Some("bottomLeft")) => 3,
        None | Some(Some("bottomCenter")) => 4,
        Some(Some("bottomRight")) => 5,
        _ => return Err("Invalid PDF number position".into()),
    };
    if let Some(size) = request.get("size") {
        hf.font_size = size
            .as_u64()
            .filter(|n| (8..=18).contains(n))
            .ok_or("Invalid PDF number size")? as f64;
    }
    let last = (hf.start_number as usize + indices.len() - 1).to_string();
    let width = hf.font.width(&last, hf.font_size, false, false);
    for &i in &indices {
        let (w, h) = all[i].display_size(doc);
        if w < width + 36.0 || h < hf.font_size + 18.0 {
            return Err("PDF page too small for numbers".into());
        }
    }
    hf.text[slot] = "<<1>>".into();
    pdfcraft_edit::add_header_footer(doc, &indices, &hf, false, &Default::default())
        .map_err(|e| e.to_string())
}

// Clone inherited resources onto the selected page and reserve a free name.
// Never replace an unrelated font or graphics state that uses the same key.
fn attach(
    doc: &Document,
    resources: &mut Dict,
    kind: &[u8],
    prefix: &str,
    item: Object,
) -> Result<String, String> {
    let mut group = match resources.get(kind) {
        None => Dict::new(),
        Some(obj) => doc.dict(obj).ok_or("Invalid PDF resources")?,
    };
    let name = (0..=group.len())
        .map(|i| format!("{prefix}{i}"))
        .find(|key| !group.contains(key.as_bytes()))
        .ok_or("Missing resource name")?;
    group.set(name.as_bytes().to_vec(), item);
    resources.set(kind.to_vec(), Object::Dict(group));
    Ok(name)
}

// PDFCraft's standard text watermarks only support WinAnsi and Thai.
// Use its stamp API and one shared embedded face for Cyrillic and Latin.
fn add_watermark(
    doc: &mut Document,
    all: &[Page],
    indices: &[usize],
    request: &J,
) -> Result<(), String> {
    let text = request["text"]
        .as_str()
        .map(str::trim)
        .filter(|s| {
            !s.is_empty() && s.encode_utf16().count() <= 80 && !s.chars().any(char::is_control)
        })
        .ok_or("Invalid PDF watermark")?;
    let opacity = request["opacity"]
        .as_u64()
        .filter(|n| (5..=80).contains(n))
        .ok_or("Invalid PDF opacity")? as f64
        / 100.;
    let angle = if request["diagonal"]
        .as_bool()
        .ok_or("Invalid PDF watermark angle")?
    {
        45_f64
    } else {
        0.
    };
    let (sin, cos) = angle.to_radians().sin_cos();
    let unsupported = "The PDF insertion font does not support all characters in this text";
    let face = document_latin_fonts(false)
        .into_iter()
        .find(|f| embedding::covers(f.bytes, text))
        .ok_or(unsupported)?;
    let (_, family) = embedding::names(face.bytes)?;
    let mut fonts = Dict::new();
    let key = embedding::embed(doc, &mut fonts, face.bytes, &family)?;
    let font = fonts.get(key.as_bytes()).ok_or(unsupported)?;
    let metrics = Metrics::from_dict(doc, &doc.dict(font).ok_or(unsupported)?);
    let encoded = metrics.encode(text).ok_or(unsupported)?;
    let advance = metrics
        .codes(&encoded)
        .into_iter()
        .map(|(code, _)| metrics.width(code))
        .sum::<f64>();
    let height = metrics.ascent - metrics.descent;
    if !(advance.is_finite() && advance > 0. && height.is_finite() && height > 0.) {
        return Err(unsupported.into());
    }
    let mut state = Dict::new();
    state.set(b"Type".to_vec(), Object::name("ExtGState"));
    state.set(b"ca".to_vec(), Object::Real(opacity));
    let state = doc.add(state);
    for &i in indices {
        let page = &all[i];
        let (w, h) = page.display_size(doc);
        // Fit the whole rotated box in the visible area, also on landscape pages.
        let size = (0.72
            * (w / (advance * cos + height * sin)).min(h / (advance * sin + height * cos)))
        .min(300.);
        if size < 4. {
            return Err("PDF watermark too long".into());
        }
        let mut resources = match page.dict.get(b"Resources") {
            None => Dict::new(),
            Some(obj) => doc.dict(obj).ok_or("Invalid PDF resources")?,
        };
        let face = attach(doc, &mut resources, b"Font", "OmniWM", font.clone())?;
        let gs = attach(
            doc,
            &mut resources,
            b"ExtGState",
            "OmniAlpha",
            Object::Ref(state),
        )?;
        let view = page.view_matrix(doc).map(|n| format!("{n:.9}")).join(" ");
        let mut stream = format!(
            "q\n/Artifact <</Type /Pagination /Subtype /Watermark>> BDC\n{view} cm\n/{gs} gs\n0.25 g\n{cos:.8} {sin:.8} {:.8} {cos:.8} {:.6} {:.6} cm\nBT /{face} {size:.6} Tf\n{:.6} {:.6} Td\n",
            -sin,
            w / 2.,
            h / 2.,
            -advance * size / 2.,
            -(metrics.ascent + metrics.descent) * size / 2.
        );
        write_text_hex(&mut stream, &encoded).map_err(|e| e.to_string())?;
        stream.push_str("ET\nEMC\nQ\n");
        stamp_text(doc, page, i, "Watermark", stream, resources)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::super::{
        blank_page, pages, parse, reading_blocks_checked, save, set_order, tests::apply as edit,
    };
    use super::*;
    use serde_json::json;

    fn sample() -> Vec<u8> {
        let mut doc = Document::new_empty();
        let pages =
            [(595., 842.), (595., 842.), (842., 595.)].map(|(w, h)| blank_page(&mut doc, w, h));
        set_order(&mut doc, &pages).unwrap();
        save(&doc).unwrap()
    }
    fn text(doc: &Document, page: usize) -> String {
        reading_blocks_checked(doc, page)
            .unwrap()
            .blocks
            .into_iter()
            .map(|b| b.text)
            .collect()
    }
    fn watermark() -> J {
        json!({"action":"watermark","page":1,"through":2,"text":"ПРОЕКТ 42","diagonal":false,"opacity":25})
    }
    #[test]
    fn number_positions_restart_after_cover_and_preserve_unselected_pages() {
        for pos in [
            "topLeft",
            "topCenter",
            "topRight",
            "bottomLeft",
            "bottomCenter",
            "bottomRight",
        ] {
            let req = json!({"action":"number_pages","page":1,"through":2,"position":pos,"size":14,"startNumber":1});
            let numbered = edit(&sample(), req.clone()).unwrap();
            let doc = parse(&numbered).unwrap();
            assert!(text(&doc, 0).is_empty());
            for i in [1, 2] {
                let (w, h) = pages(&doc)[i].display_size(&doc);
                let block = reading_blocks_checked(&doc, i).unwrap().blocks.remove(0);
                assert_eq!(block.text, i.to_string());
                assert_eq!(block.size, 14.);
                let [x, y, right, _] = block.rect;
                assert_eq!(
                    y > h / 2.,
                    pos.starts_with("top"),
                    "{pos}: {:?}",
                    block.rect
                );
                if pos.ends_with("Left") {
                    assert!(x < 30.);
                } else if pos.ends_with("Right") {
                    assert!(right > w - 30.);
                } else {
                    assert!((x + right - w).abs() < 4.);
                }
            }
            assert_eq!(
                edit(&numbered, req).unwrap_err(),
                "PDF already has a header or footer"
            );
        }
    }

    #[test]
    fn watermark_reuses_font_and_preserves_numbers_in_mixed_orientation() {
        let numbered = edit(
            &sample(),
            json!({"action":"number_pages","page":1,"through":2}),
        )
        .unwrap();
        let marked = edit(&numbered, watermark()).unwrap();
        let doc = parse(&marked).unwrap();
        let all = pages(&doc);
        assert!(text(&doc, 0).is_empty());
        let mut font = None;
        for i in [1, 2] {
            let labels = reading_blocks_checked(&doc, i)
                .unwrap()
                .blocks
                .into_iter()
                .map(|b| b.text)
                .collect::<Vec<_>>();
            assert!(labels.contains(&"ПРОЕКТ 42".to_string()), "{labels:?}");
            assert!(labels.contains(&(i + 1).to_string()));
            let resources = doc.dict(all[i].dict.get(b"Resources").unwrap()).unwrap();
            let fonts = doc.dict(resources.get(b"Font").unwrap()).unwrap();
            let current = fonts.reference(b"OmniWM0").unwrap();
            assert_eq!(*font.get_or_insert(current), current);
            let states = doc.dict(resources.get(b"ExtGState").unwrap()).unwrap();
            let gs = doc.dict(states.get(b"OmniAlpha0").unwrap()).unwrap();
            assert!(matches!(gs.get(b"ca"),Some(Object::Real(v)) if (*v-0.25).abs()<0.001));
        }
        let mut overlapping = watermark();
        overlapping["page"] = json!(0);
        assert_eq!(
            edit(&marked, overlapping).unwrap_err(),
            "PDF already has a watermark"
        );
    }

    #[test]
    fn diagonal_watermark_follows_rotated_page_and_keeps_source_resources() {
        let data = edit(&sample(), json!({"action":"rotate_cw","page":1})).unwrap();
        let mut doc = parse(&data).unwrap();
        let page = pages(&doc)[1].obj;
        let mut fonts = Dict::new();
        let mut font = Dict::new();
        font.set(b"BaseFont".to_vec(), Object::name("Courier"));
        fonts.set(b"OmniWM0".to_vec(), Object::Dict(font.clone()));
        fonts.set(b"PCHelv".to_vec(), Object::Dict(font));
        let mut resources = Dict::new();
        resources.set(b"Font".to_vec(), Object::Dict(fonts));
        doc.update_dict(page, |d| {
            d.set(b"Resources".to_vec(), Object::Dict(resources))
        })
        .unwrap();
        let mut req = watermark();
        req["diagonal"] = json!(true);
        req["through"] = json!(1);
        let marked = edit(&save(&doc).unwrap(), req).unwrap();
        let out = parse(&marked).unwrap();
        let page = &pages(&out)[1];
        let resources = out.dict(page.dict.get(b"Resources").unwrap()).unwrap();
        let fonts = out.dict(resources.get(b"Font").unwrap()).unwrap();
        assert!(fonts.contains(b"OmniWM1"));
        for k in ["PCHelv", "OmniWM0"] {
            assert_eq!(
                out.dict(fonts.get(k.as_bytes()).unwrap())
                    .unwrap()
                    .name(b"BaseFont"),
                Some(&b"Courier"[..])
            );
        }
        assert!(has_mark(&out, page, b"Watermark"));
        assert!(!has_mark(&out, &pages(&out)[2], b"Watermark"));
    }

    #[test]
    fn malformed_or_unsupported_marks_are_rejected() {
        let original = sample();
        for (key, value) in [
            ("startNumber", json!(0)),
            ("startNumber", json!(-1)),
            ("position", json!("middle")),
            ("size", json!(19)),
        ] {
            let mut req = json!({"action":"number_pages","page":0});
            req[key] = value;
            assert!(edit(&original, req).is_err());
        }
        for (key, value) in [
            ("through", json!(3)),
            ("through", json!(0)),
            ("text", json!("   ")),
            ("text", json!("A\nB")),
            ("text", json!("A".repeat(81))),
            ("opacity", json!(0)),
            ("opacity", json!(100)),
            ("diagonal", json!(1)),
        ] {
            let mut req = watermark();
            req[key] = value;
            assert!(edit(&original, req).is_err());
        }
    }
}
