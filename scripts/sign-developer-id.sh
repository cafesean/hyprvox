#!/usr/bin/env bash
# Developer ID sign, notarize and staple dist/HyprVox.app (built by scripts/build-app.sh), then zip it
# as dist/HyprVox.zip and dist/CallScribe.zip (same bytes, old links keep working). A notarized app opens
# on any Mac without a Gatekeeper warning.
#
# Inside-out, never --deep: each framework first, then the app with the hardened runtime and
# scripts/hyprvox-runtime.entitlements (microphone).
#
# Usage: scripts/sign-developer-id.sh [path/to/HyprVox.app]
# Env:   SIGN_ID (required: "Developer ID Application: <name> (<team id>)"; no default)
#        ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (App Store Connect key, for notarytool)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP="${1:-$ROOT/dist/HyprVox.app}"
: "${SIGN_ID:?set SIGN_ID to a Developer ID Application identity}"
: "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_PATH:?}"
ENT="$ROOT/scripts/hyprvox-runtime.entitlements"
OUT="$(dirname "$APP")"
sign() { codesign --force --timestamp --options runtime --sign "$SIGN_ID" "$@"; }

shopt -s nullglob
for fw in "$APP"/Contents/Frameworks/*.framework; do sign "$fw"; done
for lib in "$APP"/Contents/Resources/*.bundle/**/*.dylib; do sign "$lib"; done
shopt -u nullglob
sign --entitlements "$ENT" "$APP"
codesign --verify --strict --verbose=2 "$APP"

ditto -c -k --keepParent "$APP" "$OUT/HyprVox-notarize.zip"
xcrun notarytool submit "$OUT/HyprVox-notarize.zip" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait --output-format json > "$OUT/notary-hyprvox.json"
grep -q '"status" *: *"Accepted"' "$OUT/notary-hyprvox.json" || { echo "notarization not accepted: see $OUT/notary-hyprvox.json" >&2; exit 4; }
xcrun stapler staple "$APP"
spctl -a -vv "$APP"
rm -f "$OUT/HyprVox-notarize.zip"
(
  cd "$OUT"
  rm -f HyprVox.zip HyprVox.zip.sha256 CallScribe.zip CallScribe.zip.sha256
  ditto -c -k --keepParent HyprVox.app HyprVox.zip
  cp HyprVox.zip CallScribe.zip
  shasum -a 256 HyprVox.zip > HyprVox.zip.sha256
  shasum -a 256 CallScribe.zip > CallScribe.zip.sha256
)
echo "signed, notarized, stapled: $APP; zips in $OUT"
