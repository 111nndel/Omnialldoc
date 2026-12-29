# Omnialldoc 0.94.0

## What's New

- Search connected tools under **All features** in the document, spreadsheet, presentation and PDF panels.
- Choose page margins, paper size, orientation and columns for a DOCX. Adjust text zoom and switch to reading mode without editing the file.
- Add, edit and delete classic XLSX cell notes. Set limits for whole numbers on the selected range. Pinch to zoom and drag row or column headers as before.
- Insert a slide using a layout from the current PPTX. Presenter mode shows notes and the next visible slide on the same device.
- Draw on PDF pages, highlight by hand, place check marks and add a handwritten signature. Undo individual strokes before applying the drawing or undo the entire drawing in the editor.

- In DOCX, XLSX and PPTX, choose **Whole words only** in **Find and replace** to change “cat” while keeping “catalog” and “cat2”. This also works in speaker notes when you include them.
- In PDF and DjVu, open **Export → Extract text → Page list**. Enter individual pages or ranges in any order, then copy the text or save a TXT file. The dialog reuses recently extracted text, including offline OCR results.
- Android checks writable originals while reading them. The viewer can reuse a visible page for a queued thumbnail.
- Updated the Android file picker, speech runtime and build tools.

## Known Limitations

- DOCX page options apply to all sections. The editor displays continuous single-column text.
- The spreadsheet checks literal whole-number limits on direct input. It does not evaluate arbitrary validation formulas. Threaded discussions cannot be overwritten by the note editor.
- Handwritten signatures are ink annotations and do not certify a PDF.

- Replacement is case-sensitive. Word searches body paragraphs. Spreadsheet edits skip numbers, formulas and hidden cells.
- DjVu originals remain read-only. OCR accuracy depends on scan quality and requires the offline models. Page lists reject duplicate or out-of-range numbers.
- This preview targets Android ARM64.
