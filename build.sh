#!/bin/bash
set +x
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
MODE=${1-local}
case "$MODE:${2-}" in
  local:|staging:|beta-preview:|beta:|release:) (( $# <= 1 )) || exit 64;;
  staging:--dry-run) (( $# == 2 )) || exit 64;;
  *) echo 'Usage: build.sh [local | staging [--dry-run] | beta-preview | beta | release]' >&2; exit 64;;
esac
source Release/sign.sh
source Release/sparkle.sh
VERSION=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
BUILD=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
[[ $VERSION =~ ^[0-9]+[.][0-9]+[.][0-9]+$ && $BUILD =~ ^[0-9]+$ ]] || exit 1
if [[ $MODE == staging && -n ${FOLIO_QA_PORT:-} ]]; then
  BUILD=${FOLIO_QA_BUILD:?}
  valid_build "$BUILD" || fail 'Invalid QA build'
fi
NAME="Folio-$VERSION-$BUILD-universal"
VOLUME=Folio
BUNDLE=Folio.app
if [[ $MODE == staging ]]; then
  NAME="$NAME-PRIVATE-ADHOC"
  VOLUME="Folio PRIVATE"
elif [[ $MODE == beta-preview || $MODE == beta ]]; then
  umask 022
  valid_build "$BUILD" || fail 'Invalid beta build'
  previous=$(plutil -extract Updates.HighestBuild raw Release.plist)
  valid_build "$previous" && (( previous >= 15 && BUILD > previous )) || fail 'Stale beta build'
  if [[ $MODE == beta-preview ]]; then
    NAME="$NAME-PRIVATE"
    VOLUME="PRIVATE $VOLUME"
  else
    authorize_beta
    [[ ! -e dist/beta/$NAME ]] || fail 'Beta output already exists'
  fi
elif [[ $MODE == release ]]; then
  trap 'echo "Публичный выпуск заблокирован" >&2' EXIT
  valid_build "$BUILD" || fail "Invalid release build"
  authorize_release
  [[ ! -e dist/release/$NAME ]] || fail 'Release output already exists'
fi
ZIP="$NAME.zip"
# Installed builds 19–21 require this exact enclosure URL.
if [[ $MODE == beta ]]; then ZIP="$NAME-BETA-ADHOC-NOT-NOTARIZED.zip"; fi
mkdir -p build dist
TEMP_ROOT="${TMPDIR:-/tmp}"
STAGE="$(mktemp -d "$TEMP_ROOT/folio-package.XXXXXX")"
MOUNTED=
PENDING=
cleanup_stage() {
  local rc=$?
  if [[ -n ${PENDING:-} && $PENDING == "$ROOT/dist/$MODE/.pending."* ]]; then
    rm -rf -- "$PENDING"
  fi
  if [[ -n ${MOUNTED:-} ]]; then hdiutil detach "$STAGE/mount" -quiet || return 1; fi
  if [[ $MODE == release && $rc != 0 ]]; then echo "Публичный выпуск заблокирован" >&2; fi
  case "$STAGE" in "$TEMP_ROOT"/folio-package.*) /bin/rm -rf -- "$STAGE";; esac
}
trap cleanup_stage EXIT
APP="$STAGE/$BUNDLE"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
sparkle_sdk
cp -X Resources/Info.plist "$APP/Contents/Info.plist"
if [[ $MODE == beta-preview || $MODE == beta ]]; then
  cp -X Resources/Acknowledgments.txt "$APP/Contents/Resources/"
  python3 Release/beta.py "$MODE" "$APP" "$NAME"
fi
configure_updates
SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun clang -Os -fobjc-arc -fobjc-arc-exceptions -fblocks -mmacosx-version-min=12.0 -arch arm64 -arch x86_64 -isysroot "$SDK" -I"$SDK/usr/include/libxml2" -framework Cocoa -framework QuickLookUI -framework QuartzCore -framework ImageIO -framework UniformTypeIdentifiers -lxml2 -lz -lcurl "${EXTRA[@]}" Sources/*.m -o "$APP/Contents/MacOS/Folio"
for lang in en ru; do
  plutil -lint "Resources/$lang.lproj/Localizable.strings"
  mkdir "$APP/Contents/Resources/$lang.lproj"
  cp -X "Resources/$lang.lproj/Localizable.strings" "$APP/Contents/Resources/$lang.lproj/"
done
# Package only public fields, separately from About.
python3 - "$APP/Contents/Resources/About.plist" <<'PY'
import plistlib, sys
with open('Release.plist','rb') as f:
    config = plistlib.load(f)
with open(sys.argv[1],'wb') as f:
    plistlib.dump({key:config[key] for key in ('PublicAuthor','Links')}, f)
from pathlib import Path
with Path(sys.argv[1]).with_name('Feedback.plist').open('wb') as f:
    plistlib.dump({k:config['Feedback'][k] for k in ('Repository','BugURL','FeatureURL','RelayURL','Enabled')}, f)
PY
if [[ $MODE != beta-preview && $MODE != beta ]]; then
  cp -X Resources/Acknowledgments.txt "$APP/Contents/Resources/"
  if [[ $MODE == local ]]; then
    cp -X README.md "$APP/Contents/Resources/Руководство.txt"
  else
    python3 Release/nonbeta.py "$MODE" "$APP" "$NAME"
    cp -X "$APP/Contents/Resources/INSTALL.md" "$APP/Contents/Resources/Руководство.txt"
  fi
fi
printf '\n' >> "$APP/Contents/Resources/Acknowledgments.txt"
cat LICENSE >> "$APP/Contents/Resources/Acknowledgments.txt"
python3 Resources/icon.py "$STAGE/Folio.iconset"
iconutil -c icns -o "$APP/Contents/Resources/Folio.icns" "$STAGE/Folio.iconset"
ARCHS=$(lipo -archs "$APP/Contents/MacOS/Folio")
[[ " $ARCHS " == *" arm64 "* && " $ARCHS " == *" x86_64 "* ]] || fail "Missing universal slices"
echo "Architectures $ARCHS"
check_slices "$APP"
sign_app
if [[ $MODE == release ]]; then notarize_app; fi
if [[ $MODE != local ]]; then
  ditto -c -k --keepParent "$APP" "$STAGE/$ZIP"
  ditto -x -k "$STAGE/$ZIP" "$STAGE/check"
  verify_code "$STAGE/check/$BUNDLE"
  python3 Release/compare.py "$APP" "$STAGE/check/$BUNDLE"
fi
mkdir "$STAGE/image"
ditto "$APP" "$STAGE/image/$BUNDLE"
ln -s /Applications "$STAGE/image/Applications"
cp -X "$APP/Contents/Resources/Руководство.txt" "$STAGE/image/Прочитайте меня.txt"
if [[ $MODE != local ]]; then
  cp -X "$APP/Contents/Resources/INSTALL.md" "$STAGE/image/INSTALL.md"
fi
if [[ $MODE == staging ]]; then
  echo 'PRIVATE – ad hoc. No Apple notarization. Do not distribute.' >"$STAGE/image/PRIVATE.txt"
fi
DMG="$STAGE/$NAME.dmg"
hdiutil create -quiet -volname "$VOLUME" -fs HFS+ -format UDZO -srcfolder "$STAGE/image" "$DMG"
if [[ $MODE == release ]]; then notarize; fi
hdiutil verify -quiet "$DMG"
mkdir "$STAGE/mount"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$STAGE/mount" "$DMG"
MOUNTED=1
PACKED="$STAGE/mount/$BUNDLE"
verify_code "$PACKED"
python3 Release/compare.py "$APP" "$PACKED"
[[ $(readlink "$STAGE/mount/Applications") == /Applications ]]
if [[ $MODE == release ]]; then
  spctl --assess --type execute --verbose=4 "$PACKED"
  codesign --verify --check-notarization --strict "$PACKED"
fi
hdiutil detach -quiet "$STAGE/mount"
MOUNTED=
if [[ $MODE == local ]]; then
  python3 "$ROOT/Release/local_install.py" "$APP" "$DMG" "$ROOT/dist"
  shasum -a 256 dist/Folio.dmg
  exit 0
fi
OUT="$ROOT/dist/$MODE/$NAME"
mkdir -p "$ROOT/dist/$MODE"
if [[ $MODE == beta-preview ]]; then
  OUT=$(mktemp -d "$OUT.XXXXXX")
elif [[ $MODE == staging ]]; then
  OUT=$(mktemp -d "$OUT.XXXXXX")
  echo 'PRIVATE AD HOC – готов к подписанию, публичный выпуск заблокирован' | tee "$OUT/STATUS.txt"
else
  FINAL=$OUT
  OUT=$(mktemp -d "$ROOT/dist/$MODE/.pending.XXXXXX")
  PENDING=$OUT
  if [[ $MODE == release ]]; then cp "$STAGE/"*submission-id "$OUT/"; fi
fi
cp "$APP/Contents/Resources/"{NOTES,INSTALL}.md "$OUT/"
if [[ $MODE == beta-preview || $MODE == beta ]]; then
  plutil -extract FolioDistribution raw "$APP/Contents/Info.plist" | tee "$OUT/STATUS.txt"
fi
mv "$DMG" "$STAGE/$ZIP" "$OUT/"
cd "$OUT"
shasum -a 256 "$NAME.dmg" "$ZIP" >SHA256SUMS
shasum -a 256 -c SHA256SUMS
if [[ $MODE == release || $MODE == beta ]]; then
  python3 "$ROOT/Release/feed.py" "$SDKROOT_SPARKLE/bin/sign_update" "$APP" "$ZIP" "$MODE"
  shasum -a 256 -c SHA256SUMS
  [[ ! -e $FINAL ]] || fail 'Release output already exists'
  python3 "$ROOT/Release/promote.py" "$OUT" "$FINAL"
  OUT=$FINAL
fi
printf '%s\n' "$OUT"
