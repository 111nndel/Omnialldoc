# Contributing to Omnialldoc

You can fork **this repository**, improve the app and open a pull request.
Forks of forks are welcome too. We keep our Flutter UI, Rust adapters and the exact
upstream engine revisions visible so another developer can reproduce the port.

## Start here

- Read [README](README.md) for the actual supported editing operations and limits.
- Download a tagged preview from [Releases](https://github.com/111nndel/Omnialldoc/releases).
  A development branch may contain changes that have not passed Android tests.
- Keep [the approved interaction contract](design/INTERACTION_SPEC.md): one
  expandable tool slab, caption-driven sections, nested forms in the same slab,
  and large touch targets. Document content must remain mounted while using tools.
- Keep UI translations in `lib/l10n/en.dart`. Translate labels at UI boundaries;
  never translate user document content, filenames, sheet names or native command IDs.
- For a bug, describe app version, Android version, device, steps, expected behavior
  and actual behavior. Prefer a minimal non-private sample document.

## Verify a change

Use Flutter with the Dart SDK constraint from `pubspec.yaml`, Android SDK/NDK,
Rust and Python. Android builds use JDK 21, API 37, NDK 28.2.13676358 and Rust 1.101.0.
The release workflow pins Flutter 3.50.4. Set `ANDROID_HOME` to the SDK folder.
On Windows, prepare the sources and build a local debug APK from PowerShell.

```powershell
rustup target add aarch64-linux-android
.\stage-rust-engines.ps1
.\build_native_preview.ps1
```

For the same model inputs on all platforms, run `python tools/offline_models.py`
before Flutter tests. For a manual Android build, also run
`python tools/structured_ocr.py --abi arm64-v8a`. See [model updates](docs/capture.md)
and the [engine update guide](UPSTREAM_UPDATES.md).

```powershell
flutter pub get
dart format lib test integration_test
flutter analyze
flutter test
```

Pull requests run Flutter analysis, widget tests and Python tests with the
pinned license notices. Full builds prepare the offline weights using the same
Flutter setup on Android, Windows and Linux.
A `checks/**` branch runs the fast checks while work is in progress.
Use a `checks/full/**` branch to build Android, Windows and Linux and check the
ARM64 upgrade on the existing Android emulator. GitHub publishes releases only
from release tags. For planned releases, set the version and release notes in the
feature PR before tagging. Avoid running a full branch build followed by an
identical tag build. The four editor groups share one integration APK via
`integration_test/office_suite.dart`. Individual test files remain runnable.

For native changes also run the Rust tests, verify all five pins with
`tools/sync_native_pins.py`, and review updated dependency notices. Exercise real
engine operations on an Android 16 QA emulator using `tools/test_android_editors.ps1`.
The integration test build temporarily enables VM-service networking; **rebuild the
ordinary offline APK afterwards**. Do not distribute that private test APK.

Document preservation, pending input, Save As cancellation, recovery, undo and
small-screen layout need relevant regression checks. Emulator results do not prove
physical-phone or complex Office-document fidelity.

## Relationship to ArtCraft

This is an independent Flutter app using WordCraft, GridCraft, DeckCraft
and PDFCraft from the ArtCraft organization. It is not the `storytold/artcraft`
AI image/video application and has no single upstream Git history. The DjVu reader uses matyushkin/djvu-rs. The five
engine sources and exact pins are listed in `upstream/engines.lock.json`.
Do not claim affiliation or endorsement. Keep LICENSE, THIRD_PARTY_NOTICES.md and
all upstream/dependency notices when distributing your work.

An engine fix can be proposed to its original repository separately. Do not
replace engine pins merely to make this repository appear in a fork network.
