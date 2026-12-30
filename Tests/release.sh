#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash -n build.sh
bash -n Release/sign.sh
python3 Tests/test_local_promotion.py
python3 Tests/test_nonbeta_docs.py
unset FOLIO_APPROVE_SHA FOLIO_BETA_APPROVE_SHA
for args in 'beta' 'beta --dry-run' 'release' 'release --dry-run' 'local --dry-run' 'staging --publish' 'unknown'; do
  if bash build.sh $args >/dev/null 2>&1; then echo "Unexpected success: $args"; exit 1; fi
done
# Isolated contract tests. Mock all external signing and assessment calls.
source Release/sign.sh
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
MODE=release
# Exercise authorization without contacting Apple or reading the user's identities.
(
  FOLIO_APPROVE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  FOLIO_TEAM=ABCDEFGHIJ
  FOLIO_PROFILE=fixture
  FOLIO_ID=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
  git() { if [[ $1 == rev-parse ]]; then echo "$FOLIO_APPROVE_SHA"; fi; }
  plutil() { echo Fixture; }
  security() { :; }
  xcrun() { exit 99; }
  if (authorize_release) 2>"$STAGE/identity"; then exit 1; fi
  grep -Fx 'Developer ID Application identity unavailable' "$STAGE/identity"
  security() { echo "1) $FOLIO_ID \"Developer ID Application: Fixture ($FOLIO_TEAM)\""; }
  xcrun() { [[ $1 == -f ]]; }
  if (authorize_release) 2>"$STAGE/identity"; then exit 1; fi
  grep -Fx 'Notary profile or service unavailable' "$STAGE/identity"
)
DMG="$STAGE/test.dmg"
FOLIO_PROFILE=test
FOLIO_ID=test
codesign() { echo "codesign $*" >>"$STAGE/calls"; }
verify_code() { echo verify >>"$STAGE/calls"; }
spctl() { echo assessment >>"$STAGE/calls"; }
xcrun() {
  echo "$1 $2" >>"$STAGE/calls"
  if [[ $1 == notarytool ]]; then
    printf '{"status":"%s","id":"example"}\n' "$RESULT"
  fi
}
for RESULT in Invalid Rejected 'In Progress' Accepted; do
  : >"$STAGE/calls"
  set +e
  (set -e; notarize) 2>"$STAGE/stderr"
  rc=$?
  set -e
  if [[ $RESULT == Accepted ]]; then
    [[ $rc == 0 ]]
    diff -u <(tail -n +2 "$STAGE/calls") <(printf '%s\n' verify 'notarytool submit' 'stapler staple' 'stapler validate' verify assessment)
  else
    [[ $rc != 0 ]]
    if grep -Eq 'stapler|assessment' "$STAGE/calls"; then exit 1; fi
  fi
done
echo 'Mode guards and simulated notary transitions OK'

# No contact with GitHub, no real signing. Verify production gating and URL formation.
source Release/sparkle.sh
export ROOT=$PWD
mkdir -p "$STAGE/config/Folio.app/Contents" "$STAGE/config/bin"
cp Resources/Info.plist "$STAGE/config/Folio.app/Contents/"
cp Release.plist "$STAGE/config/"
cd "$STAGE/config"
APP=$PWD/Folio.app
SDKROOT_SPARKLE=$PWD
export ED="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
export ARCH="B$(printf '%086d' 0)="
export TRACE="$STAGE/trace"
export FAULT=none
cat >bin/generate_keys <<'SH'
#!/bin/bash
echo lookup >>"$TRACE"
[[ $* == '--account folio-production -p' ]] || exit 1
case $FAULT in
  missing-ed) exit 1;;
  wrong-ed) echo "B${ED:1}";;
  failed-ed) echo "$ED"; exit 9;;
  *) echo "$ED";;
