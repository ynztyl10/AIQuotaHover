#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="/Applications/AIQuotaHover.app"
PLIST_HOVER="${HOME}/Library/LaunchAgents/com.local.ai-quota-hover.plist"

cd "${SCRIPT_DIR}"
echo "==> [1/3] 编译纯原生 AIQuotaHover (Release)..."
if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  swift build -c release
fi

echo "==> [2/3] 打包安装 ${APP_DIR}..."
STAGING_DIR="$(mktemp -d /Applications/.AIQuotaHover-install.XXXXXX)"
STAGED_APP="${STAGING_DIR}/AIQuotaHover.app"
mkdir -p "${STAGED_APP}/Contents/MacOS" "${STAGED_APP}/Contents/Resources"

cp "${SCRIPT_DIR}/.build/release/AIQuotaHover" "${STAGED_APP}/Contents/MacOS/AIQuotaHover"
chmod +x "${STAGED_APP}/Contents/MacOS/AIQuotaHover"

cat > "${STAGED_APP}/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>AIQuotaHover</string>
  <key>CFBundleExecutable</key>
  <string>AIQuotaHover</string>
  <key>CFBundleIdentifier</key>
  <string>com.local.ai-quota-hover</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>AIQuotaHover</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

bash "${SCRIPT_DIR}/sign-app.sh" "${STAGED_APP}"
# End only CLI children owned by this app before replacing its process.
# Never kill the user's independent Claude Code sessions.
for app_pid in $(pgrep -x AIQuotaHover || true); do
  for child_pid in $(pgrep -P "$app_pid" || true); do
    child_command="$(ps -p "$child_pid" -o comm= 2>/dev/null || true)"
    if [[ "${child_command##*/}" == "claude" ]]; then
      kill -TERM "$child_pid" 2>/dev/null || true
    fi
  done
done
launchctl bootout "gui/$(id -u)/com.local.ai-quota-hover" 2>/dev/null || true
killall AIQuotaHover 2>/dev/null || true
if [[ -d "${APP_DIR}" ]]; then
  mv "${APP_DIR}" "${STAGING_DIR}/Previous.app"
fi
if ! mv "${STAGED_APP}" "${APP_DIR}"; then
  [[ ! -d "${STAGING_DIR}/Previous.app" ]] || mv "${STAGING_DIR}/Previous.app" "${APP_DIR}"
  exit 1
fi

echo "==> [3/3] 配置开机自启并启动 AIQuotaHover.app..."
mkdir -p "${HOME}/Library/LaunchAgents"
cat > "${PLIST_HOVER}" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.local.ai-quota-hover</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP_DIR}/Contents/MacOS/AIQuotaHover</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/com.local.ai-quota-hover" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "${PLIST_HOVER}"
rm -rf "${STAGING_DIR}"
echo "🎉 安装并启动完成！把鼠标移到顶部电源图标旁的 AIQuotaHover 图标即可体验。"
