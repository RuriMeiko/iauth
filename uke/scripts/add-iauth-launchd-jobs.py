#!/usr/bin/env python3
"""Merge the proposed org.unixnu.iauth.* jobs into a launchd cache plist.

This only edits the plist: the UKE builder still serializes and signs it with
Apple's plutil/codesign (detached signature, target page size) and adds the
resulting CDHash to owner trust.  Existing jobs and unrelated keys are kept.
"""
from __future__ import annotations

import argparse
import plistlib
import sys
from pathlib import Path

LABEL_PREFIX = "org.unixnu.iauth."
KEY_PREFIX = "/System/Library/LaunchDaemons/"
ALLOWED_PROGRAMS = ("/bin/sh", "/usr/libexec/idroid-")
JOB_PORTS = {
    "org.unixnu.iauth.anisetted": ("idroid-anisetted", "6969"),
    "org.unixnu.iauth.nacd": ("idroid-nacd", "19836"),
    "org.unixnu.iauth.fairplayd": ("idroid-fairplayd", "6968"),
}


def validate_job(job: dict, source: Path) -> str:
    label = job.get("Label")
    if not isinstance(label, str) or not label.startswith(LABEL_PREFIX):
        raise SystemExit(f"{source}: Label must start with {LABEL_PREFIX!r}")
    args = job.get("ProgramArguments")
    if not isinstance(args, list) or not args or not all(isinstance(x, str) for x in args):
        raise SystemExit(f"{source}: ProgramArguments must be a non-empty string array")
    if not args[0].startswith(ALLOWED_PROGRAMS):
        raise SystemExit(f"{source}: ProgramArguments[0] must be under /bin/sh or /usr/libexec/idroid-")
    if args[0] == "/bin/sh":
        if len(args) < 2 or not args[1].startswith("/private/var/ngpu/iauth/scripts/"):
            raise SystemExit(f"{source}: /bin/sh job must run an iauth script")
    if job.get("RunAtLoad") is not True:
        raise SystemExit(f"{source}: RunAtLoad must be true")
    if label in JOB_PORTS:
        if job.get("KeepAlive") is not True or job.get("UserName") != "root":
            raise SystemExit(f"{source}: daemon needs KeepAlive=true and UserName=root")
        want_name, want_port = JOB_PORTS[label]
        if args[0] == "/bin/sh":
            if args[2:] != [want_name, want_port]:
                raise SystemExit(f"{source}: daemon arguments {args[2:]!r} != {[want_name, want_port]!r}")
        elif args[0] != "/usr/libexec/" + want_name or "--port" not in args or want_port not in args:
            raise SystemExit(f"{source}: unexpected daemon ProgramArguments")
    else:
        if job.get("KeepAlive") is not False:
            raise SystemExit(f"{source}: {label} must be a one-shot bootstrap job")
    return label


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True, help="existing launchd.plist (XML or binary)")
    parser.add_argument("--daemons", type=Path, required=True, help="directory containing org.unixnu.iauth.*.plist")
    parser.add_argument("--output", type=Path, required=True, help="merged plist output")
    parser.add_argument("--format", choices=("binary", "xml"), default="binary")
    parser.add_argument("--allow-existing-identical", action="store_true", default=True)
    args = parser.parse_args()

    cache = plistlib.loads(args.cache.read_bytes())
    if not isinstance(cache, dict) or not isinstance(cache.get("LaunchDaemons"), dict):
        raise SystemExit(f"{args.cache}: missing LaunchDaemons dictionary")
    jobs = cache["LaunchDaemons"]

    found = {}
    for source in sorted(args.daemons.glob("org.unixnu.iauth.*.plist")):
        job = plistlib.loads(source.read_bytes())
        label = validate_job(job, source)
        if label in found:
            raise SystemExit(f"duplicate label {label}: {found[label][0]} and {source}")
        found[label] = (source, job)

    expected = {
        "org.unixnu.iauth.bootstrap",
        "org.unixnu.iauth.anisetted",
        "org.unixnu.iauth.nacd",
        "org.unixnu.iauth.fairplayd",
    }
    missing = expected - set(found)
    if missing:
        raise SystemExit(f"missing jobs: {', '.join(sorted(missing))}")

    added = 0
    for label, (source, job) in sorted(found.items()):
        key = KEY_PREFIX + label + ".plist"
        previous = jobs.get(key)
        if previous is not None and previous != job:
            raise SystemExit(f"{key} already exists with different contents")
        if previous is None:
            added += 1
        jobs[key] = job

    fmt = plistlib.FMT_BINARY if args.format == "binary" else plistlib.FMT_XML
    args.output.write_bytes(plistlib.dumps(cache, fmt=fmt, sort_keys=False))
    print(f"merged {len(found)} iauth jobs ({added} new) into {args.output}; next: serialize/sign with UKE builder")
    return 0


if __name__ == "__main__":
    sys.exit(main())
