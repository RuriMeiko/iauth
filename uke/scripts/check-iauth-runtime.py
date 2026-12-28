#!/usr/bin/env python3
"""Host checks for the proposed UKE iAuth plists, staging layout and addon.

Examples:
  python3 uke/scripts/check-iauth-runtime.py --repo-only
  python3 uke/scripts/check-iauth-runtime.py --stage /path/to/out/uke-stage
  python3 uke/scripts/check-iauth-runtime.py --addon /path/to/gpuaddon.bin
"""
from __future__ import annotations

import argparse
import plistlib
import re
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LABEL_PREFIX = "org.unixnu.iauth."
JOB_PORTS = {
    "org.unixnu.iauth.anisetted": "6969",
    "org.unixnu.iauth.nacd": "19836",
    "org.unixnu.iauth.fairplayd": "6968",
}
JOB_NAMES = {
    "org.unixnu.iauth.anisetted": "idroid-anisetted",
    "org.unixnu.iauth.nacd": "idroid-nacd",
    "org.unixnu.iauth.fairplayd": "idroid-fairplayd",
}
MACH_MAGIC_64 = 0xFEEDFACF
MH_EXECUTE = 2
MH_DYLIB = 6
CPU_TYPE_ARM64 = 0x0100000C
ARM64 = 0
ARM64E = 2

EXPECTED_ARCH = {
    "iauth-bin/idroid-anisetted": ("exec", ARM64E),
    "iauth-bin/idroid-nacd": ("exec", ARM64),
    "iauth-bin/idroid-fairplayd": ("exec", ARM64),
    "iauth-bin/idroid-auth-selftest": ("exec", ARM64E),
    "iauth/lib/TweakInject.dylib": ("dylib", ARM64E),
    "iauth/lib/AuthCompat.dylib": ("dylib", ARM64E),
    "lib/libiauth_tweak.dylib": ("dylib", ARM64E),
    "iauth/app/AppleAuthImporter.app/AppleAuthImporter": ("exec", ARM64E),
}
STATIC_FILES = (
    "iauth/scripts/iauth-jb-bootstrap.sh",
    "iauth/scripts/iauth-launch-daemon.sh",
    "iauth/lib/AuthCompat.plist",
    "iauth/daemons/org.unixnu.iauth.bootstrap.plist",
    "iauth/daemons/org.unixnu.iauth.anisetted.plist",
    "iauth/daemons/org.unixnu.iauth.nacd.plist",
    "iauth/daemons/org.unixnu.iauth.fairplayd.plist",
)

errors: list[str] = []


def fail(message: str) -> None:
    errors.append(message)


def check_plists(directory: Path) -> None:
    seen = set()
    for path in sorted(directory.glob("org.unixnu.iauth.*.plist")):
        try:
            job = plistlib.loads(path.read_bytes())
        except Exception as exc:
            fail(f"{path}: invalid plist: {exc}")
            continue
        label = job.get("Label")
        if not isinstance(label, str) or not label.startswith(LABEL_PREFIX):
            fail(f"{path}: bad label {label!r} (must start {LABEL_PREFIX!r})")
            continue
        if label in seen:
            fail(f"duplicate label {label}")
        seen.add(label)
        args = job.get("ProgramArguments")
        if not isinstance(args, list) or len(args) < 1 or not all(isinstance(x, str) for x in args):
            fail(f"{path}: ProgramArguments must be a non-empty string array")
            continue
        if args[0] not in ("/bin/sh", "/usr/libexec/idroid-anisetted", "/usr/libexec/idroid-nacd", "/usr/libexec/idroid-fairplayd"):
            fail(f"{path}: unexpected ProgramArguments[0] {args[0]!r}")
        if args[0] == "/bin/sh":
            if len(args) < 2 or not args[1].startswith("/private/var/ngpu/iauth/scripts/"):
                fail(f"{path}: /bin/sh must run an iauth script under /private/var/ngpu/iauth/scripts")
            if label in JOB_PORTS:
                if args[2:] != [JOB_NAMES[label], JOB_PORTS[label]]:
                    fail(f"{path}: daemon args {args[2:]!r} != {[JOB_NAMES[label], JOB_PORTS[label]]!r}")
        if job.get("RunAtLoad") is not True:
            fail(f"{path}: RunAtLoad must be true")
        if label in JOB_PORTS:
            if job.get("KeepAlive") is not True or job.get("UserName") != "root":
                fail(f"{path}: daemon needs KeepAlive=true, UserName=root")
        else:
            if job.get("KeepAlive") is not False:
                fail(f"{path}: bootstrap must have KeepAlive=false")
    missing = {"org.unixnu.iauth.bootstrap", "org.unixnu.iauth.anisetted",
               "org.unixnu.iauth.nacd", "org.unixnu.iauth.fairplayd"} - seen
    if missing:
        fail(f"missing launchd jobs: {', '.join(sorted(missing))}")
    for name in ("iauth-jb-bootstrap.sh", "iauth-launch-daemon.sh"):
        path = directory.parent / "scripts" / name
        if path.exists():
            text = path.read_text(errors="replace")
            if name == "iauth-jb-bootstrap.sh":
                for needle in ("/private/var/jb", "/private/var/ngpu/iauth", "chmod 1777"):
                    if needle not in text:
                        fail(f"{path}: missing bootstrap invariant {needle}")
            else:
                for needle in (".iauth-ready", "/usr/libexec/$name", "--state-dir /private/var/jb/var/db/idroid-auth"):
                    if needle not in text:
                        fail(f"{path}: missing launcher invariant {needle}")


