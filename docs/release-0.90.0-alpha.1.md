# Omnialldoc 0.90.0

Open older Office files and read DjVu books offline on Android, Windows and Linux.

## What's New

- Writable DOCX, XLSX, PPTX and PDF files autosave under their existing names. Save As selects a new destination. The app keeps a local copy if the source changes elsewhere or access is lost.
- Switch between open files, including multiple books or documents of the same kind. Tabs and reading positions survive a restart.

- Word imports DOC and DOT, OpenDocument text, RTF, plain text, Markdown, HTML, MHTML, LaTeX and Word XML into editable DOCX copies.
- Excel imports XLS, XLSB, ODS, delimited text and SYLK into XLSX. Select Spreadsheet to read a TXT file as a tab-separated table.
- PowerPoint imports PPT, PPS, POT, DeckCraft decks and text outlines into PPTX. Select Presentation to outline slides from Markdown, RTF or plain text.
- Choose DjVu in Open a file. Scroll continuously or turn individual pages, zoom into scans, use thumbnails and the outline, find pages by embedded text and export text or a page image. Text extraction can use the existing offline OCR on scanned pages.
- Android can receive documents from file managers and other apps. Recent files and favorites keep the converted working copy or the original DjVu book.

## Known Limitations

- DOC, XLS and PPT target Office 97–2003. Saving uses DOCX, XLSX or PPTX. Check layout, objects and formulas after importing. Macros are not run. Password-protected imports are unsupported.
- DjVu is read-only and requires a self-contained file. Search lists matching pages, one result per page. Books split across external files require bundling first.
- Input and converted packages are limited to 64 MiB. Unpacked text imports are limited to 4 MiB. DjVu supports up to 10,000 pages within the decoder's memory limits.
