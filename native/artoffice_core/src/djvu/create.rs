//! Encode each scan separately. A multi-page job retains only compressed pages.
use super::{MAX_INPUT_BYTES, Value, parse};
use djvu_rs::{
    Pixmap, djvm,
    djvu_encode::{EncodeQuality, PageEncoder},
};

pub(super) fn photo(png: &[u8]) -> Result<Vec<u8>, String> {
    let raster = crate::pictures::decode_png(png)?;
    let mut image =
        Pixmap::try_new(raster.w, raster.h, 255, 255, 255, 255).map_err(|e| e.to_string())?;
    for (src, dst) in raster
        .buffer
        .chunks_exact(raster.channels)
        .zip(image.data.chunks_exact_mut(4))
    {
        let alpha = if src.len() % 2 == 0 {
            u32::from(*src.last().unwrap())
        } else {
            255
        };
        for i in 0..3 {
            let channel = u32::from(src[if src.len() <= 2 { 0 } else { i }]);
            dst[i] = ((channel * alpha + 255 * (255 - alpha) + 127) / 255) as u8;
        }
    }
    drop(raster);
    let bytes = PageEncoder::from_pixmap(&image)
        .with_quality(EncodeQuality::Photo)
        .with_dpi(200)
        .encode()
        .map_err(|e| e.to_string())?;
    drop(image);
    if bytes.len() > MAX_INPUT_BYTES || parse(&bytes)?.page_count() != 1 {
        return Err("Invalid DjVu image".into());
    }
    Ok(bytes)
}

pub(super) fn bundle(bytes: &[u8], req: &Value) -> Result<Vec<u8>, String> {
    let lengths = req["sizes"]
        .as_array()
        .filter(|v| (2..=32).contains(&v.len()))
        .ok_or("Invalid photo count")?;
    let mut rest = bytes;
    let mut pages = Vec::new();
    for length in lengths {
        let size = length
            .as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .filter(|&n| n > 0 && n <= rest.len())
            .ok_or("Invalid photo size")?;
        let (page, tail) = rest.split_at(size);
        if page.get(12..16) != Some(b"DJVU") || parse(page)?.page_count() != 1 {
            return Err("Expected single DjVu page".into());
        }
        pages.push(page);
        rest = tail;
    }
    if !rest.is_empty() {
        return Err("Trailing DjVu data".into());
    }
    let output = djvm::merge(&pages).map_err(|e| e.to_string())?;
    if output.len() > MAX_INPUT_BYTES || parse(&output)?.page_count() != pages.len() {
        return Err("Invalid DjVu output".into());
    }
    Ok(output)
}

#[test]
fn encode_merge_turn_and_search_scans() {
    use super::{edit, raster};
    use serde_json::json;
    let mut png = Vec::new();
    {
        let mut writer = png::Encoder::new(&mut png, 96, 128);
        writer.set_color(png::ColorType::Rgba);
        writer
            .write_header()
            .unwrap()
            .write_image_data(&[180, 90, 25, 255].repeat(96 * 128))
            .unwrap();
    }
    assert!(photo(b"not png").is_err());
    let p = photo(&png).unwrap();
    let joined = [p.as_slice(), &p].concat();
    let data = bundle(&joined, &json!({"sizes":[p.len(),p.len()]})).unwrap();
    assert!(bundle(&joined, &json!({"sizes":[p.len(),1]})).is_err());
    for bytes in [&p, &data] {
        let book = parse(bytes).unwrap();
        let change = |i| json!({"page":i,"words":[{"text":"Scan","rect":[0.1,0.2,0.6,0.5]}]});
        let changes: Vec<_> = (0..book.page_count()).map(change).collect();
        let searchable = edit::create(
            &book,
            bytes,
            &json!({"action":"ocr_batch","size":bytes.len(),"changes":changes}),
        )
        .unwrap();
        let original = parse(&searchable).unwrap();
        let rotated = edit::create(
            &original,
            &searchable,
            &json!({"action":"rotate_cw","page":0,"size":searchable.len()}),
        )
        .unwrap();
        let copy = parse(&rotated).unwrap();
        assert_eq!(copy.page(0).unwrap().display_width(), 128);
        assert_eq!(original.page(0).unwrap().display_width(), 96);
        assert_eq!(
            copy.page(copy.page_count() - 1)
                .unwrap()
                .text()
                .unwrap()
                .unwrap(),
            "Scan"
        );
        if copy.page_count() > 1 {
            assert_eq!(copy.page(1).unwrap().display_width(), 96);
        }
        assert!(
            raster(
                copy.inner().page(0).unwrap(),
                &json!({"width":120}),
                false,
                None
            )
            .is_ok()
        );
    }
}
