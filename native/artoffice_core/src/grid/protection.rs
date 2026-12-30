use super::{CellRef, Json, Workbook, command_session, json, write};

pub(super) fn set(
    book: Workbook,
    sheet: usize,
    address: &str,
    request: &Json,
) -> Result<Vec<u8>, String> {
    let at = CellRef::parse(address).ok_or("Missing cell")?;
    let protect = request["protect"]
        .as_bool()
        .ok_or("Missing protection mode")?;
    if book.protected_structure || request.get("value").is_some() {
        return Err("Workbook is protected or input pending".into());
    }
    let current = book.sheet(sheet).ok_or("Missing sheet")?;
    if current.protection.is_some() == protect {
        return Err("Sheet protection changed".into());
    }
    let password = request["password"].as_str().ok_or("Missing password")?;
    if password.chars().any(char::is_control) || password.encode_utf16().count() > 255 {
        return Err("Invalid worksheet password".into());
    }
    let mut session = command_session(book, sheet, at)?;
    let command = if protect {
        "review.protectSheet"
    } else {
        "review.unprotectSheet"
    };
    // Always use GridCraft's verification for existing workbook protections.
    session
        .execute(command, json!({"password":password}))
        .map_err(|_| {
            if protect {
                "Could not protect sheet"
            } else {
                "Could not unlock sheet"
            }
            .to_owned()
        })?;
    let doc = session.doc().map_err(|e| e.to_string())?;
    if doc
        .wb
        .sheet(sheet)
        .is_none_or(|s| s.protection.is_some() != protect)
    {
        return Err("Sheet protection unchanged".into());
    }
    write(&doc.wb)
}

#[cfg(test)]
mod tests {
    use super::super::{put, workbook};
    use super::*;
    #[test]
    fn lock_reopen_and_unlock_require_correct_password() {
        let mut b = Workbook::new();
        put(&mut b, 0, "B2", "123").unwrap();
        let lock = json!({"protect":true,"password":"Book77"});
        let bytes = set(b, 0, "B2", &lock).unwrap();
        let mut reopened = workbook(&bytes).unwrap();
        assert!(put(&mut reopened, 0, "B2", "99").is_err());
        assert!(set(reopened, 0, "B2", &lock).is_err());
        assert!(
            set(
                workbook(&bytes).unwrap(),
                0,
                "B2",
                &json!({"protect":false,"password":"incorrect"})
            )
            .is_err()
        );
        let unlocked = set(
            workbook(&bytes).unwrap(),
            0,
            "B2",
            &json!({"protect":false,"password":"Book77"}),
        )
        .unwrap();
        let mut b = workbook(&unlocked).unwrap();
        assert_eq!(b.sheets[0].value(CellRef::new(1, 1)).display(), "123");
        put(&mut b, 0, "B2", "99").unwrap();
    }
    #[test]
    fn optional_password_and_workbook_restrictions() {
        let mut b = Workbook::new();
        b.protected_structure = true;
        let lock = json!({"protect":true,"password":""});
        assert!(set(b, 0, "A1", &lock).is_err());
        let bytes = set(Workbook::new(), 0, "A1", &lock).unwrap();
        let b = workbook(&bytes).unwrap();
        assert!(b.sheets[0].protection.is_some());
        let bytes = set(b, 0, "A1", &json!({"protect":false,"password":""})).unwrap();
        assert!(workbook(&bytes).unwrap().sheets[0].protection.is_none());
    }
}
