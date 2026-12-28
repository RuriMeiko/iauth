#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# launchd starts all owner jobs together.  Wait for iauth-jb-bootstrap.sh to
# finish creating /var/jb, then exec the real daemon so getprogname() is the
# daemon name expected by AuthCompat/TweakInject.
set -eu

name="${1:?usage: iauth-launch-daemon.sh NAME PORT}"
port="${2:?usage: iauth-launch-daemon.sh NAME PORT}"
ready=/private/var/jb/tmp/.iauth-ready
limit=60

while [ ! -f "$ready" ]; do
  limit=$((limit - 1))
  if [ "$limit" -le 0 ]; then
    echo "iauth-launch-daemon: timed out waiting for $ready" >&2
    exit 1
  fi
  /bin/sleep 1
done

daemon="/usr/libexec/$name"
if [ ! -x "$daemon" ]; then
  echo "iauth-launch-daemon: missing executable $daemon" >&2
  exit 1
fi
exec "$daemon" --port "$port" --state-dir /private/var/jb/var/db/idroid-auth
