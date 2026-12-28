# Continuous checks and preview signing

Pull requests run the fast checks in .github/workflows/flutter-checks.yml.
Merging into main does not start another build. A tag matching
v<app-version>-alpha.<number> runs the full workflow in .github/workflows/ci.yml.
Manual branch runs and `checks/full/**` build only Android and run the shared
checks. They cannot publish or start the desktop workflow.

## Full release checks

1. Flutter 3.50.4 (framework commit
   `fd84ba6db81a704a5cc59ea539c3ecc244c930b3`), locked Pub dependencies,
   Flutter analysis/tests and Python updater tests.
2. All five engine sources staged from the reviewed commits in
   `upstream/engines.lock.json`, Rust 1.101.0 tests and an ARM64 release core built
   with Android NDK 28.2.13676358. Cargo uses `--locked`; engine pins are never
   automatically advanced. Licence texts are regenerated from resolved sources.
3. An unsigned ARM64 release APK, with checks for application identity,
   disabled Android debugging, permissions, ZIP integrity, native 16-KiB alignment
   and licence texts. Candidate artifacts expire after seven days.
   The manifest allows camera and microphone access for capture and speech,
   plus network and package installation permissions for optional updates.
4. For version tags in the original repository only, a separate job downloads
   that run's candidate and signs it with the established preview key. It does
   not check out or run project source. Only this job receives a writable token
   and the environment signing secret. It publishes the verified archives
   through GitHub CLI. A published release is never overwritten by a rerun.

Android jobs use GitHub-hosted Ubuntu 24.04, Java 21, API 37 and build-tools
36.0.0. Each release contains one signed APK, model packs, checksums and
license information. Multiplatform releases also include Windows and Linux
archives and their checksums. Inspect an APK with
`python tools/verify_android_apk.py path/to/app.apk` and compare the fingerprint
from `apksigner verify --print-certs path/to/app.apk` with the value below.

Actions are pinned to full upstream commit SHAs. The signing environment
`android-preview` permits only tags matching `v*-alpha.*`; no branch or PR
deployment is allowed. Test/build jobs receive no signing key. No
`pull_request_target`, self-hosted runner or automatic merge is used.

The Android 16 job covers editor scenarios, screenshots and an in-place upgrade
of the ordinary app. After signing private copies of the test APKs, the runner
builds installer fixtures while the same emulator checks recent files and touch
input. The installer runs only after both steps pass and checks that the draft
survives. While the installer runs, the same worker prepares the two ARM64
APKs, verifying their hashes and signing private copies with one temporary key.
Only after the installer checks pass does the emulator install the previous
public build and upgrade it in place. The upload candidate stays untouched. See [Android CI coverage](android-ci.md). Physical-device
checks and visual inspection of representative documents are separate QA work.
Hosted runner images, Java security patches and downloaded engine artifacts can
change, so this is a version-pinned pipeline, not a claim of bit-for-bit rebuilds.

## Permanent identity of existing previews

Application ID: `ai.artofficecraft.artofficecraft_mobile`.

Certificate SHA-256:
`4e16cc21d19cdcde840361cd34fbdcfbf901b48c6f8ff66ef473e7ddf4a05005`.

The existing certificate is valid from 2026-11-02 through **2056-10-25** and has
an RSA-2048 key. This is the original **development** certificate, not a new
production/Play signing identity. Keeping it preserves APK update compatibility.
The workflow rejects an APK signed with any other certificate. Do not regenerate
it, delete the source keystore, or silently replace it with a runner-generated key.

The signing key is provided to the isolated publishing job through a protected
GitHub environment secret; it is not stored in the repository. The existing
preview certificate is a **development** identity and must not be used as a
production or Google Play signing key.

Keep independently encrypted backups of signing credentials and recovery
passphrases in private, access-controlled storage. Never publish backup
filenames, storage locations, password locations, credentials, or recovery
instructions in this repository. The public certificate fingerprint cannot be
used to reconstruct the private key.

Any future change to signing identity requires a separate, carefully planned
migration to avoid breaking updates for existing installations.


### Release without a contributor PC

Choose the platforms before publishing a new tag.

| Request branch | Published applications |
| --- | --- |
| `release-request/v<VERSION>-alpha.<N>` or `codex/release-v<VERSION>-alpha.<N>` | Android |
| `release-request/all/v<VERSION>-alpha.<N>` | Android, Windows x64 and Linux x64 |

Direct tag pushes also default to Android. The all-platform request sets the
`include_desktop` input on the tag dispatch. The desktop workflow is callable
only from CI. It runs after the Android candidate passes tag validation.
Both portable builds must then pass before publication. For Android-only
releases the publisher expects the desktop job to be skipped and omits
desktop downloads, checksums and release links.

A request job with no checkout or signing environment creates a missing tag at
the requested commit and dispatches CI against the tag. An existing tag
pointing elsewhere is rejected. The tag workflow runs the fast checks on the tagged sources,
runs the host Rust tests once, compiles both Android targets and starts one
API 36 emulator. The publisher uses only artifacts from this run.

Only the allowed tag context enters the protected `android-preview` environment.
Its deployment rules and signing secret stay unchanged. The isolated publisher
retains its no-checkout rule, existing certificate/hash/source checks and refusal
to overwrite a published release. No signing key is exposed to the request job or
test jobs. Ordinary branches and PRs cannot enter the signing environment.

## Preparing an engine refresh

The `Prepare pinned engine refresh` workflow includes a read-only upstream
comparison via `python tools/engine_updater.py check --models`. The report is
attached as `latest-check.json` when available. The build stages the exact source commits in
`upstream/engines.lock.json`, synchronizes the Cargo paths, resolves the updated
workspace dependencies and runs the adapter tests. Push an `engine-refresh/**`
branch or dispatch the workflow on the reviewed source branch. The
`engine-refresh-inputs` artifact contains the generated Cargo manifest, lockfile,
engine pins and dependency notices for review and the subsequent Android build.
