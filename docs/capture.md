# Document capture in Omnialldoc

Tap the scanner on Android to open the camera or choose a photo. Review the recognized text or document fields before exporting. Recognition runs on the device.

| Input | Recognition | Result |
| --- | --- | --- |
| Camera or photo library | Bundled PP-OCRv6 Medium detection and Metrika Labs Medium Cyrillic recognition, in the existing image OCR worker | Editable text |
| Supported Russian identity or civil registration form, using **Document fields** in the review sheet | Local RussianDocsOCR classification, alignment, field detection and recognition | Editable fields, marked for review where required |
| Russian internal passport or ICAO TD3 passport with readable machine-readable lines | Local cropped OCR and check digits | Editable passport fields |
| Current PDF page or all pages | PDFCraft extracts the existing text layer. Scanned pages use the bundled Russian and English OCR models. | Copy text or save UTF-8 TXT |

**Create spreadsheet** puts field names and values in two columns, or one line per row for plain text. **Create document** creates an editable document. The review screen also offers **Copy text** and **Save TXT**. In PDF, use **Extract text**.

## Passport example

The example uses the [U.S. Department of State specimen](https://travel.state.gov/en/passports/apply/help/security-design.html). The Flutter review screen shows the output of the bundled offline recognizer. The machine-readable zone uses two-digit years. Check the name, dates and number against the original before exporting.

<img src="images/passport-ocr.png" width="300" alt="Reviewing the fields of the specimen passport">

## RussianDocsOCR

Choose **Document fields** after scanning a photo. Bundled
[RussianDocsOCR](https://github.com/protei300/RussianDocsOCR) recognizes supported
Russian passports, registration pages, SNILS, driving licences, birth
certificates, vehicle registration certificates, tax ID certificates (INN),
migration cards and Russian visas. The
Android app uses the Kotlin port. PP-OCR reads general Russian and English text.

The scanner can also read the two machine-readable lines of an ICAO TD3 passport,
including a foreign passport. It uses the printed check digits for the passport
number and dates, and shows the Latin-script name and issuing country. Other
foreign forms such as visas, ID cards and driving licences use the general text
mode. Review the extracted fields against the original photo.

The form engine unpacks its verified assets into app-private storage on first use. The Android service runs in a private process and receives photos via an anonymous pipe. If it exits, the review sheet keeps the text from PP-OCR. The camera uses [AndroidX CameraX 1.5.3](https://developer.android.com/jetpack/androidx/releases/camera), distributed under Apache-2.0.
The application and its bundled files work without a network connection.

## Dictation

Open a document and tap the microphone. Start dictation. The app prepares the bundled GigaAM-v4 model automatically on first use and shows when it is ready to listen. The same model handles Russian and English. Dictation runs in one session until you stop. The preview refreshes while you speak. Pause briefly between phrases for the clearest boundaries. Review the transcript before inserting at the cursor or over the selection. Insertion is one undoable edit.

Omnialldoc uses GigaAM-v4 as its only dictation engine. Dart captures PCM from the platform microphone and runs the pinned [GigaAM-v4 CTC E2E INT8 export](https://k2-fsa.github.io/sherpa/onnx/pretrained_models/offline-ctc/nemo/gigaam-v4.html) in a worker isolate through sherpa-onnx. The offline model receives short utterances split at pauses, or at the model window limit during uninterrupted speech. Silent fragments are skipped. Microphone audio is processed locally. Completed PCM windows waiting for inference use temporary app-local files, deleted after decoding or closing the session, so a slow recognizer does not stop the microphone or accumulate an unbounded RAM queue. If dictation exceeds the paragraph limit, you can still edit or copy the transcript. The dialog also lets you remove the unpacked copy.

Android updates use the repository ID and verify the APK name, tag, checksum and signing certificate. Each new preview publishes one APK. The repository is now [Omnialldoc](https://github.com/111nndel/Omnialldoc). Versions through 0.83.0 require one manual upgrade to a newer release. Install over the existing app to keep the workspace.

## Updating model assets

Run `python tools/engine_updater.py check --models` to compare all five Rust engines, the hosted model files and the matching RussianDocsOCR port and reference. Review changes in `upstream/reports/latest-check.json`. This command leaves the pins and installed models unchanged.

`assets/offline-models.json` pins the PP-OCR detector, recognizer and alphabet, the RussianDocsOCR Latin recognizer and its configuration, and the GigaAM dictation model and tokens. To update a compatible pack, edit its source, artifact URLs, byte counts, SHA‑256 digests and attribution together. Update paired files together when the new version changes their layout. `python tools/offline_models.py` stages the files before a build. CI checks the exact manifest and the asset bytes inside the APK. The app validates the unpacked files locally before use. New architectures or tensor contracts require an adapter change and a fresh on-device comparison before release.

In Android, open **Settings → Offline models** and install a model ZIP from the release assets. You can copy the file to an offline device before importing it. Omnialldoc verifies the signature against its installed application's signer, checks the model format and each file's hash, and activates the pack after validation. The restore button switches the selected feature back to its bundled model. Unused pack revisions are cleaned when the app process next starts.

`python tools/offline_models.py --export-packs build/model-packs` prepares model ZIPs. The release signing job signs each with the same certificate as the APK.

To update the full RussianDocsOCR engine, review the Kotlin port and matching
reference revisions in `tools/structured_ocr.py`, including the reference
model lock and license files. Stage the new revisions with
`python tools/structured_ocr.py --abi arm64-v8a` and run the offline Android
scenarios before publishing the new APK. The existing RussianDocsOCR ZIP
updates the Latin recognizer used for passport MRZ only. If the shared ONNX
Runtime changes, update its source and archive pins and rebuild the JNI bridge
against the exact version bundled by sherpa-onnx.
