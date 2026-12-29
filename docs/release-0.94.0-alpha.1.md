# Omnialldoc 0.94.0

## What's New

- In DOCX, XLSX and PPTX, choose **Whole words only** in **Find and replace** to change “cat” while keeping “catalog” and “cat2”. This also works in speaker notes when you include them.
- In PDF and DjVu, open **Export → Extract text → Page list**. Enter individual pages or ranges in any order, then copy the text or save a TXT file. The dialog reuses recently extracted text, including offline OCR results.
- Android checks writable originals while reading them. The viewer can reuse a visible page for a queued thumbnail.
- Updated the Android file picker, speech runtime and build tools.

## Known Limitations

- Replacement is case-sensitive. Word searches body paragraphs. Spreadsheet edits skip numbers, formulas and hidden cells.
- DjVu originals remain read-only. OCR accuracy depends on scan quality and requires the offline models. Page lists reject duplicate or out-of-range numbers.
- This preview targets Android ARM64.
