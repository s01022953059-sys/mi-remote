#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="${APP_PATH:-/Applications/MiRemoteHelper.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
cp -f "$ROOT/web/index.html" "$APP/Contents/Resources/web/index.html"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>MiRemoteHelper</string>
    <key>CFBundleIdentifier</key>
    <string>me.ddyy.mi-remote-helper</string>
    <key>CFBundleName</key>
    <string>MiRemoteHelper</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST

swiftc -O "$ROOT/Sources/main.swift" -o "$APP/Contents/MacOS/MiRemoteHelper" \
  -framework Cocoa -framework IOKit -framework ApplicationServices -framework Network -framework CoreAudio

CERT_NAME="MiRemoteHelper Local Sign"
if security find-identity -v -p codesigning "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null | grep -q "$CERT_NAME"; then
  codesign --force --deep --sign "$CERT_NAME" "$APP"
  echo "Built and signed with fixed cert ($CERT_NAME): $APP"
else
  codesign --force --deep --sign - "$APP"
  echo "Built and ad-hoc signed: $APP"
fi
codesign --verify --deep --strict "$APP"
