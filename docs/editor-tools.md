# Mobile editor command coverage

The bottom panel uses the ordered labels in lib/ui/office_tool_sections.dart. Each editor supplies its own callbacks and forms. The command search reads the current panel and skips pending entries and inline controls. Adding a working command to a section makes it searchable without maintaining a second list.

## Book reader in 0.98.0

Scroll through sections continuously. Expand **Read** to see your position, browse the contents, search or change typeface, size, spacing and margins. Undo and redo apply to reading settings. Tap text to hide the controls or a picture to zoom. CBZ has a page index.

## Connected in 0.97.0

| Editor | How to use it |
| --- | --- |
| Documents | Tap a simple table cell in Pages view to edit it. Use References → Table of contents to refresh an outline created here from heading levels 1–3. |
| Spreadsheets | Insert → Chart adds bar, area, pie and doughnut charts. Data → Data validation accepts whole numbers, decimals, text length or one list item per line. Tap the arrow beside the formula bar to pick a value. |
| Presentations | Select text in the input field before opening formatting. Apply or clear the selection style to continue typing. With no selection the whole box changes. Under Animation, choose an entrance and duration for a selected object. |
| PDF and DjVu | Export → Recognize multiple pages scans up to 16 pages offline, skipping pages with text or no results. Confirm the page list to commit the PDF edit or save a DjVu copy. Cancel to discard the batch. |
| DjVu | Open file → Create DjVu from photos accepts up to 32 images in order. Use the file menu to save the resulting DjVu on your device. Add photo appends pages to a copy. Page range rotates scans without recompressing them. |

The large-book reader indexes standard independent scans by file offset. Shared dictionaries, global metadata, outlines and nonstandard layouts use the full catalog reader.

## Connected in 0.96.0

**File menu → File information** shows the current working file’s name and size in bytes.

| Editor | Details |
| --- | --- |
| Documents | Words, characters with and without spaces, and paragraphs. Includes table cells, linked text boxes, footnotes and endnotes. |
| Spreadsheets | Sheet count, active sheet, data range, nonempty cells and formulas. Style-only cells are excluded. |
| Presentations | Total slides, hidden slides and slides with speaker notes. |
| PDF | Page count, current page size in millimetres, searchable text when copying is allowed, encryption, signature presence and copying permission. Signature validity is not checked. |
| Book | Title and author when present, section count and original file size. |
| DjVu | Title and author when present, page count, current page dimensions in pixels, scan resolution and searchable text. |

**Save in another format** remembers the import format across tab changes and reopening from Recent files. CSV offers comma, semicolon or tab and selects the delimiter detected on import. Tabular TXT and TAB default to TSV. These hints apply to new imports. Older copies without import information keep their usual defaults.

**Share a copy** opens the Android share sheet with a read-only snapshot in the working format. A CSV import, for example, shares as XLSX. The receiving app gets access only to that copy. Autosave keeps its existing destination. PDFs with copying restrictions hide the command. The app removes cached copies older than 24 hours on the next launch or share.

**Export options**

- Documents can include comments in TXT, Markdown and HTML. Presentations can include speaker notes under each visible slide in TXT. Both options start unchecked. Importing the outline reads the notes as indented text.
- HTML exports the active sheet as a web page. Formulas become values. The data range can span up to 100,000 cells, including gaps. Text exports have a 4 MiB limit.
- Book opens DRM-free EPUB, KEPUB, FB2, FB2.ZIP, MOBI, AZW, AZW3, KFX, LIT and CBZ files up to 64 MiB. FB2 and individual ZIP entries are limited to 16 MiB, expanded ZIP data to 96 MiB and combined section markup to 32 MiB. FB2.ZIP must contain one FB2 file.
- The reader reflows text and displays supported embedded images. Some layouts, illustrations and notes may be missing. LIT support is primarily for text. AZW uses the unencrypted MOBI container. It ignores remote resources and scripts. CBZ displays each image as a page. Search lists up to 100 matching paragraphs. Long chapters are split into smaller sections.
- The Android reader limits each DjVu source page to 67,108,864 pixels and each rendered preview or tile to 4,200,000 pixels.
- Android opens bundled DjVu books over 64 MiB and up to 256 MiB in read-only mode. Search, zoom, bookmarks, page OCR, text export and sharing remain available. Editing a copy and PDF export require a file of 64 MiB or less.
- Large books can contain up to 10,000 pages and 20,000 components. The reader limits individual components and combined non-page data to 16 MiB each. Each page must fit within 64 megapixels (67,108,864 pixels).
- When a merged DjVu file is at most 16 MiB, the reader checks for identical shared dictionaries. It keeps the smaller result only if it reopens with the expected page count. Pages retain their original encoding.

