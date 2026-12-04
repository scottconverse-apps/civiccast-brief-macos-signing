#!/bin/bash
# Adapted from the owner's proven civiccast-lite-macos-signing workflow.
set -euo pipefail
export LC_ALL=C PYTHONDONTWRITEBYTECODE=1
fail() { echo "ERROR: $*" >&2; exit 1; }
for name in RUNNER_TEMP SOURCE_TAG MACOS_CERT_APP_P12_BASE64 MACOS_CERT_INSTALLER_P12_BASE64 MACOS_CERT_P12_PASSWORD APPLE_TEAM_ID APPLE_API_KEY_P8_BASE64 APPLE_API_KEY_ID APPLE_API_ISSUER_ID; do
  [ -n "${!name:-}" ] || fail "required input $name is empty"
done
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || fail 'native Apple Silicon macOS required'
[ "$APPLE_TEAM_ID" = NMXX76RGFN ] || fail 'unexpected Apple Team ID'
[[ "$SOURCE_TAG" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)(\.[0-9]+)?(-[0-9A-Za-z.-]+)?$ ]] || fail 'tag must begin vMAJOR.MINOR.PATCH with optional numeric component and candidate suffix'
VERSION="${BASH_REMATCH[1]}${BASH_REMATCH[2]:-}"
SOURCE_DIR="${SOURCE_DIR:-source}"
SIGNED_DIR="${SIGNED_DIR:-$RUNNER_TEMP/signed}"
EVIDENCE="$RUNNER_TEMP/signing-evidence"
case "$SIGNED_DIR" in "$RUNNER_TEMP"/*) ;; *) fail 'signed output must be under RUNNER_TEMP' ;; esac
[ ! -e "$SIGNED_DIR" ] || fail 'signed output already exists'
[ -d "$SOURCE_DIR/.git" ] || fail 'tagged source checkout missing'
SOURCE_HEAD=$(git -C "$SOURCE_DIR" rev-parse HEAD)
TAG_HEAD=$(git -C "$SOURCE_DIR" rev-parse "refs/tags/${SOURCE_TAG}^{commit}")
[ "$SOURCE_HEAD" = "$TAG_HEAD" ] || fail 'source checkout does not match input tag'
source "$SOURCE_DIR/ops/macos/macho.sh"
mkdir -p "$EVIDENCE"
umask 077
WORK_DIR=$(mktemp -d "$RUNNER_TEMP/civiccast-brief-sign.XXXXXX")
printf '%s\n' "$WORK_DIR" > "$RUNNER_TEMP/civiccast-brief-signing-workdir.txt"
trap 'bash cleanup-macos.sh' EXIT
KEYCHAIN="$WORK_DIR/signing.keychain-db"
KEYCHAIN_PASSWORD=$(openssl rand -hex 32)
APP_P12="$WORK_DIR/app.p12"
INSTALLER_P12="$WORK_DIR/installer.p12"
API_KEY_P8="$WORK_DIR/AuthKey.p8"
printf '%s' "$MACOS_CERT_APP_P12_BASE64" | base64 -D > "$APP_P12"
printf '%s' "$MACOS_CERT_INSTALLER_P12_BASE64" | base64 -D > "$INSTALLER_P12"
printf '%s' "$APPLE_API_KEY_P8_BASE64" | base64 -D > "$API_KEY_P8"
chmod 600 "$APP_P12" "$INSTALLER_P12" "$API_KEY_P8"
security list-keychains -d user | sed -E 's/^[[:space:]]*"(.*)"[[:space:]]*$/\1/' > "$WORK_DIR/search-list.txt"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$APP_P12" -k "$KEYCHAIN" -P "$MACOS_CERT_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/productsign -T /usr/bin/productbuild
security import "$INSTALLER_P12" -k "$KEYCHAIN" -P "$MACOS_CERT_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/productsign -T /usr/bin/productbuild
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
original=()
while IFS= read -r line; do original+=("$line"); done < "$WORK_DIR/search-list.txt"
security list-keychains -d user -s "$KEYCHAIN" "${original[@]}" >/dev/null
APP_IDENTITY="Developer ID Application: SCOTT GREGORY CONVERSE ($APPLE_TEAM_ID)"
INSTALLER_IDENTITY="Developer ID Installer: SCOTT GREGORY CONVERSE ($APPLE_TEAM_ID)"
security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "$APP_IDENTITY" >/dev/null || fail 'Application identity missing from imported Keychain'
security find-identity -v "$KEYCHAIN" | grep -F "$INSTALLER_IDENTITY" >/dev/null || fail 'Installer identity missing from imported Keychain'

# Use the tagged product's own builder; signing never substitutes another build.
umask 022
env -u MACOS_CERT_APP_P12_BASE64 -u MACOS_CERT_INSTALLER_P12_BASE64 -u MACOS_CERT_P12_PASSWORD -u APPLE_TEAM_ID -u APPLE_API_KEY_P8_BASE64 -u APPLE_API_KEY_ID -u APPLE_API_ISSUER_ID \
  CIVICCAST_BUILD_VERSION="$VERSION" bash "$SOURCE_DIR/ops/macos/build.sh" "$RUNNER_TEMP/unsigned" > "$EVIDENCE/build.log" 2>&1 || {
    tail -n 80 "$EVIDENCE/build.log" >&2
    fail 'source-owned Mac build failed'
  }
mkdir -p "$WORK_DIR/payload"
ditto -x -k "$RUNNER_TEMP/unsigned/CivicCast-Brief-macOS-arm64.app.zip" "$WORK_DIR/payload"
APP_DIR="$WORK_DIR/payload/CivicCast Brief.app"
[ -d "$APP_DIR" ] || fail 'source builder app ZIP has no CivicCast Brief.app'
[ "$(cat "$APP_DIR/Contents/Resources/CANDIDATE.txt")" = "$SOURCE_HEAD" ] || fail 'built app source commit mismatch'
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")" = "$VERSION" ] || fail 'built app version mismatch'
find "$APP_DIR" \( -type f -o -type d \) -exec chmod u+w {} +
while IFS= read -r -d '' item; do
  if is_macho_runtime "$item"; then
    codesign --force --options runtime --timestamp --sign "$APP_IDENTITY" --keychain "$KEYCHAIN" "$item"
  fi
done < <(find "$APP_DIR" -type f -print0)
while IFS= read -r -d '' bundle; do
  codesign --force --options runtime --timestamp --sign "$APP_IDENTITY" --keychain "$KEYCHAIN" "$bundle"
done < <(find "$APP_DIR" -depth -type d \( -name '*.framework' -o -name '*.bundle' -o -name '*.xpc' \) -print0)
while IFS= read -r -d '' bundle; do
  codesign --force --options runtime --timestamp --sign "$APP_IDENTITY" --keychain "$KEYCHAIN" "$bundle"
done < <(find "$APP_DIR" -depth -type d -name '*.app' -print0)
"$APP_DIR/Contents/MacOS/civiccast-brief" --version
"$APP_DIR/Contents/MacOS/civiccast-brief" doctor > "$EVIDENCE/signed-doctor.json"
find "$APP_DIR" \( -type f -o -type d \) -exec chmod a-w {} +

# Gate E: independently re-detect EVERY runtime file, collect all misses before
# failing. No file-description filters, --deep signing or broad entitlements.
SIGNED_MACHO_COUNT=0
BAD_MACHO_COUNT=0
while IFS= read -r -d '' item; do
  if is_macho_runtime "$item"; then
    SIGNED_MACHO_COUNT=$((SIGNED_MACHO_COUNT + 1))
    valid=1
    codesign --verify --all-architectures --strict "$item" >/dev/null 2>&1 || valid=0
    details=$(codesign -dv --verbose=4 "$item" 2>&1) || valid=0
    printf '%s\n' "$details" | grep -Fx "Authority=$APP_IDENTITY" >/dev/null || valid=0
    printf '%s\n' "$details" | grep -Fx "TeamIdentifier=$APPLE_TEAM_ID" >/dev/null || valid=0
    printf '%s\n' "$details" | grep -E '^Timestamp=.' >/dev/null || valid=0
    printf '%s\n' "$details" | grep -E '^CodeDirectory .*flags=.*runtime' >/dev/null || valid=0
    if [ "$valid" -ne 1 ]; then
      printf 'SIGNATURE GATE FAILED: %s\n' "$item" >&2
      BAD_MACHO_COUNT=$((BAD_MACHO_COUNT + 1))
    fi
  fi
done < <(find "$APP_DIR" -type f -print0)
printf 'Pre-notarization Gate E: Mach-O count=%s, failures=%s\n' "$SIGNED_MACHO_COUNT" "$BAD_MACHO_COUNT" | tee "$EVIDENCE/macho-gate.txt"
[ "$SIGNED_MACHO_COUNT" -gt 0 ] && [ "$BAD_MACHO_COUNT" -eq 0 ] || fail 'Mach-O signature gate failed before Apple upload'
codesign --verify --deep --strict --verbose=4 "$APP_DIR" > "$EVIDENCE/app-signature.txt" 2>&1
codesign -dv --verbose=4 "$APP_DIR" > "$EVIDENCE/app-signature-details.txt" 2>&1
grep -Fx "Authority=$APP_IDENTITY" "$EVIDENCE/app-signature-details.txt" >/dev/null || fail 'app bundle authority mismatch'
grep -Fx "TeamIdentifier=$APPLE_TEAM_ID" "$EVIDENCE/app-signature-details.txt" >/dev/null || fail 'app bundle team mismatch'
grep -E '^Timestamp=.' "$EVIDENCE/app-signature-details.txt" >/dev/null || fail 'app timestamp missing'
mkdir -p "$SIGNED_DIR"
PKG_BASENAME="CivicCast-Brief-$VERSION-arm64-${SOURCE_HEAD:0:9}.pkg"
SIGNED_PKG="$SIGNED_DIR/$PKG_BASENAME"
productbuild --component "$APP_DIR" /Applications --identifier org.civiccastbrief.operator --version "$VERSION" --sign "$INSTALLER_IDENTITY" --keychain "$KEYCHAIN" --timestamp "$SIGNED_PKG"

creds=(--key "$API_KEY_P8" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID")
submit_json=$(xcrun notarytool submit "$SIGNED_PKG" "${creds[@]}" --output-format json) || fail 'notarytool submit failed'
printf '%s\n' "$submit_json" > "$EVIDENCE/notary-submit.json"
submission_id=$(printf '%s' "$submit_json" | jq -er '.id | select(test("^[0-9a-fA-F-]{36}$"))') || fail 'invalid notary submission ID'
printf 'Submission ID: %s\n' "$submission_id"
wait_rc=0
wait_json=$(xcrun notarytool wait "$submission_id" "${creds[@]}" --timeout 120m --output-format json) || wait_rc=$?
printf '%s\n' "$wait_json" > "$EVIDENCE/notary-wait.json"
status=$(printf '%s' "$wait_json" | jq -r '.status // empty' 2>/dev/null || true)
if [ "$wait_rc" -ne 0 ] || [ -z "$status" ]; then
  info_json=$(xcrun notarytool info "$submission_id" "${creds[@]}" --output-format json) || fail 'notarytool info failed'
  printf '%s\n' "$info_json" > "$EVIDENCE/notary-info.json"
  status=$(printf '%s' "$info_json" | jq -er '.status') || fail 'notary status missing'
fi
if [ "$status" != Accepted ]; then
  xcrun notarytool log "$submission_id" "${creds[@]}" | tee "$EVIDENCE/notary-log.json"
  fail "Notarization $status for submission $submission_id"
fi
printf 'Notarization status: Accepted\n'
xcrun notarytool log "$submission_id" "${creds[@]}" > "$EVIDENCE/notary-log.json"
xcrun stapler staple "$SIGNED_PKG"
xcrun stapler validate "$SIGNED_PKG"
pkgutil --check-signature "$SIGNED_PKG" > "$EVIDENCE/package-signature.txt" 2>&1 || fail 'package signature invalid'
grep -F "$INSTALLER_IDENTITY" "$EVIDENCE/package-signature.txt" >/dev/null || fail 'Installer authority missing'
spctl -a -vvv -t install "$SIGNED_PKG" > "$EVIDENCE/gatekeeper.txt" 2>&1 || { cat "$EVIDENCE/gatekeeper.txt"; fail 'Gatekeeper rejected package'; }
grep -Fx 'source=Notarized Developer ID' "$EVIDENCE/gatekeeper.txt" >/dev/null || fail 'Gatekeeper source is not Notarized Developer ID'
cat "$EVIDENCE/package-signature.txt" "$EVIDENCE/gatekeeper.txt"
printf '{"source_repository":"scottconverse/civiccast-brief","source_ref":"refs/tags/%s","source_commit":"%s","package_version":"%s","architecture":"arm64","notarization_status":"Accepted","notary_submission_id":"%s","signed_macho_count":%s}\n' "$SOURCE_TAG" "$SOURCE_HEAD" "$VERSION" "$submission_id" "$SIGNED_MACHO_COUNT" > "$SIGNED_DIR/BUILD-PROVENANCE.json"
(cd "$SIGNED_DIR" && shasum -a 256 "$PKG_BASENAME") | tee "$SIGNED_DIR/SHA256SUMS.txt"
