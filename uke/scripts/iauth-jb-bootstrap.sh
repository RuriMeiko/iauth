#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Create the /var/jb compatibility tree on the owner Data volume before the
# three iAuth daemons start.  The addon materializes /private/var/ngpu/iauth
# and /private/var/ngpu/iauth-bin at boot; this script only creates directories
# and symlinks and is safe to run on every boot (idempotent).
set -eu
umask 022

JB=/private/var/jb
STAGE=/private/var/ngpu/iauth
READY="$JB/tmp/.iauth-ready"

# Do not let a stale marker from the previous boot wake the daemons early.
rm -f "$READY"
mkdir -p /private/var/ngpu || exit 1

chown root:wheel /private/var/jb 2>/dev/null || true
mkdir -p \
  "$JB/usr/libexec" \
  "$JB/usr/lib/TweakInject" \
  "$JB/Applications" \
  "$JB/var/db/idroid-auth/fairplay/credentials" \
  "$JB/var/db/idroid-auth/fairplay/work" \
  "$JB/tmp"
chown -R root:wheel "$JB/usr" "$JB/Applications" "$JB/var/db/idroid-auth" 2>/dev/null || true
chmod 0755 \
  "$JB" \
  "$JB/usr" \
  "$JB/usr/libexec" \
  "$JB/usr/lib" \
  "$JB/usr/lib/TweakInject" \
  "$JB/Applications" \
  "$JB/var" \
  "$JB/var/db" \
  "$JB/var/db/idroid-auth"
chmod 0700 \
  "$JB/var/db/idroid-auth/fairplay" \
  "$JB/var/db/idroid-auth/fairplay/credentials" \
  "$JB/var/db/idroid-auth/fairplay/work"
# AuthCompat.dylib runs inside system daemons with different UIDs and appends
# its trace log at /var/jb/tmp/auth-compat.log.
chmod 1777 "$JB/tmp"

link_file() {
  target="$1"
  dest="$2"
  rm -f "$dest"
  ln -s "$target" "$dest"
}

# Daemons are launched from /usr/libexec through the iauth-bin addon union
# mount.  These compatibility links serve hard-coded selftest and TweakInject
# paths, and make the /var/jb layout look like the iDroid package.
link_file /usr/libexec/idroid-anisetted "$JB/usr/libexec/idroid-anisetted"
link_file /usr/libexec/idroid-nacd "$JB/usr/libexec/idroid-nacd"
link_file /usr/libexec/idroid-fairplayd "$JB/usr/libexec/idroid-fairplayd"
link_file /usr/libexec/idroid-auth-selftest "$JB/usr/libexec/idroid-auth-selftest"

link_file "$STAGE/lib/TweakInject.dylib" "$JB/usr/lib/TweakInject.dylib"
link_file "$STAGE/lib/AuthCompat.dylib" "$JB/usr/lib/TweakInject/AuthCompat.dylib"
link_file "$STAGE/lib/AuthCompat.plist" "$JB/usr/lib/TweakInject/AuthCompat.plist"
if [ -d "$STAGE/app/AppleAuthImporter.app" ]; then
  link_file "$STAGE/app/AppleAuthImporter.app" "$JB/Applications/AppleAuthImporter.app"
fi

# Keep the state directory usable but private where FairPlay credentials live.
chown root:wheel "$JB/tmp" 2>/dev/null || true
chmod 0755 "$JB/var/db/idroid-auth" 2>/dev/null || true
chmod 0700 "$JB/var/db/idroid-auth/fairplay" "$JB/var/db/idroid-auth/fairplay/credentials" \
  "$JB/var/db/idroid-auth/fairplay/work" 2>/dev/null || true

tmp_marker="$READY.tmp.$$"
printf 'ready %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo now)" > "$tmp_marker"
chmod 0644 "$tmp_marker"
mv -f "$tmp_marker" "$READY"
