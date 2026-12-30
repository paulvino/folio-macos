#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work=$(mktemp -d "$PWD/build/audit28-session.XXXXXX")
export CFFIXED_USER_HOME="$work/home"; mkdir "$CFFIXED_USER_HOME" "$work/books"
export PYTHONDONTWRITEBYTECODE=1
cp -R Resources/*.lproj "$work/"
sdk=$(xcrun --show-sdk-path)
sources=()
for f in Sources/*.m; do
  if [[ "$f" != Sources/main.m && "$f" != Sources/AppController.m ]]; then sources+=("$f"); fi
done
flags=(-Os -fobjc-arc -fobjc-arc-exceptions -fblocks -mmacosx-version-min=12.0 -isysroot "$sdk" "-I$sdk/usr/include/libxml2" -ISources -ITests -framework Cocoa -framework QuickLookUI -framework ImageIO -lxml2 -lz -lcurl -DFOLIO_TEST_TRANSPORT)
xcrun clang "${flags[@]}" "${sources[@]}" Tests/test_audit28_sessions.m -o "$work/SessionTest"
xcrun clang "${flags[@]}" "${sources[@]}" Tests/test_audit28_zip.m -o "$work/ZIPTest"
python3 - "$work/descriptor.zip" <<'PY'
import io,sys,zipfile
class NonSeek(io.BytesIO):
    def seekable(self): return False
    def seek(self,*args): raise io.UnsupportedOperation()
data=NonSeek()
with zipfile.ZipFile(data,'w') as z:
    z.writestr('mimetype',b'application/epub+zip',compress_type=0)
    z.writestr('META-INF/',b'',compress_type=8)
    z.writestr('META-INF/a.dat',b'Descriptor'*500000,compress_type=8)
open(sys.argv[1],'wb').write(data.getvalue())
PY
"$work/SessionTest" "$work/books"
"$work/ZIPTest" "$work/descriptor.zip"
