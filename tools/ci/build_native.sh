#!/usr/bin/env bash
set -euo pipefail

target="${1:-aarch64-linux-android}"
case "$target" in
  aarch64-linux-android) clang=aarch64-linux-android24-clang ;;
  x86_64-linux-android) clang=x86_64-linux-android24-clang ;;
  *) echo "Unsupported Android Rust target: $target" >&2; exit 2 ;;
esac
rustc --version
rustup target add "$target"
python tools/engine_updater.py stage
python tools/sync_native_pins.py
# Host tests run once in the independent verification job.
if [[ "$target" == aarch64-linux-android && "${HOST_CHECKS_SEPARATE:-}" != true ]]; then
  cargo test --locked --manifest-path native/artoffice_core/Cargo.toml
fi

sdk="${ANDROID_HOME:?}"
bash tools/ci/install_android.sh 'ndk;28.2.13676358'
variable="${target^^}"
variable="${variable//-/_}"
export "CARGO_TARGET_${variable}_LINKER=$sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/linux-x86_64/bin/$clang"
export "CARGO_TARGET_${variable}_RUSTFLAGS=-C link-arg=-Wl,-z,max-page-size=16384"
export ANDROID_NDK_HOME="$sdk/ndk/28.2.13676358"
bin="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
export "CC_${target//-/_}=$bin/$clang"
export "AR_${target//-/_}=$bin/llvm-ar"
cargo build --locked --release --target "$target" --manifest-path native/artoffice_core/Cargo.toml
git diff --exit-code -- native/artoffice_core/Cargo.toml native/artoffice_core/Cargo.lock
mkdir -p build/native-candidate
cp "native/artoffice_core/target/$target/release/libartoffice_core.so" build/native-candidate/
# Each isolated build packages its own notices, including the emulator APK.
cargo metadata --locked --format-version 1 --filter-platform "$target" \
  --manifest-path native/artoffice_core/Cargo.toml > build/android-metadata.json
python tools/collect_rust_licenses.py --metadata build/android-metadata.json
cp assets/legal/rust-licenses.json upstream/engines.lock.json build/native-candidate/
