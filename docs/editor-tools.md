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

## Remaining commands in the panel

- DOCX — picture insertion, comments, table of contents, footnotes, citations, revision tracking, comparison and merge.
- XLSX — charts, pivot tables, tables and sparklines, formula engine settings, conditional formatting, protection and history, freeze panes.
- PPTX — pictures, tables and media, themes, masters and page size, object animations.
- PDF — read aloud, interactive form fields, image editing, password and encryption, redaction, certificate signing.

Keep unavailable entries disabled until the action reaches the backend. For file edits, cover the serialized result after reopening and test editor undo. Check permissions before writing. Reading and navigation must leave the document bytes unchanged.
