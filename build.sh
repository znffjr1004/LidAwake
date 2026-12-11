#!/bin/sh
# 빌드 후 /Applications/LidAwake.app 으로 설치. 아이콘은 make-icon.swift 가 만든 AppIcon.icns 를 담는다.
set -e
D="$(cd "$(dirname "$0")" && pwd)"
APP="$D/LidAwake.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$D/Info.plist" "$APP/Contents/"
[ -f "$D/AppIcon.icns" ] && cp "$D/AppIcon.icns" "$APP/Contents/Resources/"
xcrun swiftc -O -target arm64-apple-macos14.0 "$D/main.swift" -o "$APP/Contents/MacOS/LidAwake"
codesign -fs - "$APP"
rm -rf /Applications/LidAwake.app && ditto "$APP" /Applications/LidAwake.app
echo "installed: /Applications/LidAwake.app"
