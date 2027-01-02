# Omnialldoc

Open-source Android office suite for documents, spreadsheets, presentations, PDF, DjVu and e-books. **Offline OCR** turns photos into editable text and fills in supported document fields.

**[Download the Android APK](https://github.com/111nndel/Omnialldoc/releases)** · [Scanner and dictation](docs/capture.md) · [All editor tools](docs/editor-tools.md) · [Build and contribute](CONTRIBUTING.md)

## Screenshots

| DOCX | XLSX | PPTX |
| :---: | :---: | :---: |
| [<img src="docs/images/documents.webp" width="240" alt="A heading in Field notes.docx with font, paragraph and list controls">](docs/images/documents.webp) | [<img src="docs/images/budget.gif" width="240" alt="Changing food costs from $98 to $86 updates the budget total and leaves $130 to spend">](docs/images/budget.gif) | [<img src="docs/images/presentations.webp" width="240" alt="A coastal sunset slide with theme, shape fill and background controls">](docs/images/presentations.webp) |
| Format text | Update totals | Design slides |

| PDF | DjVu | OCR |
| :---: | :---: | :---: |
| [<img src="docs/images/pdf.webp" width="240" alt="A two-page itinerary with tools for page numbers, watermarks and rotation">](docs/images/pdf.webp) | [<img src="docs/images/djvu.webp" width="240" alt="The first page of a three-page illustrated guide to the Moon in the DjVu reader">](docs/images/djvu.webp) | [<img src="docs/images/passport-ocr.png" width="240" alt="Five editable fields from a sample passport with options to create a document or spreadsheet">](docs/images/passport-ocr.png) |
| Edit pages | Read scans | Fill fields |

| Home | Book | Open files |
| :---: | :---: | :---: |
| [<img src="docs/images/home.webp" width="240" alt="Six shortcuts and the file picker on the home screen">](docs/images/home.webp) | [<img src="docs/images/book.webp" width="240" alt="Low Tide in FB2 with the shared Read toolbar">](docs/images/book.webp) | [<img src="docs/images/open-files.webp" width="240" alt="Five open tabs with a star and a close button on each">](docs/images/open-files.webp) |
| Open a file | Read a book | Switch tabs |


The scanner example uses a [U.S. Department of State sample passport](https://travel.state.gov/en/passports/apply/help/security-design.html). Review the flagged fields, then create a document or spreadsheet. You can also copy the text or save it as TXT.

## Editors

| File | Tools |
| --- | --- |
| Documents · DOCX | Edit in pages or continuous text, edit tables, refresh the table of contents, track changes and dictate. |
| Spreadsheets · XLSX | Edit formulas, highlight values and errors, add charts and drop-down lists, validate entries and use Goal Seek. |
| Presentations · PPTX | Format selected text, edit notes, animate objects and present with transitions. |
| PDF | Search, annotate, fill forms, add page numbers and watermarks, and recognize multiple scanned pages at once. |
| DjVu | Create books from photos, read aloud, merge, rotate or extract pages and add searchable text. |
| Books | Read EPUB, KEPUB, FB2, FB2.ZIP, MOBI, AZW, AZW3, KFX, LIT and CBZ offline. Scroll across sections, bookmark paragraphs and open **Read** for contents, search and text settings. |

**File menu → File information** shows the full name, size and statistics for the open file. **Share a copy** opens the Android share sheet with the current working file and leaves autosave in place.

Use **File menu → Export to PDF** to preview a document, spreadsheet, presentation or DjVu file before saving.

## Saving files

Writable DOCX, XLSX, PPTX and PDF files autosave to the original. **Save as** switches autosave to the new file. Imported files use a local working copy. DjVu edits and exports always create separate copies. Books open read-only and remember your place on this device. DRM-protected books are unsupported.

**File menu → Save in another format** creates a copy and leaves the current file open. Working copies remember the source format when a matching writer is available, including the detected CSV delimiter.

| Editor | Other export formats |
| --- | --- |
| Documents | ODT, OTT, FODT, RTF, TXT, Markdown, HTML, TeX |
| Spreadsheets | CSV or TSV with the current sheet’s values, or HTML with formatting |
| Presentations | DeckCraft with all slides, or a TXT or RTF outline of visible slides |

Document exports to TXT, Markdown and HTML can include comments. TXT slide outlines can include speaker notes. Both options are off by default.

<details>
<summary>Import formats and limits</summary>

- **Documents** open DOC, DOT, DOCM, DOTX, DOTM, ODT, OTT, FODT, RTF, TXT, TEXT, MD, MARKDOWN, HTML, HTM, XHTML, MHT, MHTML, TEX, LTX, LATEX, WordprocessingML and WordCraft JSON.
- **Spreadsheets** open XLS, XLT, XLSB, XLSM, XLTX, XLTM, ODS, CSV, TSV, TAB, TXT, SLK, HTML and HTM tables, GridCraft JSON and SCJSON.
- **Presentations** open PPT, PPS, POT, PPTM, PPSM, PPSX, POTM, POTX, DeckCraft, TXT, RTF and Markdown outlines.

Conversion can lose macros, embedded objects, formulas and formatting. Check complex files before sharing. Text imports and exports are limited to 4 MiB. Document packages are limited to 64 MiB. Read self-contained, multi-page DjVu files up to 256 MiB. DjVu edits and PDF export require a file of 64 MiB or less.

</details>

On version 0.83.0 or earlier, install the signed APK from Releases over the existing app once to restore updates.

The Android app uses six Rust engines and a Flutter interface written in Dart. Menus are available in English and Russian. [Windows and Linux builds are archived](docs/desktop-portable.txt).

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Build checks](docs/CI_AND_SIGNING.md)