## Connected in 0.95.0

| Editor | Commands | Boundaries |
| --- | --- | --- |
| DOCX, XLSX, PPTX | Save in another format | Export a separate copy. Documents support ODT, OTT, FODT, RTF, TXT, MD, HTML and TeX. CSV and TSV use the current sheet’s displayed values. TXT and RTF presentation outlines omit hidden slides. DeckCraft keeps all slides. |
| DOCX, XLSX, PPTX | Export to PDF from the file menu and preview the printed pages | Includes pending edits. Saving the PDF leaves the original document, undo stack and draft in place. |
| DOCX | Print with or without comments | Print preview, PDF export and Pages use the same layout engine. |
| XLSX | Goal Seek and print the active or all visible sheets | Goal Seek changes one numeric input on the current sheet after convergence. The PDF print limit is 1,999 pages. |
| PPTX | Print slides, notes or handouts | Hidden slides are skipped. Handouts use four slides per A4 page. |
| PDF | Pages → Page numbers | Choose a range, six positions and 8–18 pt. Leave the start blank to match file order. To skip a cover, select page 2 onwards and start at 1. |
| PDF | Pages → Watermark | Add one line of up to 80 characters horizontally or diagonally with 5–80% opacity. Each range edit can be undone in one step. The app checks for existing PDFCraft marks of the same kind. Check other page content for overlap. |
| DjVu | Extract or omit pages, merge files, set title and author, save OCR on one page, read aloud, preview and save a page, range or entire file as PDF | Each edit saves a copy of the active file. Open the copy before the next edit. Existing text layers are protected. Spoken text requires an installed Android voice. |

## Connected in 0.94.0

| Editor | Commands | Boundaries |
| --- | --- | --- |
| DOCX | Margins, paper size, orientation, columns, reading mode, zoom | Page options change all sections in one undo step. Zoom does not change page breaks. Reading mode disables tap-to-edit. |
| DOCX | View → Page / reading → Pages | Tap a paragraph to edit. The page updates after a brief pause, or after applying tracked changes. Tap the page counter to jump. Use Pageless for table controls and continuous text. |
| XLSX | Comments and data validation | Classic notes up to 4096 UTF-16 units. Threaded notes and oversized notes are protected. Integer limits apply to direct numeric entry, with a maximum selection of 4096 cells. Overlapping rules are preserved. |
| PPTX | Format entire text box | Tap a text box and expand Format entire text box. Set bold, italic, underline, point size, colour or paragraph alignment. Apply text and style together in one undo step. Formatting applies to the whole block. Fields and equations stay read-only. |
| PPTX | Layout and presenter mode | Insert after the current slide using a layout from this file. Show presenter notes and the next visible slide on one screen. |
| PDF | Ink, freehand highlighting, handwritten signature, check marks | These are annotation edits. Each application groups up to 128 strokes and 8192 points. Certificate signing is separate. |
| DjVu | Ordered text extraction with optional OCR, sharing cached page renders | Originals remain read-only. |

## Additional Android commands under test

