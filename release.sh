#!/bin/zsh
# 配布用のビルド: Intel / Apple シリコン両対応の .zip と .dmg を dist/ に作る。
# Release build: universal binary, .zip and .dmg in dist/.
#
# DEV_ID を指定しないとき (Apple Developer 未登録): その場限りの署名で作る。公証なし。
#   Without DEV_ID: ad-hoc signed, not notarized (users open it via right-click > Open).
#     ./release.sh
#
# DEV_ID を指定したとき: Developer ID 署名 + Apple の公証。
# 先に1回だけ (One-time setup):
#   1. Apple Developer Program に登録し、Xcode か developer.apple.com で
#      「Developer ID Application」証明書を作ってキーチェーンに入れる
#   2. 公証用の資格情報を保存する (Apple ID とアプリ用パスワードはあなたが入力):
#        xcrun notarytool store-credentials tapaside-notary --apple-id <Apple ID> --team-id <TEAMID>
#
# 使い方 (Usage, signed):
#   DEV_ID="Developer ID Application: Your Name (TEAMID)" \
#   BUNDLE_ID="com.example.tapaside" NOTARY_PROFILE="tapaside-notary" ./release.sh
#   任意 (optional): APP_NAME=TapAside VERSION=1.0.0 BUILD=1 BUNDLE_ID=...
set -e
cd "$(dirname "$0")"

APP_NAME=${APP_NAME:-TapAside}
VERSION=${VERSION:-1.0.0}
BUILD=${BUILD:-1}
BUNDLE_ID=${BUNDLE_ID:-io.github.masayukita.tapaside}
if [[ -n "$DEV_ID" ]]; then
  : ${NOTARY_PROFILE:?"NOTARY_PROFILE (notarytool store-credentials で保存した名前) を指定してください"}
fi
if [[ "$BUNDLE_ID" == local.* ]]; then echo "BUNDLE_ID に local. は使えません (配布用の逆ドメイン名にする)"; exit 1; fi

OUT=dist
APP="$OUT/$APP_NAME.app"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# 1. Intel と Apple シリコンの両方で動く実行ファイル
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos14.0 -o "$OUT/$APP_NAME-$arch" main.swift
done
lipo -create "$OUT/$APP_NAME-arm64" "$OUT/$APP_NAME-x86_64" -output "$APP/Contents/MacOS/$APP_NAME"
rm "$OUT/$APP_NAME-arm64" "$OUT/$APP_NAME-x86_64"

# 2. アイコン
TMP=$(mktemp -d)
swift make_icon.swift "$TMP/icon.png"
mkdir "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$TMP"

# 3. Info.plist
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ja</string></array>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

# 4. 署名
if [[ -n "$DEV_ID" ]]; then
  # Hardened Runtime + タイムスタンプ: 公証に必要
  codesign --force --options runtime --timestamp --sign "$DEV_ID" "$APP"
else
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"

# 5. 公証してアプリに結果を貼り付ける (DEV_ID があるときだけ)
if [[ -n "$DEV_ID" ]]; then
  ditto -c -k --keepParent "$APP" "$OUT/$APP_NAME.zip"
  xcrun notarytool submit "$OUT/$APP_NAME.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm "$OUT/$APP_NAME.zip"
fi
ditto -c -k --keepParent "$APP" "$OUT/$APP_NAME-$VERSION.zip"

# 6. 配布用の dmg (アプリと「アプリケーション」フォルダへのリンク)
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG="$OUT/$APP_NAME-$VERSION.dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
if [[ -n "$DEV_ID" ]]; then
  codesign --force --timestamp --sign "$DEV_ID" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG" || true
fi
(cd "$OUT" && shasum -a 256 "$APP_NAME-$VERSION.zip" "$APP_NAME-$VERSION.dmg" > SHA256SUMS.txt)
echo "done: $OUT/$APP_NAME-$VERSION.zip $DMG"
