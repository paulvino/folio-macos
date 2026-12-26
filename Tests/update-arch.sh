#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Release/sparkle.sh
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
ditto dist/Folio.app "$temp/Folio.app"
check_slices "$temp/Folio.app"
helper="$temp/Folio.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer"
lipo "$helper" -thin x86_64 -output "$temp/thin"
mv "$temp/thin" "$helper"
if check_slices "$temp/Folio.app" >"$temp/check" 2>&1; then
  echo 'Missing arm64 slice accepted' >&2
  exit 1
fi
grep Installer "$temp/check"
echo 'Rejected single-architecture installer'
