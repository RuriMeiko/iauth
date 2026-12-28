#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Convenience wrapper for a macOS host with Xcode.  The iPadOS path uses the
# existing iAuth ./build.sh.  macOS 27.3 needs its own macosx SDK build of the
# dependencies and binaries first; pass --stage for that build or extend
# build_deps.sh/build.sh as described in UKE-PORT.md section 4.1.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
iauth_root="$(cd "$here/../.." && pwd)"
platform="ipados"
pagesize=""
stage=""
output="$iauth_root/out/uke-stage"

usage() {
  echo "usage: build-iauth-uke.sh --platform ipados [--output DIR]"
  echo "       build-iauth-uke.sh --platform macos --stage DIR --output DIR [--pagesize 16384]"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --platform) platform="${2:?}"; shift 2 ;;
    --pagesize) pagesize="${2:?}"; shift 2 ;;
    --stage) stage="${2:?}"; shift 2 ;;
    --output) output="${2:?}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$pagesize" ]; then
  case "$platform" in
    ipados) pagesize=4096 ;;
    macos) pagesize=16384 ;;
    *) echo "platform must be ipados or macos" >&2; exit 2 ;;
  esac
fi

if [ "$platform" = "ipados" ] && [ -z "$stage" ]; then
  command -v xcrun >/dev/null 2>&1 || { echo "xcrun required (macOS + Xcode)" >&2; exit 1; }
  (cd "$iauth_root" && ./build.sh)
  stage="$iauth_root/out/stage"
fi
[ -n "$stage" ] || {
  echo "macos build: pass --stage DIR from a macosx-SDK build (see UKE-PORT.md 4.1)" >&2
  exit 2
}

if [ "$platform" = "macos" ]; then
  exec "$here/stage-iauth-uke.sh" --stage "$stage" --output "$output" \
    --pagesize "$pagesize" --platform macos --no-importer
else
  exec "$here/stage-iauth-uke.sh" --stage "$stage" --output "$output" \
    --pagesize "$pagesize" --platform ipados
fi
