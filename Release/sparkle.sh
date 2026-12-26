# Sourced only after mode and release authorization checks.
sparkle_sdk() {
  local pin=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
  local archive="$ROOT/build/sparkle/sdk.tar.xz"
  mkdir -p "$ROOT/build/sparkle"
  if [[ ! -f $archive ]]; then
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 \
      https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz -o "$STAGE/sdk"
    mv "$STAGE/sdk" "$archive"
  fi
  SDKROOT_SPARKLE="$STAGE/sdk-files"
  mkdir "$SDKROOT_SPARKLE"
  cp "$archive" "$STAGE/pinned.tar.xz"
  echo "$pin  $STAGE/pinned.tar.xz" | shasum -a 256 -c -
  tar -xf "$STAGE/pinned.tar.xz" -C "$SDKROOT_SPARKLE" Sparkle.framework bin LICENSE
  mkdir "$APP/Contents/Frameworks"
  ditto "$SDKROOT_SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
  cp "$SDKROOT_SPARKLE/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
  EXTRA=("-F$SDKROOT_SPARKLE" -framework Sparkle -framework Security -Wl,-rpath,@executable_path/../Frameworks)
  if [[ $MODE == staging && -n ${FOLIO_QA_PORT:-} ]]; then
    EXTRA+=(-DFOLIO_UPDATE_TEST -ITests)
  fi
}

valid_build() {
  [[ $1 =~ ^[1-9][0-9]{0,17}$ ]]
}

configure_updates() {
  local info="$APP/Contents/Info.plist" key url approval
  if [[ $MODE == staging && -n ${FOLIO_QA_PORT:-} ]]; then
    [[ $FOLIO_QA_PORT =~ ^[0-9]{4,5}$ ]] && valid_build "$BUILD" || fail "Invalid QA configuration"
    url="http://127.0.0.1:$FOLIO_QA_PORT"
    key="${FOLIO_QA_PUBLIC:?}"
    approval="${FOLIO_QA_ARCH_PUBLIC:?}"
    if [[ -n ${FOLIO_QA_DOMAIN:-} ]]; then
      [[ $FOLIO_QA_DOMAIN =~ ^app[.]folio[.]uitest[.][A-Fa-f0-9-]{36}$ ]] || fail 'Invalid test domain'
      plutil -replace CFBundleIdentifier -string "$FOLIO_QA_DOMAIN" "$info"
    fi
    plutil -replace CFBundleVersion -string "$BUILD" "$info"
  elif [[ $MODE == beta ]]; then
    local actual
    python3 Release/channel.py beta "$BUILD" || fail 'Beta channel not approved'
    key=$(plutil -extract Beta.PublicKey raw Release.plist)
    approval=$(plutil -extract Beta.ArchitectureKey raw Release.plist)
    url="https://github.com/$(plutil -extract Beta.Repository raw Release.plist)/releases"
    plutil -insert FolioReleases -string "$url" "$info"
    url="$url/latest/download"
  elif [[ $MODE == release ]]; then
    local repo actual
    python3 Release/channel.py release "$BUILD" || fail 'Production channel not approved'
    repo=$(plutil -extract Updates.Repository raw Release.plist)
    approval=$(plutil -extract Updates.ArchitectureKey raw Release.plist)
    key=$(plutil -extract Updates.PublicKey raw Release.plist)
    url="https://github.com/$repo/releases"
    plutil -insert FolioReleases -string "$url" "$info"
    url="$url/latest/download"
  else
    return 0
  fi
  [[ $key =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail 'Invalid public key'
  [[ $approval =~ ^B[A-Za-z0-9+/]{86}=$ ]] || fail 'Missing architecture verification key'
  local feed=appcast.xml
  if [[ $MODE == beta ]]; then
    feed=beta-adhoc-not-notarized.xml
    actual=$("$SDKROOT_SPARKLE/bin/generate_keys" --account folio-beta -p) || fail 'Beta key unavailable'
    [[ $actual == "$key" ]] || fail 'Wrong beta identity'
    xcrun swift "$ROOT/Release/architecture.swift" check-beta "$approval" || fail 'Wrong beta architecture key'
  elif [[ $MODE == release ]]; then
    actual=$("$SDKROOT_SPARKLE/bin/generate_keys" --account folio-production -p) || fail 'Sparkle key unavailable'
    [[ $actual == "$key" ]] || fail 'Wrong Sparkle identity'
    xcrun swift "$ROOT/Release/architecture.swift" check "$approval" || fail 'Architecture key unavailable or incorrect'
  fi
  plutil -insert FolioArchitectureKey -string "$approval" "$info"
  plutil -insert SUFeedURL -string "$url/$feed" "$info"
  plutil -insert SUPublicEDKey -string "$key" "$info"
}

check_slices() {
  python3 - "$1" <<'PY'
import pathlib, plistlib, subprocess, re, sys
root = pathlib.Path(sys.argv[1]) / 'Contents'
def run(*args):
    return subprocess.check_output(args, text=True)
def require(ok, path):
    if not ok:
        raise SystemExit('Incompatible binary or plist: '+str(path))
fw = root / 'Frameworks/Sparkle.framework/Versions/B'
expected = {root/'MacOS/Folio', fw/'Sparkle', fw/'Autoupdate', fw/'Updater.app/Contents/MacOS/Updater',
            fw/'XPCServices/Downloader.xpc/Contents/MacOS/Downloader',
            fw/'XPCServices/Installer.xpc/Contents/MacOS/Installer'}
seen = set()
for p in root.rglob('*'):
    if p.is_symlink() or not p.is_file():
        continue
    if p.name == 'Info.plist':
        d = plistlib.loads(p.read_bytes())
        for v in [d.get('LSMinimumSystemVersion','0'), *d.get('LSMinimumSystemVersionByArchitecture',{}).values()]:
            require(tuple(map(int,v.split('.'))) <= (12,0,0),p)
    if not p.stat().st_mode & 0o111 or 'Mach-O' not in run('file','-b',p):
        continue
    seen.add(p)
    require(set(run('lipo','-archs',p).split()) == {'arm64','x86_64'},p)
    for arch in ['arm64','x86_64']:
        data = run('otool','-arch',arch,'-l',p)
        v = re.search(r'^\s*minos ([0-9.]+)',data,re.M)
        require(v and tuple(map(int,v[1].split('.'))) <= (12,0,0),p)
        print(p.relative_to(root),arch,'minos',v[1])
require(seen == expected, seen ^ expected)
PY
}
