# Third-party licenses and attribution

This is an independent community project. It is NOT affiliated with, sponsored,
certified, or endorsed by Microsoft, the ArtCraft Team, or the original Rust
project authors. Their names identify dependencies and document formats.
No third-party official logos or installers are distributed here.

This repository stores our Flutter, FFI and integration source, not copies
of the six upstream source trees. The source updater retrieves pinned commits
directly from their original public repositories.

| Dependency | Original authors | License | Source |
| --- | --- | --- | --- |
| WordCraft | ArtCraft Team and WordCraft contributors | MIT or Apache-2.0 | https://github.com/storytold/wordcraft |
| GridCraft | ArtCraft Team and GridCraft contributors | MIT or Apache-2.0 | https://github.com/storytold/gridcraft |
| DeckCraft | ArtCraft Team and DeckCraft contributors | MIT or Apache-2.0 | https://github.com/storytold/deckcraft |
| PDFCraft | ArtCraft Team and PDFCraft contributors | MIT or Apache-2.0 | https://github.com/storytold/pdfcraft |
| djvu-rs | djvu-rs contributors | MIT | https://github.com/matyushkin/djvu-rs |
| ebook-rs | SV-Stark | MIT | https://github.com/SV-stark/ebook-rs |

Exact revisions are recorded in upstream/engines.lock.json.

The offline OCR and dictation artifacts are pinned in
`assets/offline-models.json`, including their upstream origins and the digests
of their license and notice files. The app includes these texts in its licenses.

| Bundled artifact | Terms and provenance |
| --- | --- |
| PP-OCRv6 Medium detection | Apache-2.0, PaddlePaddle's pinned ONNX export |
| PP-OCRv6 Medium Cyrillic recognition | Apache-2.0, Metrika Labs' pinned ONNX export and matching alphabet. The APK and model pack include the upstream license and notice. |
| PP-LCNet_x1_0_doc_ori | Apache-2.0, [PaddlePaddle's pinned ONNX export](https://huggingface.co/PaddlePaddle/PP-LCNet_x1_0_doc_ori_onnx/tree/7330ab7039123e46af2dc03154b9969aa412c61d). The PaddleOCR license is included in the APK and model pack. |
| UVDoc photo correction | Apache-2.0 for [PaddlePaddle's pinned ONNX export](https://huggingface.co/PaddlePaddle/UVDoc_onnx/tree/3bcf535371727d11e783101f79a504c68848aae3). The APK and model pack also include the MIT license from [the original UVDoc project](https://github.com/tanguymagne/UVDoc/tree/4c9b82b537057aff2526e6dd118a847cdd072e82). |
| RussianDocsOCR Latin recognizer and configuration | MIT grant from the copyright holder's pinned source and NOTICE. The same bytes are listed in its model lock under `models-v4`, whose historical tag carries Apache-2.0. |
| GigaAM-v4 CTC E2E INT8 and tokens | MIT, GigaAM authors' model and ai-babai's pinned ONNX export |
| ONNX Runtime 1.28.2 in sherpa-onnx 2.0.4 | MIT and upstream third-party notices from revision `33ca9628233dc8f002435e868d4c2e9f82766ca1`, identified by the Android binary's embedded build metadata |

The Android structured document recognizer is staged by
`tools/structured_ocr.py` from these pinned components:

| Component | Distribution terms and source |
| --- | --- |
| RussianDocsOCR models-v22 document classification, templates, and recognition weights | MIT grant and NOTICE in [the pinned project](https://github.com/protei300/RussianDocsOCR/tree/0accda93c78afe7e09a31948f987fddf9ebff6f1). Weight hashes come from that revision's model lock. |
| RussianDocsOCR Kotlin/JVM and .NET engines | MIT and NOTICE from [the pinned port](https://github.com/protei300/RussianDocsOCR-ports/tree/8d4dfd5b804f94eea6633bc97ad4ba29a8006c41). |
| ONNX Runtime Java/JNI | Built from the same MIT revision that provides the runtime shipped with sherpa-onnx. |
| OpenCV Android 4.13.0 and kotlinx.serialization 1.11.0 | Apache-2.0. The structured OCR assets contain each upstream LICENSE and OpenCV’s native dependency notices. The ARM64 and x86-64 libraries in the Maven AAR match the official Android SDK binaries. |
| Android OpenJDK desugaring library 2.1.5 | GPL-2.0 with Classpath Exception. The APK carries the license and exception notices from [the corresponding upstream source](https://github.com/google/desugar_jdk_libs/tree/73170c345e6a762fc6a1f0301bb15218850023ef). |

The synthetic document fixtures are used by emulator tests only. The
application ships the recognition templates and keeps document processing on
the device. Full RussianDocsOCR engine and asset revisions are changed in the
staging script and built into the APK. The existing downloadable RussianDocsOCR
pack replaces the Latin MRZ recognizer independently.

Desktop previews bundle the MIT-licensed RussianDocsOCR .NET port from the
same pinned port revision. Its local worker uses the CPU redistribution of
Microsoft.ML.OnnxRuntime and the slim OpenCvSharp runtime. The portable folder
includes the model, port, and runtime notices under `lib/fields/licenses`.

Copies of each upstream NOTICE, LICENSE-MIT, and LICENSE-APACHE from pinned
revisions are included in licenses/upstream/. Selected crates from all four
engines are compiled into Android binaries. A binary release must include all required license
and notice text, including for transitive dependencies actually bundled.
Asset, font, and icon licensing must be re-audited whenever included.

Flutter, Dart and flutter_file_dialog are separately licensed components;
consult their respective licenses and resolved dependency manifests.
Rust package dependencies are described in native/artoffice_core/Cargo.lock.
`tools/collect_rust_licenses.py` collects the resolved Android Rust dependencies'
license and notice texts into `assets/legal/rust-licenses.json`. This file is
bundled in the APK and exposed through the About / Licenses screen. The collector
fails if a resolved package has no license text. Flutter's normal license registry
also remains available.
Before any binary production release, review a complete dependency license
report. No user-supplied video, proprietary Microsoft resources, ArtCraft
branding, or original third-party installers are bundled in this source repository.

The original integration code is distributed under the repository's MIT LICENSE.
This does not override any third-party copyright or trademark requirements.

RaTeX 0.1.14 (ratex-font/layout/lexer/parser/types) is introduced by GridCraft's
math support. Published crates omit their standalone license files. Exact source
commit `08cae05377938391117913ca4f278e6a3ffb6a8a` provides the MIT license and font
notices copied verbatim under `licenses/third-party/ratex-0.1.14/`.
`overrides.json` binds these supplemental texts to the exact package versions,
repository, declared license, Cargo VCS commit and SHA-256 of each text. Unknown
versions/sources still fail license collection; collection stays offline.