esac
SH
cat >bin/xcrun <<'SH'
#!/bin/bash
echo "$*" >>"$TRACE"
[[ $1 == swift && $2 == */Release/architecture.swift && $3 == check && $4 == "$ARCH" ]] || exit 80
case $FAULT in
  missing-arch) exit 44;;
  wrong-arch) [[ $4 == "B1${ARCH:2}" ]] || exit 45;;
  locked) exit 46;;
  failed-arch) echo "$ARCH"; exit 9;;
esac
SH
chmod +x bin/{generate_keys,xcrun}
unset -f xcrun
export PATH="$PWD/bin:$PATH"
plutil -replace Updates.Repository -string example/fixture Release.plist
plutil -replace Updates.PublicKey -string "$ED" Release.plist
plutil -replace Updates.ArchitectureKey -string "$ARCH" Release.plist
plutil -replace Updates.HighestBuild -integer 15 Release.plist
plutil -replace Updates.QAApproved -bool false Release.plist

# Exercise build.sh up to the compiler, with all signing and Apple calls stubbed.
mkdir Release Resources
cp "$ROOT/build.sh" .
cp "$ROOT/Resources/Info.plist" Resources/
cp "$ROOT/Release/"{sparkle.sh,channel.py} Release/
cat >>Release/sparkle.sh <<'SH'
sparkle_sdk() { SDKROOT_SPARKLE=$ROOT; }
SH
cat >Release/sign.sh <<'SH'
fail() { echo "$*" >&2; exit 1; }
authorize_release() { :; }
sign_app() { echo sign >>"$TRACE"; exit 98; }
notarize_app() { echo submit >>"$TRACE"; exit 98; }
notarize() { echo submit >>"$TRACE"; exit 98; }
SH
plutil -replace CFBundleVersion -string 16 Resources/Info.plist
for FAULT in disabled missing-ed wrong-ed failed-ed missing-arch wrong-arch locked failed-arch; do
  : >"$TRACE"
  if bash build.sh release 2>"$STAGE/blocked"; then exit 1; fi
  case $FAULT in
    disabled) [[ ! -s $TRACE ]];;
    *-ed) diff -u <(echo lookup) "$TRACE";;
    *) [[ $(wc -l <"$TRACE") == 2 ]]
       grep -Fx "swift $PWD/Release/architecture.swift check $ARCH" "$TRACE";;
  esac
  echo "Blocked before compiler, signing and submission: $FAULT"
  plutil -replace Updates.QAApproved -bool true Release.plist
done
FAULT=none
check_transition() {
  local previous=$1 BUILD=$2 expected=$3 rc
  cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
  if [[ $previous =~ ^[1-9][0-9]{0,17}$ ]]; then
    plutil -replace Updates.HighestBuild -integer "$previous" Release.plist
  else
    plutil -replace Updates.HighestBuild -string "$previous" Release.plist
  fi
  set +e
  (set -e; configure_updates) 2>"$STAGE/blocked"
  rc=$?
  set -e
  if [[ $expected == allow ]]; then
    [[ $rc == 0 ]]
    [[ $(plutil -extract SUFeedURL raw "$APP/Contents/Info.plist") == https://github.com/example/fixture/releases/latest/download/appcast.xml ]]
  else
    [[ $rc != 0 ]]
  fi
  echo "$previous -> $BUILD: $expected"
}
check_transition 14 15 block
for prev in 15 16 999999999999999998; do
  check_transition "$prev" "$((prev-1))" block
  check_transition "$prev" "$prev" block
  check_transition "$prev" "$((prev+1))" allow
done
for invalid in 0 016 1000000000000000000 18446744073709551632 999999999999999999999999; do
  check_transition 15 "$invalid" block
  check_transition "$invalid" 16 block
done
echo 'QA gate, identities, build range and stable URL OK'

mkdir initial second
python3 "$ROOT/Release/promote.py" initial final
if python3 "$ROOT/Release/promote.py" second final 2>"$STAGE/exists"; then exit 1; fi
[[ -d final && -d second && ! -e final/second ]]
echo 'Atomic no-clobber directory promotion OK'
