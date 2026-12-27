# Omnialldoc

Edit Office documents and PDFs and read DjVu books offline on Android, Windows and Linux.
The interface supports English and Russian.

**[Download Omnialldoc](https://github.com/111nndel/Omnialldoc/releases)** · [Portable desktop setup](docs/desktop-portable.txt) · [Build and contribute](CONTRIBUTING.md)

| Editor | What you can do |
| --- | --- |
| DOCX | Edit hyperlinks, split and join paragraphs, format text, navigate headings, edit simple tables and dictate in Russian. |
| XLSX | Split and join columns, adjust values in bulk, fill gaps, replace text, edit formulas, calculate totals, sort and filter. |
| PPTX | Present slides with transitions, hide slides, replace text in slides and notes, arrange objects and reorder slide groups. |
| PDF | Search, annotate, export a page to PNG, rotate, delete or extract selected pages and add searchable text to scans. |
| DjVu | Read single-page and bundled DJVU/DJV files, zoom into scans, search embedded text and export PNG or text with offline OCR fallback. |

## Opening other formats

Choose a document type under **Open a file**. The app creates an editable working copy in the format shown below. The source stays untouched. Layout, macros, embedded objects and formulas may change or be lost.

| Working copy | Import formats |
| --- | --- |
| DOCX | DOC, DOT, DOCM, DOTX, DOTM, ODT, OTT, FODT, RTF, TXT, TEXT, MD, MARKDOWN, HTML, HTM, XHTML, MHT, MHTML, TEX, LTX, LATEX, Word XML, WordCraft JSON |
| XLSX | XLS, XLT, XLSB, XLSM, XLTX, XLTM, ODS, CSV, TSV, TAB, TXT, SLK, HTML and HTM tables, GridCraft JSON and SCJSON |
| PPTX | PPT, PPS, POT, PPTM, PPSM, PPSX, POTM, POTX, DECKCRAFT, TXT, RTF, MD and MARKDOWN outlines |

On Android, a shared text file opens in Word by default. Choose Spreadsheet or Presentation in the app to interpret the same text as a table or slide outline. Password-protected imports and indirect multi-file DjVu books are unsupported.

**Android upgrade.** On 0.83.0 or earlier, install the next signed APK from Releases over the existing app once. The repository address has changed.

**Preview software.** Save a copy and check complex layouts before sharing.
Documents and recognition stay on your device. Android uses the internet for optional updates.

[Offline models](docs/capture.md) · [Platform support](docs/platform-boundaries.md) · [Build verification](docs/CI_AND_SIGNING.md)

Independent project. Product names identify file formats and compatible software.
[MIT license](LICENSE) · [Third-party licenses and notices](THIRD_PARTY_NOTICES.md)
