#!/usr/bin/env bash
set -euo pipefail
umask 077
# This script replaces the user keychain search list; never run it on a personal Mac.
[[ "${GITHUB_ACTIONS:-}" == "true" && "${RUNNER_ENVIRONMENT:-}" == "github-hosted" ]] || {
    echo 'Release signing requires an ephemeral GitHub-hosted runner' >&2; exit 1;
}
version="${1:?Missing release version}"
for required in APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD APPLE_TEAM_ID NOTARY_KEY_P8 NOTARY_KEY_ID NOTARY_ISSUER_ID; do
    [[ -n "${!required:-}" ]] || { echo "Missing release configuration: $required" >&2; exit 1; }
done
signing_dir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/aiquota-release.XXXXXX")"
keychain="$signing_dir/signing.keychain-db"
cleanup() {
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf "$signing_dir"
}
trap cleanup EXIT
signing_password="$(openssl rand -hex 32)"
echo "::add-mask::$signing_password"
export NOTARY_KEY_PATH="$signing_dir/AuthKey.p8"
printf '%s' "$NOTARY_KEY_P8" > "$NOTARY_KEY_PATH"
printf '%s' "$APPLE_CERTIFICATE_P12_BASE64" | base64 --decode > "$signing_dir/certificate.p12"
security create-keychain -p "$signing_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$signing_password" "$keychain"
security import "$signing_dir/certificate.p12" -P "$APPLE_CERTIFICATE_PASSWORD" -k "$keychain" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$signing_password" "$keychain" >/dev/null
# Run only on an ephemeral CI runner.
security list-keychains -d user -s "$keychain"
identities="$(security find-identity -v -p codesigning "$keychain" | awk '/"Developer ID Application:/{print $2}')"
[[ "$(printf '%s\n' "$identities" | sed '/^$/d' | wc -l | tr -d ' ')" == "1" ]] || { echo 'Expected one Developer ID Application identity' >&2; exit 1; }
export CODE_SIGN_IDENTITY="$identities" RELEASE_SIGNING=1
swift build -c release --arch arm64 --arch x86_64
bin_dir="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
bash ./package-app.sh "$bin_dir/AIQuotaHover" "$version" dist
lipo -verify_arch arm64 x86_64 dist/AIQuotaHover.app/Contents/MacOS/AIQuotaHover
bash ./notarize-release.sh dist/AIQuotaHover.app "dist/AIQuotaHover-v$version-macOS.zip" release-reports
