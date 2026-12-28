#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Turn an iAuth build stage (out/stage from build.sh, or a macOS SDK build)
# into the addon-ready UKE stage:
#   lib/libiauth_tweak.dylib
#   iauth-bin/idroid-*                 (mounted over /usr/libexec)
#   iauth/lib/{AuthCompat.dylib,AuthCompat.plist}
#   iauth/app/AppleAuthImporter.app    (optional on macOS)
#   iauth/scripts/{iauth-jb-bootstrap.sh,iauth-launch-daemon.sh}
#   iauth/daemons/org.unixnu.iauth.*.plist
#
# Run on macOS: re-signs with the target page size and gives the root daemons
# com.apple.private.security.no-container.  It does not pack the addon, update
# owner trust or sign the launchd cache; those steps stay in the UKE builders.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
iauth_root="$(cd "$here/../.." && pwd)"
uke_dir="$(cd "$here/.." && pwd)"

stage=""
output=""
pagesize="4096"
platform="ipados"
importer_required="1"

usage() {
  cat <<'USAGE'
usage: stage-iauth-uke.sh --stage DIR --output DIR [--pagesize 4096|16384]
                          [--platform ipados|macos] [--no-importer]
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --stage) stage="${2:?}"; shift 2 ;;
    --output) output="${2:?}"; shift 2 ;;
    --pagesize) pagesize="${2:?}"; shift 2 ;;
    --platform) platform="${2:?}"; shift 2 ;;
    --no-importer) importer_required="0"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ -n "$stage" ] && [ -n "$output" ] || { usage >&2; exit 2; }
case "$pagesize" in 4096|16384) ;; *) echo "pagesize must be 4096 or 16384" >&2; exit 2 ;; esac
case "$platform" in ipados|macos) ;; *) echo "platform must be ipados or macos" >&2; exit 2 ;; esac

for tool in codesign plutil lipo; do
  command -v "$tool" >/dev/null 2>&1 || { echo "missing macOS tool: $tool" >&2; exit 1; }
done

