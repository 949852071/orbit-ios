#!/usr/bin/env bash
# 在 macOS（装好 Xcode 15 以上）上构建未签名的 Orbit.ipa。
# 产物：dist/Orbit-unsigned.ipa，可用 Sideloadly、AltStore 或自己的证书重签后安装。
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-Release}"
OUT="dist"
DERIVED="build/DerivedData"

if [[ "${REGENERATE:-0}" == "1" ]]; then
  # 改动了文件列表时可重新生成工程：需要 `gem install xcodeproj`
  ruby tools/gen_xcodeproj.rb ios
fi

xcodebuild -version
rm -rf "$DERIVED" "$OUT/Payload"
xcodebuild \
  -project ios/Orbit.xcodeproj \
  -scheme Orbit \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="$DERIVED/Build/Products/${CONFIG}-iphoneos/Orbit.app"
[[ -d "$APP" ]] || { echo "没找到 $APP，构建可能失败了" >&2; exit 1; }

mkdir -p "$OUT/Payload"
cp -R "$APP" "$OUT/Payload/"
( cd "$OUT" && rm -f Orbit-unsigned.ipa && zip -qry Orbit-unsigned.ipa Payload && rm -rf Payload )
shasum -a 256 "$OUT/Orbit-unsigned.ipa"
echo "完成：$OUT/Orbit-unsigned.ipa"
