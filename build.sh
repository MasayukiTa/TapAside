#!/bin/zsh
# TapAside.app を手元用にビルドする。使い方: ./build.sh
# Local build: ./build.sh
set -e
cd "$(dirname "$0")"
BUNDLE_ID=${BUNDLE_ID:-io.github.masayukita.tapaside}
# 任意: .signing/local.sh があれば読み込む (BUNDLE_ID の上書きや、自分の証明書での署名 local_sign)
[[ -f .signing/local.sh ]] && source .signing/local.sh
APP=TapAside.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/TapAside" main.swift
# アイコン
mkdir -p "$APP/Contents/Resources"
TMP=$(mktemp -d)
swift make_icon.swift "$TMP/icon.png"
mkdir "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$TMP"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>TapAside</string>
  <key>CFBundleExecutable</key><string>TapAside</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ja</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# 署名: local_sign があれば (毎回同じ証明書なので、作り直してもアクセシビリティの許可が外れない)、
# 無ければその場限りの署名 (作り直すたびに許可をやり直す必要がある)
if typeset -f local_sign >/dev/null; then
  local_sign "$APP"
else
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
fi
echo "built: $(pwd)/$APP"
