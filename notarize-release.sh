#!/usr/bin/env bash
set -euo pipefail
app="${1:?Missing app}"
archive="${2:?Missing ZIP}"
reports="${3:?Missing reports directory}"
: "${NOTARY_KEY_PATH:?Missing API key path}"
: "${NOTARY_KEY_ID:?Missing NOTARY_KEY_ID}"
: "${NOTARY_ISSUER_ID:?Missing NOTARY_ISSUER_ID}"
: "${APPLE_TEAM_ID:?Missing APPLE_TEAM_ID}"
# A failed retry must not leave an old checksum advertising a verified archive.
rm -f "$archive.sha256"
mkdir -p "$reports"
codesign --verify --deep --strict "$app"
metadata="$(codesign -dv --verbose=4 "$app" 2>&1)"
[[ "$metadata" == *"Authority=Developer ID Application:"* && "$metadata" == *"runtime"* && "$metadata" == *"Timestamp="* ]] && printf '%s\n' "$metadata" | /usr/bin/grep -Fxq "TeamIdentifier=$APPLE_TEAM_ID" || { echo 'Invalid distribution signature' >&2; exit 1; }
printf '%s\n' "$metadata" | /usr/bin/grep -Fxq 'Identifier=com.local.ai-quota-hover' || { echo 'Unexpected bundle identifier' >&2; exit 1; }
codesign -d -r- "$app" > "$reports/designated-requirement.txt" 2>&1
notary_auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
ditto -c -k --keepParent "$app" "$archive"
submit_exit=0
xcrun notarytool submit "$archive" "${notary_auth[@]}" --wait --timeout 30m --output-format json > "$reports/submission.json" || submit_exit=$?
submission_id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$reports/submission.json" 2>/dev/null || true)"
if [[ -n "$submission_id" ]]; then
    xcrun notarytool log "$submission_id" "${notary_auth[@]}" "$reports/notary-log.json" || true
fi
[[ "$submit_exit" == "0" ]] || { echo 'Notarization failed or timed out; publication stopped' >&2; exit 1; }
python3 - "$reports/submission.json" <<'PY'
import json,sys
if json.load(open(sys.argv[1])).get('status') != 'Accepted':
    raise SystemExit('Apple did not accept notarization; publication stopped')
PY
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --deep --strict "$app"
spctl --assess --type execute --verbose=2 "$app"
rm -f "$archive"
ditto -c -k --keepParent "$app" "$archive"
verify_dir="$(mktemp -d "${TMPDIR:-/tmp}/aiquota-release-check.XXXXXX")"
trap 'rm -rf "$verify_dir"' EXIT
ditto -x -k "$archive" "$verify_dir"
codesign --verify --deep --strict "$verify_dir/AIQuotaHover.app"
xcrun stapler validate "$verify_dir/AIQuotaHover.app"
spctl --assess --type execute "$verify_dir/AIQuotaHover.app"
(cd "$(dirname "$archive")" && shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256")
