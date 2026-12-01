#!/usr/bin/env bash
set -euo pipefail
binary="${1:?Missing executable}"
version="${2:?Missing version}"
output="${3:?Missing output directory}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || { echo 'Invalid version' >&2; exit 1; }
[[ -f "$binary" ]] || exit 1
app="$output/AIQuotaHover.app"
[[ ! -e "$app" ]] || { echo 'Use a fresh output directory' >&2; exit 1; }
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$binary" "$app/Contents/MacOS/AIQuotaHover"
python3 - "$app/Contents/Info.plist" "$version" "${BUILD_NUMBER:-1}" <<'PY'
import plistlib,re,sys
path,version,build=sys.argv[1:]
if not build.isdigit(): raise SystemExit('BUILD_NUMBER must be numeric')
info=dict(CFBundleDisplayName='AIQuotaHover',CFBundleExecutable='AIQuotaHover',
          CFBundleIdentifier='com.local.ai-quota-hover',CFBundleName='AIQuotaHover',
          CFBundlePackageType='APPL',CFBundleShortVersionString=re.match(r'\d+\.\d+\.\d+',version)[0],
          CFBundleVersion=build,LSMinimumSystemVersion='14.0',LSUIElement=True,NSHighResolutionCapable=True)
with open(path,'wb') as f: plistlib.dump(info,f)
PY
bash "$(dirname "$0")/sign-app.sh" "$app"
ditto -c -k --keepParent "$app" "$output/AIQuotaHover-v$version-macOS.zip"
