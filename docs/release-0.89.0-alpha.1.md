# Omnialldoc 0.89.0

Present slides with transitions, edit web links in Word, adjust spreadsheet values in bulk, join text by row and save a PDF page as an image.

## What's New

- PowerPoint — start a slide show from the beginning or the current slide. Swipe, tap near either edge or use the arrow keys. Tap the center to toggle controls. Hidden slides stay in the document. Escape returns to editing.
- PowerPoint — choose Fade, Push, Wipe or No transition for one slide or the whole deck. Preview works on hidden slides too. Presentation editing now uses DeckCraft 0.21.0.
- Word — select text and open Insert > Link to add an HTTP or HTTPS address. Place the cursor inside an existing link to change or remove it. The displayed text keeps its character formatting.
- Excel — Formulas > Range arithmetic adds, subtracts, multiplies or divides visible numeric values by a constant. Formulas and text stay intact. Decimal commas and points are supported.
- Excel — Data > Join text by row places each result in the adjacent empty column on the right. Choose a space, comma, semicolon, line break or no separator. Blank cells are skipped and the original columns stay intact.
- PDF — Edit > Convert exports the current page as a PNG up to 1,000 or 1,600 pixels wide when copying is allowed. The PDF stays open and unchanged.

## Upgrading

Install the signed ARM64 preview over 0.88.0. The application ID and preview signing certificate are unchanged.

## Known Limitations

- The slide show uses the editor's simplified slide rendering. Advance slides manually. Embedded audio, object animations and advanced transition effects are not played.
- Word edits web links in editable paragraph text. It does not open addresses automatically.
- Spreadsheet operations cover up to 4,096 cells outside merges, tables and spilled formulas. Arithmetic also affects dates stored as numbers. Joining requires text or blank cells and a free destination.
- Android checks run on one API 36 emulator. Installation on individual Android 17 phones is unverified.