| Editor | Commands | Boundaries |
| --- | --- | --- |
| DOCX | Picture, comment insertion, comment threads, footnotes, contents, citations | Add a book or reuse a source by tag to insert a CITATION field. The initial result uses the author or title and an optional year. The source picker lists the first 256 entries.  Use a simple paragraph as the anchor. A selected range is preserved for comments. Footnotes are inserted at the selection end. Resolve, reopen or reply to a thread. Paragraphs with inline objects are protected from plain text edits. The table of contents uses outline levels 1–3 and a TOC field without page numbers. Refresh the field in a compatible editor after editing headings. |
| XLSX | Formula settings, conditional formatting, charts, tables, sparklines and pivot tables | Change iterative calculation, maximum iterations (1–1000) and tolerance, then recalculate. Use Data → Conditional formatting to highlight numbers, text or errors. Between includes both limits. Outside excludes both. Text comparisons ignore case. Each rule covers one contiguous range of up to 4,096 cells. Preview supports up to 256 simple rules. Complex and overlapping rules are protected. |
| PPTX | Picture, theme, object animation | Add a movable image. Apply built-in themes to slides using the same master. Use click-to-reveal appear, fade and zoom effects for shapes or pictures, one entrance per object. Complex timelines stay read-only. |
| PDF | Images | Insert an image and list, replace, rotate or remove individual raster images. Nested form contents are excluded. |

All three picture insertions use one PNG picker limited to 680,000 pixels and 3 MB before encoding. The original source photo is unchanged.

For XLSX insertion, select or enter up to 4096 unmerged cells. Charts accept up to eight columns. The tool previews line and clustered column series from the same sheet. A sparkline takes a single row or column and uses the free cell on the right. Sparkline previews are shown in the grid. The sheet preview covers up to 64 charts, 512 sparklines and 16,384 points in total. Tables and pivot sources require unique text headers. A pivot groups by one column, aggregates a second column and opens on a new sheet. Refresh it from the pivot tool after editing the source.

## Final 11 commands in the 0.94.0 list

All 26 originally pending entries now have handlers. The panel test checks the four editable formats for pending labels. Document permissions, supported field types and installed Android voices still determine which actions are available.

| Editor | Commands | Scope |
| --- | --- | --- |
| DOCX | Track changes, compare and merge | Review inserted and deleted text and accept or reject a simple paragraph revision. The list shows up to 64 revised paragraphs at a time. Compare corresponding paragraphs in two documents with the same block structure and bring selected text across as revisions. Complex revisions are read-only. |
| XLSX | Protection and history, freeze panes | Protect or unlock the current worksheet. Changing protection clears the session undo history. This restricts editing only. Freeze the first row, the first column or the area above and to the left of the selected cell. Zoom out if the pinned area cannot fit on screen. |
| PPTX | Tables and media, masters and size | Create a table of up to 12 rows and 8 columns, edit supported cells, or reuse an embedded picture from a slide. Pick an existing layout, toggle master graphics and choose a slide size for the whole deck. Check wrapping after resizing. |
| PDF | Read aloud, form fields | Read one page of extractable text using an installed offline Russian or English Android voice. Changing pages stops playback. Fill up to 256 supported AcroForm controls, including text, check boxes, radio buttons and single-choice lists. XFA and protected fields are excluded. |
| PDF | Password and encryption, redaction, digital signature | Save a new copy. Encrypted or signed inputs open read-only. File permissions still apply to extraction. |

### PDF copies

- **Password and encryption** requires the new password twice (up to 127 UTF-8 bytes). The app checks that the AES-256 copy opens with the password and rejects an unauthenticated open. The password is requested when reopening the file.
- **Redaction** accepts up to 128 rectangles on one page. The engine rewrites the file, checks the marked areas and refuses to save if its residual text check is incomplete or reports matches. Inspect the exported copy before sharing. Other pages and unselected areas can still contain sensitive information.
- **Digital signature** uses a P12 or PFX file containing a private key (up to 1 MiB). The app checks the invisible signature against the selected certificate and the complete output length. Certificate trust, revocation and legal status are outside this check. Use the separate ink tool for a handwritten mark.

Exports do not become the current document or enter the undo history. Unsupported edits and cancelled saves leave the working document unchanged.
