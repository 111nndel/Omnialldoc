# Mobile editor command coverage

The bottom panel uses the ordered labels in lib/ui/office_tool_sections.dart. Each editor supplies its own callbacks and forms. The command search reads the current panel and skips pending entries and inline controls. Adding a working command to a section makes it searchable without maintaining a second list.

## Connected in 0.94.0

| Editor | Commands | Boundaries |
| --- | --- | --- |
| DOCX | Margins, paper size, orientation, columns, reading mode, zoom | Page options change all sections in one undo step. Text flows in one column on screen. Reading mode disables tap-to-edit. |
| XLSX | Comments and data validation | Classic notes up to 4096 UTF-16 units. Threaded notes and oversized notes are protected. Integer limits apply to direct numeric entry, with a maximum selection of 4096 cells. Overlapping rules are preserved. |
| PPTX | Layout and presenter mode | Insert after the current slide using a layout from this file. Show presenter notes and the next visible slide on one screen. |
| PDF | Ink, freehand highlighting, handwritten signature, check marks | These are annotation edits. Each application groups up to 128 strokes and 8192 points. Certificate signing is separate. |
| DjVu | Ordered text extraction with optional OCR, sharing cached page renders | Originals remain read-only. |

## Additional Android commands under test

| Editor | Commands | Boundaries |
| --- | --- | --- |
| DOCX | Picture, comment insertion, comment threads, footnotes, contents | Use a simple paragraph as the anchor. A selected range is preserved for comments. Footnotes are inserted at the selection end. Resolve, reopen or reply to a thread. Paragraphs with inline objects are protected from plain text edits. The table of contents uses outline levels 1–3 and a Word field without page numbers. Refresh the field in Word after editing headings. |
| XLSX | Formula settings and conditional formatting | Change iterative calculation, maximum iterations (1–1000) and tolerance, then recalculate. Use numeric greater-than, less-than or equal-to fills for one contiguous range of at most 4096 cells. The preview supports up to 256 simple rules. Other or overlapping rules cannot be replaced. |
| PPTX | Picture, theme, object animation | Add a movable image. Apply built-in themes to slides using the same master. Use click-to-reveal appear, fade and zoom effects for shapes or pictures, one entrance per object. Complex timelines stay read-only. |
| PDF | Images | Insert an image and list, replace, rotate or remove individual raster images. Nested form contents are excluded. |

All three picture insertions use one PNG picker limited to 680,000 pixels and 3 MB before encoding. The original source photo is unchanged.

## Remaining commands in the panel (15)

- DOCX — citations, revision tracking, comparison and merge.
- XLSX — charts, pivot tables, tables and sparklines, protection and history, freeze panes.
- PPTX — tables and media, masters and page size.
- PDF — read aloud, interactive form fields, password and encryption, redaction, certificate signing.

Keep unavailable entries disabled until the action reaches the backend. For file edits, cover the serialized result after reopening and test editor undo. Check permissions before writing. Reading and navigation must leave the document bytes unchanged.
