#!/usr/bin/env bash
# 在 macOS（装好 Xcode 15 以上）上构建未签名的 Orbit.ipa。
# 产物：dist/Orbit-unsigned.ipa，可用 Sideloadly、AltStore 或自己的证书重签后安装。
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-Release}"
OUT="dist"
# 版本号：CI 里用 GitHub 的运行编号自动递增，本地默认用时间戳，保证每次都不一样
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
BASE_VERSION="${BASE_VERSION:-0.2}"
VERSION="${VERSION:-$BASE_VERSION.$BUILD_NUMBER}"
IPA_NAME="Orbit-${VERSION}-unsigned.ipa"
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
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  build

APP="$DERIVED/Build/Products/${CONFIG}-iphoneos/Orbit.app"
[[ -d "$APP" ]] || { echo "没找到 $APP，构建可能失败了" >&2; exit 1; }

mkdir -p "$OUT/Payload"
cp -R "$APP" "$OUT/Payload/"
( cd "$OUT" && rm -f Orbit-*-unsigned.ipa && zip -qry "$IPA_NAME" Payload && rm -rf Payload )
shasum -a 256 "$OUT/$IPA_NAME"
echo "完成：${OUT}/${IPA_NAME}（版本 ${VERSION}，构建号 ${BUILD_NUMBER}）"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  { echo "version=${VERSION}"; echo "ipa=${OUT}/${IPA_NAME}"; } >> "$GITHUB_OUTPUT"
fi
