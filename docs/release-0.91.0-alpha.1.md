# Omnialldoc 0.91.0

## What's New

- Open a DJVU or DJV book directly from the fifth Home card. Compact cards keep long titles on one line. Recent file filters wrap on small screens.
- The tab switcher has a neutral counter and one file picker. Mark favorites in place and search by filename when more than five tabs are open.
- In DjVu and PDF, tap the full-screen button to hide the toolbars. Tap the page or press Back to bring them back.
- Search DjVu books by embedded text. Move between matching words or lines when coordinates are available. For scanned pages, use Scan and OCR in Export to recognize, copy or save text offline.
- Large scans of up to 67,108,864 pixels per page can now open with bounded output sizes. The decoder shares its 64 MiB render cache between active books.
- The reader reuses previews, loads an adjacent page after navigation settles, and uses embedded DjVu thumbnails when available. PDF and DjVu share the same bounded preview cache and zoom controls.

## Known Limitations

- DjVu is read-only. Files must be self-contained and within 64 MiB. Search uses the existing text layer and shows up to 512 results. Without coordinates it can jump to a matching page. OCR runs on demand and does not change the book.
- Saving legacy Office imports still uses editable DOCX, XLSX or PPTX copies. Original DOC, XLS and PPT files are preserved.
