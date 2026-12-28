#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Build iAuth for UniXNU iPadOS (macOS with Xcode). Runs the normal build, then writes
# out/uke with what the device repository's scripts/build-iauth-runtime.py packs:
#   lib/libiauth_compat.dylib   AuthCompat with dyld interposing instead of ElleKit
#   libexec/idroid-*            daemons and self-test
#   daemons/*.plist             launchd jobs; iPadOS has no /bin/sh, so no wrapper scripts
#   iAuth.ipa                   the FairPlay importer, installed like any other IPA
set -eu
UKE="$(cd "$(dirname "$0")" && pwd)"
DIR="$(dirname "$UKE")"
# Used by the App Store only while signed out. 143471 is Viet Nam, 2 is English.
STOREFRONT="${UKE_STOREFRONT:-143471-2,29}"
PAGESIZE="${UKE_PAGESIZE:-4096}"

"$DIR/build.sh"
VERSION="$(sed -n 's/^Version: *//p' "$DIR/DEBIAN/control")"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SDK_MAJOR="$(xcrun --sdk iphoneos --show-sdk-version | cut -d. -f1)"
SRC="$DIR/out/payload"
OUT="$DIR/out/uke"
rm -rf "$OUT"
mkdir -p "$OUT/lib" "$OUT/libexec" "$OUT/daemons" "$OUT/ipa/Payload"

xcrun -sdk iphoneos clang++ \
  -arch arm64e -miphoneos-version-min="$SDK_MAJOR.0" -isysroot "$SDK" \
  -dynamiclib -std=c++20 -O2 -fobjc-arc -Wall -Wextra \
  -DIDROID_PKG_VERSION="\"$VERSION\"" -DIDROID_DYLD_INTERPOSE \
  -DIDROID_DEFAULT_STOREFRONT="\"$STOREFRONT\"" \
  -install_name /usr/lib/libiauth_compat.dylib -Wl,-not_for_dyld_shared_cache \
  -framework Foundation -framework Security \
  "$DIR/src/auth_compat.mm" "$DIR/src/function_hooks.mm" \
  -o "$OUT/lib/libiauth_compat.dylib"
cp "$SRC"/usr/libexec/idroid-* "$OUT/libexec/"
cp "$UKE"/launchd/*.plist "$OUT/daemons/"

sign() { codesign -f -s - --pagesize "$PAGESIZE" --timestamp=none "$@"; }
sign -i org.unixnu.iauth.compat "$OUT/lib/libiauth_compat.dylib"
for name in anisetted nacd fairplayd; do
  sign -i "org.unixnu.iauth.$name" \
    --entitlements "$UKE/entitlements/iauth-no-container.entitlements" "$OUT/libexec/idroid-$name"
done
sign -i org.unixnu.iauth.selftest --entitlements "$DIR/selftest.entitlements" \
  "$OUT/libexec/idroid-auth-selftest"

cp -R "$SRC/Applications/AppleAuthImporter.app" "$OUT/ipa/Payload/"
sign "$OUT/ipa/Payload/AppleAuthImporter.app"
(cd "$OUT/ipa" && zip -qry ../iAuth.ipa Payload)
rm -rf "$OUT/ipa"
plutil -lint "$OUT"/daemons/*.plist
find "$OUT" -type f -exec shasum -a 256 {} +
