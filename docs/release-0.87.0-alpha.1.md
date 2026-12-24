# Omnialldoc 0.87.0

Clean text in Word and Excel, copy or reverse slide groups and export PDF pages in any order. Offline document recognition adds Russian visas and tax ID certificates.

## What's New

- Word — select text or place the cursor in a paragraph, then use Home to remove extra spaces or choose Change case → Sentence case. Run formatting stays attached to the text. The editor now uses WordCraft 0.22.0.
- Excel — select a range and open Data → Text in cells. Remove extra spaces or apply one of five case conversions. Visible text cells keep their styles. Numbers, formulas and hidden cells are skipped. Undo the whole operation in one step.
- PowerPoint — open View → Slide order to duplicate a group after its last slide or reverse a range. Copies retain the source notes and layout.
- PDF — open Pages → Export a list of pages. A list such as 5, 1–3, 8–6 creates a separate PDF in that order. The current document stays open and unchanged.
- Scanning — RussianDocsOCR models-v22 and the matching mobile and desktop engines add support for Russian visas and tax ID certificates. Review the extracted fields before export.
- Builds — the weekly engine check uses authenticated GitHub metadata requests. Android installer test packages build while the same emulator checks file imports and touch input.

## Upgrading

The signed ARM64 APK uses the same package and certificate as 0.86.0. Install it over the current app to retain your workspace. Offline models are included.

## Known Limitations

- Sentence case uses punctuation and can change acronyms and names. Space cleanup affects ordinary spaces only.
- Excel batch text edits support up to 4,096 cells outside merged ranges, Excel tables and array formulas.
- Copying a slide group is limited to 256 total slides. Copies join the section at the insertion point.
- A page number may appear only once in a PDF export list. Use Duplicate pages to repeat a page in the working copy.
- Automated Android checks use an API 36 emulator. Installation on individual Android 17 phones is unverified.
