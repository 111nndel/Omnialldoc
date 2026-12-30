# Omnialldoc 0.94.0

## What's New

- Track text changes in Word and accept or reject revisions. Compare matching paragraphs in two DOCX files and import selected changes for review.
- Freeze spreadsheet rows and columns. Protect or unlock a worksheet and review recent edits.
- Create and edit slide tables, reuse embedded pictures, change layouts and master graphics, and resize the presentation.
- Fill supported PDF forms. Read the current page aloud with an installed offline Russian or English voice on Android.
- Save a PDF copy with AES-256 password protection, remove content from selected rectangles or sign a copy with a P12 or PFX identity.
- Insert pictures in documents, presentations and PDF pages. Replace, turn or remove individual PDF images.
- Add DOCX comments and footnotes, reply to comments, resolve threads and insert a table of contents from heading levels 1–3.
- Cite a book in DOCX or reuse a source from the document.
- Insert Excel tables, charts and sparklines. Create a pivot report on a new sheet and refresh it from the source data.
- Reuse the current sheet layout while scrolling between spreadsheet windows.
- Configure iterative calculations in XLSX and highlight numeric values above, below or equal to a threshold.

- Search connected tools under **All features** in the document, spreadsheet, presentation and PDF panels.
- Choose page margins, paper size, orientation and columns for a DOCX. Adjust text zoom and switch to reading mode without editing the file.
- Add, edit and delete classic XLSX cell notes. Set limits for whole numbers on the selected range. Pinch to zoom and drag row or column headers as before.
- Apply a theme to slides sharing a master. Add an entrance to a shape or picture and step through it in the slide show.
- Insert a slide using a layout from the current PPTX. Presenter mode shows notes and the next visible slide on the same device.
- Draw on PDF pages, highlight by hand, place check marks and add a handwritten signature. Undo individual strokes before applying the drawing or undo the entire drawing in the editor.

- In DOCX, XLSX and PPTX, choose **Whole words only** in **Find and replace** to change “cat” while keeping “catalog” and “cat2”. This also works in speaker notes when you include them.
- Update djvu-rs to main at `e73a383a8f09`. Keep previews and zoomed regions on the same pixel grid at fractional scales, including rotated scans.
- In PDF and DjVu, open **Export → Extract text → Page list**. Enter individual pages or ranges in any order, then copy the text or save a TXT file. The dialog reuses recently extracted text, including offline OCR results.
- Android checks writable originals while reading them. The viewer can reuse a visible page for a queued thumbnail.
- Updated the Android file picker, speech runtime and build tools.

## Known Limitations

- DOCX paragraphs with inline objects stay locked for plain text editing. Update the contents field in Word after changing headings. The field omits page numbers.
- The mobile conditional format editor supports one simple numeric fill per range. Imported complex rules are left alone.

- DOCX page options apply to all sections. The editor displays continuous single-column text.
- The spreadsheet checks literal whole-number limits on direct input. It does not evaluate arbitrary validation formulas. Threaded discussions cannot be overwritten by the note editor.
- Word comparison requires matching document structure. It compares simple paragraph text and skips complex objects. Changing worksheet protection clears undo history.
- Signed and encrypted PDFs open read-only. Redaction affects the selected areas on one page. Review the saved copy before sharing.
- Certificate signing checks the signature against the selected identity. It does not check certificate trust or revocation. Handwritten signatures are ink annotations.

- Replacement is case-sensitive. Word searches body paragraphs. Spreadsheet edits skip numbers, formulas and hidden cells.
- DjVu originals remain read-only. OCR accuracy depends on scan quality and requires the offline models. Page lists reject duplicate or out-of-range numbers.
- This preview targets Android ARM64.
