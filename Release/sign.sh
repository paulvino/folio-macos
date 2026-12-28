# Sourced by build.sh. Never use --deep for signing.
fail() { echo "$*" >&2; exit 1; }

authorize_release() {
  [[ ${FOLIO_APPROVE_SHA:-} =~ ^[0-9a-f]{40}$ ]] || fail 'Explicit signing and Apple submission approval required'
  local revision changes
  revision=$(git rev-parse HEAD)
  changes=$(git status --porcelain --untracked-files=all --ignored -- Sources Resources Release Release.plist LICENSE README.md README.ru.md TECHNICAL.md build.sh Tests .github)
  [[ $revision == "$FOLIO_APPROVE_SHA" && -z $changes ]] || fail 'Expected clean approved revision'
  [[ ${FOLIO_TEAM:-} =~ ^[A-Z0-9]{10}$ && ${FOLIO_ID:-} =~ ^[A-F0-9]{40}$ && -n ${FOLIO_PROFILE:-} ]] || fail 'Missing team, identity fingerprint or Keychain profile reference'
  [[ -n $(plutil -extract PublicAuthor raw Release.plist) ]] || fail 'Confirm public credit in Release.plist'
  security find-identity -v -p codesigning | awk -v id="$FOLIO_ID" -v team="$FOLIO_TEAM" '
    $2 == id && $3 == "\"Developer" && $4 == "ID" && $5 == "Application:" && $NF == "(" team ")\"" {ok=1}
    END {exit !ok}' || fail 'Developer ID Application identity unavailable'
  xcrun -f notarytool >/dev/null
  xcrun -f stapler >/dev/null
  xcrun notarytool history --keychain-profile "$FOLIO_PROFILE" >/dev/null 2>&1 || fail 'Notary profile or service unavailable'
}

verify_code() {
  local target=$1 arch details
  codesign --verify --strict --deep --all-architectures --verbose=2 "$target"
  if [[ $MODE == beta || $MODE == beta-preview ]]; then
    for arch in arm64 x86_64; do
      details=$(codesign -dvvv --arch "$arch" "$target" 2>&1)
      grep -q '^Signature=adhoc' <<<"$details" || fail 'Expected ad hoc beta signature'
    done
  elif [[ $MODE == release ]]; then
    codesign --verify --strict --all-architectures -R="anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[subject.OU] = \"$FOLIO_TEAM\"" "$target"
    if [[ $target == *.dmg ]]; then
      details=$(codesign -dvvv "$target" 2>&1)
      grep -q '^Timestamp=' <<<"$details"
    else
      for arch in arm64 x86_64; do
        details=$(codesign -dvvv --arch "$arch" "$target" 2>&1)
        grep -q '^Timestamp=' <<<"$details"
        grep -Eq 'flags=.*runtime' <<<"$details"
      done
    fi
  fi
}

sign_code() {
  if [[ $MODE == release ]]; then
    codesign --force --sign "$FOLIO_ID" --timestamp --options runtime "$1"
  else
    # Ad-hoc code has no Team ID for hardened library validation. Release always uses runtime.
    codesign --force --sign - --timestamp=none "$1"
  fi
  verify_code "$1"
}

# Traverse nested Mach-O files
# first, then their enclosing bundles in postorder. Skip framework aliases.
sign_app() {
  local item
  find "$APP/Contents" -depth \( -type f -o -type d \) -print0 >"$STAGE/tree"
  while IFS= read -r -d '' item; do
    [[ $item != "$APP/Contents/MacOS/Folio" ]] || continue
    if [[ -f $item ]]; then
      case $(file -b "$item") in *Mach-O*) sign_code "$item";; esac
    else
      case "$item" in
        *.app|*.xpc|*.appex|*.framework|*.plugin|*.bundle) sign_code "$item";;
      esac
    fi
  done <"$STAGE/tree"
  sign_code "$APP"
}

notarize() {
  local status
  codesign --force --timestamp --sign "$FOLIO_ID" --identifier app.folio.htmltoepub.dmg "$DMG"
  verify_code "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$FOLIO_PROFILE" --wait --timeout 45m --no-progress --output-format json >"$STAGE/result.json" 2>"$STAGE/error" || fail 'Submission failed or timed out. Check private notary history.'
  status=$(plutil -extract status raw "$STAGE/result.json")
  [[ $status == Accepted ]] || fail 'Not accepted. Inspect private notary log.'
  plutil -extract id raw "$STAGE/result.json" >"$STAGE/submission-id"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  verify_code "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG"
}

notarize_app() {
  ditto -c -k --keepParent "$APP" "$STAGE/submission.zip"
  xcrun notarytool submit "$STAGE/submission.zip" --keychain-profile "$FOLIO_PROFILE" --wait --timeout 45m --no-progress --output-format json >"$STAGE/app-result.json" || fail 'App submission failed'
  [[ $(plutil -extract status raw "$STAGE/app-result.json") == Accepted ]] || fail 'App not accepted'
  plutil -extract id raw "$STAGE/app-result.json" >"$STAGE/app-submission-id"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  verify_code "$APP"
  spctl --assess --type execute --verbose=4 "$APP"
}

authorize_beta() {
  [[ ${FOLIO_BETA_APPROVE_SHA:-} =~ ^[0-9a-f]{40}$ ]] || fail 'Explicit beta approval required'
  local revision changes
  revision=$(git rev-parse HEAD)
  changes=$(git status --porcelain --untracked-files=all --ignored -- Sources Resources Release Release.plist LICENSE README.md README.ru.md TECHNICAL.md build.sh Tests .github)
  [[ $revision == "$FOLIO_BETA_APPROVE_SHA" && -z $changes ]] || fail 'Expected clean approved beta revision'
  [[ -n $(plutil -extract PublicAuthor raw Release.plist) ]] || fail 'Confirm public credit'
}
