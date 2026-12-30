# Omnialldoc 0.95.0

## What's New

- Scan a photo offline and review passport fields without an unnecessary second scan on supported foreign passports. Create a spreadsheet or document from the results.
- Save a separate document as ODT, OTT, FODT, RTF, TXT, Markdown, HTML or TeX. Export the current sheet as CSV or TSV, or a presentation as DeckCraft or a TXT or RTF outline.
- Keep blank paragraphs empty and retain recovery data if switching the autosave destination fails.

- Export the current document, spreadsheet or presentation to PDF from the file menu. Check the paginated result in Preview and save it from there.
- Include document comments, select the current sheet or all visible sheets, fit sheets to a page, or print visible slides with notes or four per page.
- Save a range of DjVu pages, omit a range, combine two files, or edit the title and author in a new copy. The original stays open.
- Use Goal Seek on a spreadsheet formula and undo a successful change. Add page numbers to a selected PDF range.
- Add a searchable text layer to a scanned DjVu page using offline OCR. Read a page with text aloud using an installed Android voice.
- Convert a DjVu file or a range of pages to PDF with the native streaming writer.
- Update djvu-rs to revision 8cbd20093f1d.

## Known Limitations

- Text conversions are limited to 4 MiB. CSV and TSV contain displayed values only. Presentation outlines include visible slides only.
- File inputs, the combined size of a merge and each output are limited to 64 MiB. DjVu support requires a self-contained file.
- DjVu edits create separate files. Open the saved file to continue editing it. Existing text layers are protected.
- DjVu export lowers the raster resolution of the selected range when a colour scan would exceed 4.2 megapixels. Scans marked as 0 or 1 dpi use 300 dpi for printing. The PDF preview is read-only. Fonts and complex layouts may differ from the original. Workbook export accepts up to 1,999 print pages.
