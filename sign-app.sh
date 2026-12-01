#!/usr/bin/env bash
set -euo pipefail

app_bundle="${1:?Usage: sign-app.sh path/to/AIQuotaHover.app}"
identity_file="${HOME}/Library/Application Support/AIQuotaHover/Signing/identity.sha1"
if [[ "${RELEASE_SIGNING:-0}" == "1" && ( -z "${CODE_SIGN_IDENTITY:-}" || "${CODE_SIGN_IDENTITY:-}" == "-" ) ]]; then
    echo 'Release requires an explicit Developer ID identity; local fallback is forbidden.' >&2
    exit 1
fi
if [[ -n "${CODE_SIGN_IDENTITY:-}" ]]; then
    signing_identity="$CODE_SIGN_IDENTITY"
elif [[ -f "$identity_file" ]]; then
    signing_identity="$(cat "$identity_file")"
else
    echo '缺少固定签名身份。请执行 bash setup-local-signing.sh，或设置 CODE_SIGN_IDENTITY。' >&2
    exit 1
fi

# Sign the complete bundle after installing its executable and Info.plist.
# Use the same certificate on every release to preserve the macOS TCC identity.
if [[ "${RELEASE_SIGNING:-0}" == "1" ]]; then
    : "${APPLE_TEAM_ID:?Missing APPLE_TEAM_ID}"
    /usr/bin/codesign --force --sign "$signing_identity" --options runtime --timestamp "$app_bundle"
    metadata="$(/usr/bin/codesign -dv --verbose=4 "$app_bundle" 2>&1)"
    [[ "$metadata" == *"Authority=Developer ID Application:"* && "$metadata" == *"runtime"* && "$metadata" == *"Timestamp="* ]] && printf '%s\n' "$metadata" | /usr/bin/grep -Fxq "TeamIdentifier=$APPLE_TEAM_ID" || { echo 'Invalid distribution signature or Team ID' >&2; exit 1; }
    printf '%s\n' "$metadata" | /usr/bin/grep -Fxq 'Identifier=com.local.ai-quota-hover' || { echo 'Unexpected bundle identifier' >&2; exit 1; }
else
    /usr/bin/codesign --force --sign "$signing_identity" "$app_bundle"
fi
/usr/bin/codesign --verify --deep --strict "$app_bundle"
if [[ "$signing_identity" == "-" ]]; then
    echo '本地临时签名完成。重新编译后，辅助功能授权可能失效；跨版本保留授权需设置固定的 CODE_SIGN_IDENTITY。' >&2
fi