def check_authcompat_plist(path: Path) -> None:
    try:
        data = plistlib.loads(path.read_bytes())
    except Exception as exc:
        fail(f"{path}: invalid plist: {exc}")
        return
    filt = data.get("Filter") if isinstance(data, dict) else None
    if not isinstance(filt, dict):
        fail(f"{path}: missing Filter dict")
        return
    for key in ("Executables", "Bundles"):
        if not isinstance(filt.get(key), list) or not filt[key]:
            fail(f"{path}: Filter.{key} must be a non-empty array")
    exes = set(filt.get("Executables", []))
    for needed in ("akd", "accountsd", "Preferences", "AppStore", "appstored", "installd"):
        if needed not in exes:
            fail(f"{path}: Filter.Executables missing {needed}")
    for key in ("Bundles", "Executables"):
        for item in filt.get(key, []):
            if not isinstance(item, str) or not item:
                fail(f"{path}: empty/non-string entry in Filter.{key}")


def mach_header(data: bytes):
    if len(data) < 32:
        raise ValueError("too short for Mach-O header")
    magic, cputype, cpusubtype, filetype = struct.unpack_from("<IIII", data, 0)
    if magic != MACH_MAGIC_64:
        raise ValueError(f"not little-endian 64-bit Mach-O (magic=0x{magic:08x})")
    subtype = cpusubtype & 0x00FFFFFF
    return cputype, subtype, filetype


def check_file_arch(path: Path, want_kind: str, want_subtype: int) -> None:
    if not path.is_file():
        fail(f"missing staged file: {path}")
        return
    try:
        cputype, subtype, filetype = mach_header(path.read_bytes())
    except Exception as exc:
        fail(f"{path}: {exc}")
        return
    if cputype != CPU_TYPE_ARM64:
        fail(f"{path}: CPU type 0x{cputype:x}, want arm64")
    if subtype != want_subtype:
        got = {ARM64: "arm64", ARM64E: "arm64e"}.get(subtype, f"subtype-{subtype}")
        want = {ARM64: "arm64", ARM64E: "arm64e"}[want_subtype]
        fail(f"{path}: {got}, want {want}")
    want_filetype = MH_EXECUTE if want_kind == "exec" else MH_DYLIB
    if filetype != want_filetype:
        fail(f"{path}: Mach-O filetype {filetype}, want {want_kind}")


