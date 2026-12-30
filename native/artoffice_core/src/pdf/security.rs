//! Copy-only exports. Never silently remove protection or invalidate a signature.
use super::{
    Arc, Document, J, MAX_INPUT_BYTES, Meta, NewAnnotation, Page, SaveOptions, Shape, Style,
    add_annotation, pages, parse, save, write_full,
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use pdfcraft_crypt::{Algorithm, NewEncryption, effective_password};
use pdfcraft_sign::{SignOptions, Status, TrustStore};
use zeroize::Zeroizing;

pub(super) fn export(
    doc: &mut Document,
    page: &Page,
    index: usize,
    j: &J,
    action: &str,
) -> Result<Vec<u8>, String> {
    if doc.security().is_some()
        || doc.embedded_files_locked()
        || doc.permissions().is_some_and(|p| !p.modify())
        || pdfcraft_sign::has_signatures(doc)
        || doc
            .root()
            .is_some_and(|r| doc.get(r).as_dict().is_some_and(|d| d.contains(b"Perms")))
    {
        return Err("Protected or signed PDF".into());
    }
    let out = match action {
        "encrypt_pdf" => encrypt(doc, j)?,
        "sign_pdf" => sign(doc, index, j)?,
        "redact_pdf" => redact(doc, page, index, j)?,
        _ => return Err("Invalid PDF export".into()),
    };
    if out.len() > MAX_INPUT_BYTES {
        return Err("PDF output larger than 64 MiB".into());
    }
    Ok(out)
}

fn encrypt(doc: &mut Document, j: &J) -> Result<Vec<u8>, String> {
    let password = j["password"]
        .as_str()
        .filter(|v| !v.trim().is_empty() && v.len() <= 127 && !v.chars().any(char::is_control))
        .ok_or("Invalid PDF password")?;
    let algorithm = Algorithm::Aes256;
    let prepared = Zeroizing::new(effective_password(algorithm, password));
    if prepared.as_slice() != password.as_bytes() {
        return Err("Invalid PDF password".into());
    }
    let mut seed = Zeroizing::new([0u8; 32]);
    getrandom::fill(&mut *seed).map_err(|_| "No system randomness")?;
    let count = pages(doc).len();
    doc.set_encryption(&NewEncryption {
        algorithm,
        user_password: password,
        owner_password: password,
        permissions: -4,
        encrypt_metadata: true,
        seed: *seed,
    })
    .map_err(|_| "Encryption failed")?;
    let bytes =
        Arc::new(write_full(doc, &SaveOptions::default()).map_err(|_| "Encryption failed")?);
    let check = Document::open_with_password(bytes.clone(), Some(password))
        .map_err(|_| "Encryption failed")?;
    if check.security().is_none()
        || pages(&check).len() != count
        || Document::open(bytes.clone()).is_ok()
    {
        return Err("Encryption failed".into());
    }
    drop(check);
    Ok(Arc::unwrap_or_clone(bytes))
}

fn sign(doc: &Document, index: usize, j: &J) -> Result<Vec<u8>, String> {
    let password = j["password"]
        .as_str()
        .filter(|s| s.len() <= 1024)
        .ok_or("Invalid signing identity")?;
    let payload = j["identity"]
        .as_str()
        .filter(|s| s.len() <= 1_398_104)
        .ok_or("Invalid signing identity")?;
    let bytes = Zeroizing::new(
        STANDARD
            .decode(payload)
            .map_err(|_| "Invalid signing identity")?,
    );
    if bytes.len() > 1024 * 1024 {
        return Err("Invalid signing identity".into());
    }
    let id =
        pdfcraft_sign::pkcs12::open(&bytes, password).map_err(|_| "Invalid signing identity")?;
    let date = j["date"]
        .as_str()
        .filter(|s| {
            s.len() == 17
                && s.starts_with("D:")
                && s.ends_with('Z')
                && s.as_bytes()[2..16].iter().all(u8::is_ascii_digit)
        })
        .ok_or("Invalid signing date")?;
    let opts = SignOptions {
        page: index,
        date: date.into(),
        ..Default::default()
    };
    let raw = pdfcraft_sign::sign(doc, &id, &opts).map_err(|_| "PDF signing failed")?;
    let reopened = parse(&raw)?;
    // Verify integrity against the selected leaf. Trust and revocation are separate.
    let trust = TrustStore {
        certs: vec![id.certificate.clone()],
    };
    let checked = pdfcraft_sign::signatures(&reopened, &raw, &trust);
    if !checked.iter().any(|s| {
        s.signed
            && s.status == Status::Valid
            && s.signed_len == raw.len()
            && s.certificate
                .as_ref()
                .is_some_and(|c| c.raw == id.certificate.raw)
    }) {
        return Err("PDF signature verification failed".into());
    }
    Ok(raw)
}

fn redact(doc: &mut Document, page: &Page, index: usize, j: &J) -> Result<Vec<u8>, String> {
    if !pdfcraft_redact::marks(doc).is_empty() {
        return Err("PDF has pending redactions".into());
    }
    let rects = j["rects"]
        .as_array()
        .filter(|l| !l.is_empty() && l.len() <= 128)
        .ok_or("Invalid redaction")?;
    let (w, h) = page.display_size(doc);
    let [a, b, c, d, e, f] = page.view_matrix(doc);
    let mut quads = vec![];
    for rect in rects {
        let coords = rect
            .as_array()
            .filter(|v| v.len() == 4)
            .ok_or("Invalid redaction")?;
        let axis = |i: usize| {
            coords[i]
                .as_f64()
                .filter(|v| (0.0..=1.0).contains(v))
                .ok_or("Invalid redaction")
        };
        let (x0, y0, x1, y1) = (axis(0)?, axis(1)?, axis(2)?, axis(3)?);
        if x0 >= x1 || y0 >= y1 {
            return Err("Invalid redaction".into());
        }
        // UI uses normalized top-left coordinates on the rotated crop box.
        let user = |x: f64, y: f64| {
            (
                a * x * w + c * (1. - y) * h + e,
                b * x * w + d * (1. - y) * h + f,
            )
        };
        let (l, t) = user(x0, y0);
        let (r, bottom) = user(x1, y1);
        if ![l, r, t, bottom].iter().all(|v| v.is_finite())
            || (l - r).abs() < 0.1
            || (t - bottom).abs() < 0.1
        {
            return Err("Invalid redaction".into());
        }
        quads.push(pdfcraft_annot::rect_quad([
            l.min(r),
            t.min(bottom),
            l.max(r),
            t.max(bottom),
        ]));
    }
    let shape = Shape::Redact {
        quads,
        overlay: String::new(),
        look: Default::default(),
    };
    let mark = NewAnnotation {
        page: index,
        style: Style::default_for(&shape),
        shape,
        contents: String::new(),
        author: String::new(),
    };
    add_annotation(doc, &mark, &Meta::default()).map_err(|_| "Redaction failed")?;
    let report = pdfcraft_redact::apply(doc, Some(&[index])).map_err(|_| "Redaction failed")?;
    if report.still_holding.total() != 0 || report.still_holding.unsearched {
        return Err("Redaction could not be verified".into());
    }
    save(doc)
}

#[cfg(test)]
mod tests {
    use super::super::{blank_page, reading_blocks_checked, set_order, tests::apply};
    use super::*;
    use serde_json::json;
    fn pdf() -> Vec<u8> {
        let mut d = Document::new_empty();
        let p = blank_page(&mut d, 595., 842.);
        set_order(&mut d, &[p]).unwrap();
        save(&d).unwrap()
    }
    #[test]
    fn encryption_round_trip_and_randomness() {
        let source = pdf();
        let encrypt = |s: &str| {
            apply(
                &source,
                json!({"action":"encrypt_pdf","password":s,"page":0}),
            )
        };
        let pwd = "Тест 42";
        let first = encrypt(pwd).unwrap();
        assert_ne!(first, encrypt(pwd).unwrap());
        assert!(encrypt("  ").is_err());
        assert!(encrypt(&"я".repeat(64)).is_err());
        let bytes = Arc::new(first);
        assert!(Document::open_with_password(bytes.clone(), Some("wrong")).is_err());
        assert!(Document::open_with_password(bytes, Some(pwd)).is_ok());
    }
    #[test]
    fn redaction_removes_only_selected_text_even_after_rotation() {
        let text = |input: &[u8]| {
            reading_blocks_checked(&parse(input).unwrap(), 0)
                .unwrap()
                .blocks
                .into_iter()
                .map(|b| b.text)
                .collect::<Vec<_>>()
                .join(" ")
        };
        let mut source = pdf();
        for (y, word) in [(0.1, "Private"), (0.7, "Public")] {
            source = apply(
                &source,
                json!({"action":"insert_text","page":0,"text":word,"x":0.1,"y":y,"size":16}),
            )
            .unwrap();
        }
        let rotated = apply(&source, json!({"action":"rotate_cw","page":0})).unwrap();
        for (input, rect) in [
            (&source, json!([0.01, 0.02, 0.7, 0.35])),
            (&rotated, json!([0.65, 0.01, 0.98, 0.7])),
        ] {
            let out = apply(
                input,
                json!({"action":"redact_pdf","page":0,"rects":[rect]}),
            )
            .unwrap();
            assert!(!text(&out).contains("Private"));
            assert!(text(&out).contains("Public"));
        }
        for rect in [json!([0., 0., 1.1, 0.2]), json!([0., 0., 0., 0.2])] {
            assert!(
                apply(
                    &source,
                    json!({"action":"redact_pdf","page":0,"rects":[rect]})
                )
                .is_err()
            );
        }
    }
    #[test]
    fn sign_and_reopen_with_pkcs12() {
        use pdfcraft_sign::{Certificate, DigitalId, Name, PrivateKey, Time, pkcs12};
        let key = PrivateKey::generate_p256().unwrap();
        let from = Time {
            year: 2026,
            month: 1,
            day: 1,
            hour: 0,
            minute: 0,
            second: 0,
        };
        let certificate = Certificate::self_signed(
            &Name::build("Local Test", "", "", "", ""),
            &key,
            from,
            2,
            &[1],
        )
        .unwrap();
        let id = DigitalId {
            key,
            certificate,
            chain: vec![],
            friendly_name: None,
        };
        let p12 = pkcs12::write(&id, "Test password").unwrap();
        let mut req = json!({"action":"sign_pdf","page":0,"identity":STANDARD.encode(p12),"password":"wrong","date":"D:20260601000000Z"});
        let source = pdf();
        assert!(apply(&source, req.clone()).is_err());
        req["password"] = json!("Test password");
        let signed = apply(&source, req).unwrap();
        assert!(signed.starts_with(&source));
        assert!(pdfcraft_sign::has_signatures(&parse(&signed).unwrap()));
        assert!(
            apply(
                &signed,
                json!({"action":"encrypt_pdf","page":0,"password":"another"})
            )
            .is_err()
        );
    }
}
