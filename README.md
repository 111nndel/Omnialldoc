# Omnialldoc

Work with Office documents, PDFs and self-contained DjVu files offline on Android, Windows and Linux.
The interface supports English and Russian.

**[Download Omnialldoc](https://github.com/111nndel/Omnialldoc/releases)** · [Portable desktop setup](docs/desktop-portable.txt) · [Build and contribute](CONTRIBUTING.md)

| Editor | What you can do |
| --- | --- |
| DOCX | Edit hyperlinks, split and join paragraphs, format text, navigate headings, edit simple tables and dictate in Russian. |
| XLSX | Split and join columns, adjust values in bulk, fill gaps, replace text, edit formulas, calculate totals, use Goal Seek, sort and filter. |
| PPTX | Present slides with transitions, hide slides, replace text in slides and notes, arrange objects and reorder slide groups. |
| PDF | Search, annotate, export a page to PNG, rotate, number, delete or extract selected pages and add searchable text to scans. |
| DjVu | Read and search DJVU/DJV files, edit metadata, combine files, save or omit pages, add an OCR layer and export PDF, PNG or text. |

On **Home**, tap **Open file** and choose a format to browse your device. The four cards marked **+** create documents. The **DjVu** card opens the book picker directly.

In DOCX, XLSX and PPTX, enable **Whole words only** under **Find and replace** to skip matches inside longer words or identifiers. Search is case-sensitive. In Word, use the microphone on the bottom toolbar to dictate.

Use **File menu → Export to PDF** to print the current document, workbook, slides or DjVu file. For Office formats, choose **Preview** to check page breaks before saving. In DjVu, choose **Export → Export to PDF** for a specific page range. DjVu edits save independent copies. Open a saved copy to apply another change to it.

In PDF and DjVu, choose **Export → Extract text** for the current page, a page list or the whole file. For example, `1, 5-3` reads pages 1, 5, 4 and 3. Pages without a text layer use offline OCR when available. Search highlights words or lines when the book provides text coordinates. For a scan without text, choose **Export → Scan and OCR**. In DjVu and PDF, the full-screen control hides the toolbars. Tap the page or press Back to restore them.

See [editor command coverage](docs/editor-tools.md) for Word revisions, worksheet protection, frozen panes, presentation layouts, PDF forms and offline read-aloud.

In PDF, the protection tools save separate copies. Choose password encryption, select rectangles to remove content or sign with a P12 or PFX file. Review redacted copies before sharing. Encrypted and digitally signed files open read-only.

## Autosave and open files

Edits to writable DOCX, XLSX, PPTX and PDF files are written back to the file you opened. Short typing bursts are combined for 180 ms. Leaving the editor waits for pending changes. Save As keeps the suggested filename and directs subsequent edits to the chosen destination. A new document is kept in the app until you select a destination.

If the provider only allows reading, the source changed elsewhere, or the document needs conversion, the app keeps a local working copy. On Android the system picker grants access to the selected document. A provider may revoke it later. Check the save status in the title bar. Keep an independent backup of important files, especially digitally signed PDFs.

Tap the file count at the top to switch tabs, star a file or close a tab without deleting its copy. A filename search appears above the list when more than five files are open. Inactive documents keep their place on disk and release the editor and its native renderer. Reopen a tab after restarting to resume reading, editing a sheet or reviewing slides.

For more than one place in a file, choose **Bookmarks** from the file menu. Add a name or keep the suggested location. Tap a bookmark to return or use its pencil to rename or delete it. Bookmarks are local to the working copy. They point to positions, so moving or removing content can change what you see there.

## Opening other formats

Choose a document type under **Home → Open file**. The app creates an editable working copy in the format shown below. The source stays untouched. Layout, macros, embedded objects and formulas may change or be lost.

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
