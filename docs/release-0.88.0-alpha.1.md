# Omnialldoc 0.88.0

Split and join paragraphs, split spreadsheet columns, fill gaps, replace text in cells or slides, and rotate or delete selected PDF pages.

## What's New

- Word — use Home > Paragraph to split at the cursor or join with the next paragraph. The cursor stays at the join. Text runs keep their character formatting. Joining removes the paragraph boundary without inserting a space and keeps the first paragraph's layout.
- Excel — select a single column and open Data > Text to columns. Pick a comma, semicolon, space, tab, line break or vertical bar. Fields stay literal, including leading zeros and text starting with an equals sign. Occupied or hidden destinations block the edit.
- Excel — Home > Fill range can fill just the blanks from above or from the left. Existing values, hidden cells, formulas and pictures are never overwritten.
- Excel and PowerPoint — Find and replace works on the selected range or the current slide. For an entire presentation, select On all slides. Including speaker notes is optional. Each batch is one edit.
- PDF — Pages > Page list accepts individual pages and intervals such as 5, 2-3, 8-6. Rotate, delete with confirmation or export the selection. Export keeps the specified order and leaves your document open.
- Scanning — updated the Android and desktop RussianDocsOCR engines together. The visa checker now recognizes a name repaired from 0/1 to O/I when the check digits support the repair. Model weights remain at v22.
- Android checks — preparation of the two full ARM64 packages now overlaps the installer scenarios. All device operations still run in order on one emulator.

## Upgrading

Install the signed ARM64 preview over 0.87.0. The application ID and preview signing certificate are unchanged.

## Known Limitations

- Word cannot join across tables, section breaks, explicit page breaks or protected paragraphs.
- Spreadsheet operations are limited to 4,096 cells outside merges, tables and spilled formulas. Delimiters are literal, including inside quotes. Hidden cells, images and formulas interrupt gap filling.
- Replacement is case-sensitive. An empty replacement removes matches. In slides it covers editable top-level text shapes and optionally notes. Paragraphs containing fields or equations are skipped.
- PDF page numbers must be unique. At least one page must remain.
- Android checks run on an API 36 emulator. Installation on individual Android 17 phones is unverified.
