# Omnialldoc 0.96.0

## What's New

- Edit documents in Pages view with automatic page breaks, columns and margins. Tap text to edit or the page number to jump.
- Highlight numbers inside or outside a range, match text without case sensitivity and flag spreadsheet errors.
- Preview bold, italic, underline, sizes, colours and alignment on slides. Apply a text box edit and its formatting together.
- Place PDF numbers at the top or bottom, restart numbering after a cover and add horizontal or diagonal text watermarks.
- Share a copy from any editor using the Android share sheet. Autosave stays with the current file.
- Export the active sheet to HTML. Include comments in TXT, Markdown or HTML documents and speaker notes in TXT slide outlines when needed.
- Update the DjVu engine to its first stable API release, djvu-rs 1.0.0.
- Read bundled DjVu books up to 256 MiB. Search, zoom and recognize text on individual pages.
- Save space when merging DjVu files that share identical dictionaries.
- Open File information in any editor to see the full filename and size.
- Count words, characters and paragraphs in a document. Inspect the active sheet’s data range, filled cells and formulas. Check hidden slides and speaker notes.
- Check for searchable text on a PDF or DjVu page without running OCR.
- Inspect PDF page dimensions and copying permissions, or see a DjVu scan’s resolution, title and author.
- Reopen a working copy and export in the original format when supported. CSV remembers the detected comma, semicolon or tab.

## Known Limitations

- Tables use the continuous editor for changes. Tracked edits refresh the printed page when applied.
- Sharing uses the working format. PDFs that restrict copying hide the command.
- HTML table exports support ranges up to 100,000 cells. Text exports are limited to 4 MiB.
- DjVu files over 64 MiB open read-only, with PDF export unavailable.
- DjVu checks for duplicate dictionaries in merged files up to 16 MiB.
- Copies created before this version may lack import information. CSV and TSV contain the current sheet’s values only.
- File information reports whether a PDF contains a digital signature. It does not validate the signature.