def check_stage(stage: Path, allow_missing_importer: bool = False) -> None:
    if not stage.is_dir():
        fail(f"stage is not a directory: {stage}")
        return
    for rel, (kind, subtype) in EXPECTED_ARCH.items():
        path = stage / rel
        if allow_missing_importer and rel.endswith("AppleAuthImporter"):
            if path.exists():
                check_file_arch(path, kind, subtype)
            continue
        check_file_arch(path, kind, subtype)
    for rel in STATIC_FILES:
        if not (stage / rel).is_file():
            fail(f"missing staged file: {stage / rel}")
    check_plists(stage / "iauth" / "daemons")
    check_authcompat_plist(stage / "iauth" / "lib" / "AuthCompat.plist")
    for script in ("iauth-jb-bootstrap.sh", "iauth-launch-daemon.sh"):
        path = stage / "iauth" / "scripts" / script
        if path.exists() and not (path.stat().st_mode & 0o111):
            fail(f"{path}: not executable")
    # AppleAccount is fetched on device; credentials/state must never be bundled.
    for path in stage.rglob("*"):
        if path.is_file() and (path.name.startswith("AppleAccount_") or path.suffix == ".fpauth"):
            fail(f"private/runtime artifact bundled in stage: {path}")
    if (stage / "iauth-stage-report.txt").exists():
        report = (stage / "iauth-stage-report.txt").read_text(errors="replace")
        if "cdhash " not in report:
            fail("iauth-stage-report.txt has no CDHash lines")


def read_addon(path: Path) -> dict[str, bytes]:
    data = path.read_bytes()
    if data[:8] != b"NGPUADD2":
        raise ValueError("not an NGPUADD2 addon")
    count = struct.unpack_from("<I", data, 8)[0]
    at = 24
    files: dict[str, bytes] = {}
    for _ in range(count):
        plen, _mode, size, packed = struct.unpack_from("<IIQQ", data, at)
        at += 24
        name = data[at:at + plen - 1].decode()
        at += (plen + 7) & ~7
        body = zlib.decompress(data[at:at + packed])
        at += (packed + 7) & ~7
        if len(body) != size:
            raise ValueError(f"addon entry {name}: size mismatch")
        files[name] = body
    return files


def check_addon(addon: Path) -> None:
    try:
        files = read_addon(addon)
    except Exception as exc:
        fail(f"{addon}: {exc}")
        return
    expected = [
        "iauth-bin/idroid-anisetted",
        "iauth-bin/idroid-nacd",
        "iauth-bin/idroid-fairplayd",
        "iauth-bin/idroid-auth-selftest",
        "iauth/lib/TweakInject.dylib",
        "iauth/lib/AuthCompat.dylib",
        "iauth/lib/AuthCompat.plist",
        "lib/libiauth_tweak.dylib",
        *STATIC_FILES,
    ]
    for name in expected:
        if name not in files:
            fail(f"{addon}: missing addon entry {name}")
    for name, (kind, subtype) in EXPECTED_ARCH.items():
        if name in files:
            try:
                cputype, got_sub, filetype = mach_header(files[name])
            except Exception as exc:
                fail(f"{addon}:{name}: {exc}")
                continue
            if cputype != CPU_TYPE_ARM64 or got_sub != subtype:
                fail(f"{addon}:{name}: wrong architecture")
            want_ft = MH_EXECUTE if kind == "exec" else MH_DYLIB
            if filetype != want_ft:
                fail(f"{addon}:{name}: wrong Mach-O filetype")
    for name in files:
        if name.startswith("iauth/") and ("AppleAccount_" in name or name.endswith(".fpauth")):
            fail(f"{addon}: private/runtime artifact in addon: {name}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-only", action="store_true")
    parser.add_argument("--stage", type=Path)
    parser.add_argument("--addon", type=Path)
    parser.add_argument("--allow-missing-importer", action="store_true")
    args = parser.parse_args()

    check_plists(ROOT / "launchd")
    check_authcompat_plist(ROOT / "AuthCompat.plist")
    # Also lint the source entitlements plist.
    try:
        ent = plistlib.loads((ROOT / "entitlements" / "iauth-no-container.entitlements").read_bytes())
        if ent.get("com.apple.private.security.no-container") is not True:
            fail("no-container entitlement must be true")
    except Exception as exc:
        fail(f"entitlements plist: {exc}")

    if args.stage:
        check_stage(args.stage, args.allow_missing_importer)
    if args.addon:
        check_addon(args.addon)
    if not args.repo_only and not args.stage and not args.addon:
        parser.error("choose --repo-only, --stage DIR and/or --addon FILE")

    if errors:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        return 1
    print("PASS: iAuth UKE plists/layout checks")
    return 0


if __name__ == "__main__":
    sys.exit(main())