stage="$(cd "$stage" && pwd)"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
[ "$output" != "/" ] || { echo "refusing output=/"; exit 1; }
rm -rf "$output"/*
mkdir -p "$output/lib" "$output/iauth-bin" "$output/iauth/lib" \
  "$output/iauth/app" "$output/iauth/scripts" "$output/iauth/daemons"

src="$stage/var/jb"
for f in \
  usr/libexec/idroid-anisetted \
  usr/libexec/idroid-nacd \
  usr/libexec/idroid-fairplayd \
  usr/libexec/idroid-auth-selftest \
  usr/lib/TweakInject.dylib \
  usr/lib/TweakInject/AuthCompat.dylib; do
  [ -f "$src/$f" ] || { echo "missing build stage file: $src/$f" >&2; exit 1; }
done

ent_no_container="$uke_dir/entitlements/iauth-no-container.entitlements"
ent_selftest="$iauth_root/selftest.entitlements"
[ -f "$ent_no_container" ] || { echo "missing $ent_no_container" >&2; exit 1; }
[ -f "$ent_selftest" ] || { echo "missing $ent_selftest" >&2; exit 1; }
authcompat_plist="$uke_dir/AuthCompat.plist"
[ -f "$authcompat_plist" ] || { echo "missing $authcompat_plist" >&2; exit 1; }

sign() {
  codesign --force --sign - --pagesize "$pagesize" --timestamp=none "$@"
}

# arm64e components (anisetted, selftest, importer and both dylibs).
cp "$src/usr/libexec/idroid-anisetted" "$output/iauth-bin/idroid-anisetted"
cp "$src/usr/libexec/idroid-auth-selftest" "$output/iauth-bin/idroid-auth-selftest"
cp "$src/usr/lib/TweakInject.dylib" "$output/lib/libiauth_tweak.dylib"
cp "$src/usr/lib/TweakInject.dylib" "$output/iauth/lib/TweakInject.dylib"
cp "$src/usr/lib/TweakInject/AuthCompat.dylib" "$output/iauth/lib/AuthCompat.dylib"
cp "$authcompat_plist" "$output/iauth/lib/AuthCompat.plist"

# Pure arm64 non-PAC components for Unicorn W^X JIT.
cp "$src/usr/libexec/idroid-nacd" "$output/iauth-bin/idroid-nacd"
cp "$src/usr/libexec/idroid-fairplayd" "$output/iauth-bin/idroid-fairplayd"

chmod 0755 "$output/iauth-bin/"* "$output/lib/libiauth_tweak.dylib" \
  "$output/iauth/lib/AuthCompat.dylib" "$output/iauth/lib/TweakInject.dylib"
chmod 0644 "$output/iauth/lib/AuthCompat.plist"

sign --entitlements "$ent_no_container" "$output/iauth-bin/idroid-anisetted"
sign --entitlements "$ent_no_container" "$output/iauth-bin/idroid-nacd"
sign --entitlements "$ent_no_container" "$output/iauth-bin/idroid-fairplayd"
sign --entitlements "$ent_selftest" "$output/iauth-bin/idroid-auth-selftest"
sign "$output/lib/libiauth_tweak.dylib"
sign "$output/iauth/lib/AuthCompat.dylib"
sign "$output/iauth/lib/TweakInject.dylib"

if [ -d "$src/Applications/AppleAuthImporter.app" ]; then
  cp -R "$src/Applications/AppleAuthImporter.app" "$output/iauth/app/AppleAuthImporter.app"
  app="$output/iauth/app/AppleAuthImporter.app"
  sign "$app"
  chmod 0755 "$app/AppleAuthImporter"
  find "$app" -type f -name '*.png' -exec chmod 0644 {} +
elif [ "$importer_required" = "1" ]; then
  echo "missing AppleAuthImporter.app in $src/Applications" >&2
  exit 1
fi

cp "$uke_dir/scripts/iauth-jb-bootstrap.sh" "$output/iauth/scripts/iauth-jb-bootstrap.sh"
cp "$uke_dir/scripts/iauth-launch-daemon.sh" "$output/iauth/scripts/iauth-launch-daemon.sh"
chmod 0755 "$output/iauth/scripts/"*.sh
cp "$uke_dir/launchd/"org.unixnu.iauth.*.plist "$output/iauth/daemons/"
chmod 0644 "$output/iauth/daemons/"*.plist

plutil -lint "$output/iauth/daemons/"*.plist "$output/iauth/lib/AuthCompat.plist" >/dev/null

arch_of() { lipo -archs "$1" | tr -d '[:space:]'; }
expect_arch() {
  file="$1"; want="$2"; got="$(arch_of "$file")"
  [ "$got" = "$want" ] || { echo "$file: architecture $got, want $want" >&2; exit 1; }
}
for f in \
  iauth-bin/idroid-anisetted \
  iauth-bin/idroid-auth-selftest \
  iauth/lib/TweakInject.dylib \
  iauth/lib/AuthCompat.dylib \
  lib/libiauth_tweak.dylib; do
  expect_arch "$output/$f" arm64e
done
for f in iauth-bin/idroid-nacd iauth-bin/idroid-fairplayd; do
  expect_arch "$output/$f" arm64
done
if [ -x "$output/iauth/app/AppleAuthImporter.app/AppleAuthImporter" ]; then
  expect_arch "$output/iauth/app/AppleAuthImporter.app/AppleAuthImporter" arm64e
fi

cdhash_of() {
  codesign -dv --verbose=4 "$1" 2>&1 | sed -n 's/^CDHash=//p' | head -n1
}
report="$output/iauth-stage-report.txt"
: > "$report"
{
  echo "platform=$platform"
  echo "pagesize=$pagesize"
  for f in $(cd "$output" && find . -type f ! -name 'iauth-stage-report.txt' | sort); do
    case "$f" in
      *iauth-bin/idroid-*|*.dylib|*AppleAuthImporter.app/AppleAuthImporter)
        printf 'cdhash %s %s\n' "$(cdhash_of "$output/$f")" "${f#./}" ;;
    esac
  done
} >> "$report"
echo "staged $platform iAuth runtime at $output (pagesize $pagesize)"
cat "$report"
