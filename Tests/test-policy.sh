#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/StayOnHelperTest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
cp Assets/Defaults.plist "$tmp/settings.plist"
xcrun clang -fobjc-arc -O2 -Wall -Werror Source/StayOnHelper.m -o "$tmp/StayOnHelper" -framework IOKit -framework CoreGraphics -framework Foundation -lsqlite3
"$tmp/StayOnHelper" --test
