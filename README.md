# Omnialldoc

Open-source Android office suite for documents, spreadsheets, presentations, PDF and DjVu. Five Rust engines, a Flutter interface written in Dart, and English and Russian menus.

**Offline OCR** reads text from a photo or the camera and fills in supported document fields. Review the values, then create an editable document or spreadsheet. You can also copy the text, save it as TXT or dictate directly into a document.

**[Download the Android APK](https://github.com/111nndel/Omnialldoc/releases)** · [Scanner and dictation](docs/capture.md) · [Build and contribute](CONTRIBUTING.md)

<details>
<summary>See passport recognition in English</summary>

<img src="docs/images/passport-ocr.png" width="300" alt="Five editable passport fields with options to create a spreadsheet or document">

The scanner read the [U.S. Department of State sample passport](https://travel.state.gov/en/passports/apply/help/security-design.html). The name and number are flagged for review.

</details>

## Editors

| File | Tools |
| --- | --- |
| Documents · DOCX | Edit in pages or continuous text, format paragraphs, edit tables, track changes, add citations and dictate. |
| Spreadsheets · XLSX | Edit formulas, highlight values and errors, sort, filter, use Goal Seek and inspect charts. |
| Presentations · PPTX | Format slide text, edit notes, arrange objects and present with transitions. |
| PDF | Search, annotate, fill forms, add page numbers and watermarks, and run OCR on scans. |
| DjVu | Search, read aloud, combine files, extract pages, edit metadata and add a text layer. |

**File menu → File information** shows the full name, size and statistics for the open file. **Share a copy** opens the Android share sheet with the current working file and leaves autosave in place.

Use **File menu → Export to PDF** to preview a document, spreadsheet, presentation or DjVu file before saving. [All editor tools](docs/editor-tools.md)

## Saving files

Writable DOCX, XLSX, PPTX and PDF files autosave to the original. **Save as** switches autosave to the new file. Imported files use a local working copy. DjVu edits and exports always create separate copies.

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

Android is the active platform. [Windows and Linux builds are archived](docs/desktop-portable.txt). Additional e-book formats are planned.

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Build checks](docs/CI_AND_SIGNING.md)
