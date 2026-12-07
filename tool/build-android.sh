#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter pub get
flutter analyze
flutter test --reporter expanded
flutter build apk --release
mkdir -p dist
cp build/app/outputs/flutter-apk/app-release.apk dist/neighbor-send-android.apk
printf '%s\n' '已生成 dist/neighbor-send-android.apk（实训用调试密钥签名）。'
