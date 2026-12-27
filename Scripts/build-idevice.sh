#!/usr/bin/env bash
# Builds idevice's C FFI as Vendor/CIDevice.xcframework (static, arm64).
#
# Clones jkcoxson/idevice at a pinned commit into Vendor/idevice, appends our
# FFI additions (Scripts/idevice/<name>.rs goes onto ffi/src/<name>.rs), and
# packages the library with its header and module map. The licenses of the crates in
# it go to Vendor/idevice-licenses.txt, for assemble-app.sh. Re-run after changing
# IDEVICE_SHA or the additions; pass --clean to rebuild from scratch.
set -euo pipefail

IDEVICE_SHA=49e95846aede47a819177fcd51fcfbf92f1087a1
FEATURES=aws-lc,usbmuxd,springboardservices,installation_proxy,tunnel_tcp_stack,remote_pairing,rsd,core_device_proxy,tcp
DEPLOYMENT_TARGET=26.0
TARGET=aarch64-apple-darwin

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$root/Vendor"
src="$vendor/idevice"
stage="$vendor/stage"
out="$vendor/CIDevice.xcframework"
licenses="$vendor/idevice-licenses.txt"

if [ "${1:-}" = "--clean" ]; then
  rm -rf "$src" "$stage" "$out" "$licenses"
fi

if [ ! -d "$src/.git" ]; then
  git init -q "$src"
  git -C "$src" remote add origin https://github.com/jkcoxson/idevice.git
fi
if [ "$(git -C "$src" rev-parse -q --verify HEAD || true)" != "$IDEVICE_SHA" ]; then
  git -C "$src" fetch -q --depth 1 origin "$IDEVICE_SHA"
  git -C "$src" checkout -q --force FETCH_HEAD
fi

# Start from the pinned sources on every run, then apply fixes to upstream code and its
# lockfile (Scripts/idevice/*.patch) and append our functions, so edits take effect.
git -C "$src" checkout -q -- .
git -C "$src" clean -fdq -- idevice/src ffi/src
for patch in "$root"/Scripts/idevice/*.patch; do
  git -C "$src" apply "$patch"
done
for addition in "$root"/Scripts/idevice/*.rs; do
  cat "$addition" >> "$src/ffi/src/$(basename "$addition")"
done

(cd "$src/ffi" && MACOSX_DEPLOYMENT_TARGET=$DEPLOYMENT_TARGET \
  cargo build --locked --release --target "$TARGET" --no-default-features --features "$FEATURES")

python3 "$root/Scripts/idevice/license-notices.py" "$src" "$TARGET" "$FEATURES" > "$licenses.tmp"
mv "$licenses.tmp" "$licenses"

rm -rf "$stage" "$out"
mkdir -p "$stage/include"
cp "$src/target/$TARGET/release/libidevice_ffi.a" "$stage/"
cp "$src/ffi/idevice.h" "$stage/include/"
cat > "$stage/include/module.modulemap" <<'EOF'
module CIDevice {
    header "idevice.h"
    export *
}
EOF
xcodebuild -create-xcframework -library "$stage/libidevice_ffi.a" -headers "$stage/include" -output "$out" >/dev/null
echo "built $out (idevice $IDEVICE_SHA)"
