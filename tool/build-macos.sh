#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  printf '%s\n' '缺少完整 Xcode。请安装 Xcode 并完成首次启动，命令行工具包不能替代完整 Xcode。' >&2
  exit 1
fi
flutter pub get
flutter analyze
flutter test --reporter expanded
flutter build macos --release
app='build/macos/Build/Products/Release/NeighborSend.app'
test -d "$app"
# Refresh signatures after incremental Flutter asset changes.
codesign --force --sign - "$app/Contents/Frameworks/App.framework"
codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
mkdir -p dist
ditto -c -k --sequesterRsrc --keepParent "$app" dist/neighbor-send-macos.zip
printf '%s\n' '已生成 dist/neighbor-send-macos.zip；这是本地实训构建，未进行 Developer ID 公证。'
