#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1
mkdir -p build
export CFFIXED_USER_HOME="$(mktemp -d "$PWD/build/test-home.XXXXXX")"
cp -R Resources/*.lproj build/
sources=()
for f in Sources/*.m; do
  if [[ "$f" != Sources/main.m && "$f" != Sources/AppController.m ]]; then sources+=("$f"); fi
done
sdk=$(xcrun --show-sdk-path)
xcrun clang -Os -fobjc-arc -fobjc-arc-exceptions -fblocks -mmacosx-version-min=12.0 -isysroot "$sdk" -I"$sdk/usr/include/libxml2" -ISources -ITests -framework Cocoa -framework QuickLookUI -framework ImageIO -lxml2 -lz -lcurl -DFOLIO_TEST_TRANSPORT "${sources[@]}" Tests/fixture_main.m -o build/FolioFixture
xcrun clang -Os -fobjc-arc -fobjc-arc-exceptions -fblocks -mmacosx-version-min=12.0 -isysroot "$sdk" -I"$sdk/usr/include/libxml2" -ISources -ITests -framework Cocoa -framework QuickLookUI -framework ImageIO -lxml2 -lz -lcurl -DFOLIO_TEST_TRANSPORT "${sources[@]}" Tests/test_audit28_epub_cancel.m -o build/Audit28RemapCancel
python3 Tests/test_audit_parser.py
python3 Tests/test_prose_audit.py
python3 Tests/test_asset_slots.py
python3 Tests/test_cover_lifecycle.py
python3 Tests/test_cover_dedup.py
python3 Tests/test_webp_archive.py
python3 Tests/test_fetch_coalescing.py
python3 Tests/test_audit_diagnostics.py
python3 Tests/test_audit_cancellation.py
python3 Tests/test_audit_metadata.py
python3 Tests/test_localization.py
# Audit 28: original regression fixtures exercise the shipping app and archive reader.
python3 Tests/test_audit28_epub_budget.py
python3 Tests/test_audit28_epub_compat.py
python3 Tests/test_audit28_epub_cancel.py
python3 Tests/test_audit28_html.py
python3 Tests/test_audit28_roundtrip.py
bash Tests/test_audit28_sessions.sh
bash Tests/feedback.sh
python3 Tests/test_folio.py
python3 Tests/test_publication.py
python3 Tests/test_budget.py
python3 Tests/test_raster_detail.py
python3 Tests/test_recovery.py
python3 Tests/test_gallery.py
python3 Tests/test_diagnostics.py
python3 Tests/test_export.py
xcrun clang -Os -fobjc-arc -fobjc-arc-exceptions -fblocks -mmacosx-version-min=12.0 -isysroot "$sdk" -I"$sdk/usr/include/libxml2" -ISources -framework Cocoa -framework ImageIO -lxml2 -lz -lcurl Tests/session_test.m Sources/ImageRecovery.m Sources/ImageProcessor.m Sources/HTMLParser.m Sources/Localization.m -o build/SessionTest
build/SessionTest
python3 Tests/test_images.py
xcrun clang -Os -fobjc-arc -fobjc-arc-exceptions -fblocks -mmacosx-version-min=12.0 -isysroot "$sdk" -I"$sdk/usr/include/libxml2" -ISources -framework Cocoa -framework ImageIO -lxml2 Tests/url_test.m Sources/OneDriveImageLoader.m Sources/ImageRecovery.m Sources/ImageProcessor.m Sources/HTMLParser.m Sources/Localization.m -o build/URLTest
build/URLTest
if [[ "${FOLIO_TEST_UI:-0}" == 1 ]]; then
  xcrun clang -Os -fobjc-arc -fobjc-arc-exceptions -fblocks -mmacosx-version-min=12.0 -isysroot "$sdk" \
    -I"$sdk/usr/include/libxml2" -ISources -framework Cocoa -framework QuickLookUI -framework QuartzCore \
    -framework ImageIO -framework UniformTypeIdentifiers -lxml2 -lz -lcurl "${sources[@]}" Sources/AppController.m \
    -Fdist/Folio.app/Contents/Frameworks -framework Sparkle -framework Security -Wl,-rpath,@executable_path/../Frameworks -DFOLIO_FEEDBACK_TEST Tests/diagnostic_ui.m -o build/UITest
  bash Tests/ui.sh
fi
