#!/bin/bash
# Isolated GUI session only. No signing identity, no Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
if pgrep -x Folio >/dev/null; then echo 'Folio already running' >&2; exit 1; fi
FOLIO_QA_DOMAIN="app.folio.uitest.$(uuidgen)"
export FOLIO_QA_DOMAIN
if defaults read "$FOLIO_QA_DOMAIN" >/dev/null 2>&1; then echo "Use a fresh disposable macOS account for A/B" >&2; exit 1; fi
umask 077
mkdir -p build/qa
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
echo "$temp" >build/qa/keypath
xcrun swift Tests/update-key.swift "$temp/key" >build/qa/public
xcrun swift Release/architecture.swift test-key "$temp/arch" >build/qa/arch-public
bash Tests/update-build.sh
archive=build/sparkle/sdk.tar.xz
pin=$(awk -F= '/^  local pin=/{print $2}' Release/sparkle.sh)
echo "$pin  $archive" | shasum -a 256 -c -
tar -xf "$archive" -C "$temp" bin/sign_update
python3 Tests/update-test.py
python3 Tests/update-auto.py
python3 Tests/update-thin.py
