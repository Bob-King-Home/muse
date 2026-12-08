#!/bin/bash
# 直播示波器 IPA 一键打包脚本（在 Mac 上运行）
#
# 用法：把工程文件夹传到 Mac，打开终端，cd 到工程目录，执行：
#   chmod +x build-ipa.sh && ./build-ipa.sh
#
# 生成的是「未签名 IPA」，用 SideStore / AltStore / 爱思助手安装即可
# （和装 SpeedIsland、Erosion 的流程一样，用你的免费 Apple ID 签）。
#
# 注意：工程没有 scheme 文件，所以不用 -scheme，改用 -target + CONFIGURATION_BUILD_DIR。
set -e
cd "$(dirname "$0")"

PROJECT="LiveScopes.xcodeproj"
TARGET="LiveScopes"
BUILD_DIR="$PWD/build"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "没找到 Xcode。请先在 App Store 安装 Xcode（免费），再运行此脚本。"
  exit 1
fi

echo "正在编译（未签名）…"
xcodebuild -project "$PROJECT" \
  -target "$TARGET" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CONFIGURATION_BUILD_DIR="$BUILD_DIR/Release-iphoneos" \
  CODE_SIGNING_ALLOWED=NO

APP_PATH="$BUILD_DIR/Release-iphoneos/LiveScopes.app"
if [ ! -d "$APP_PATH" ]; then
  echo "编译失败：没找到 $APP_PATH"
  exit 1
fi

echo "正在打包 IPA…"
rm -rf "$BUILD_DIR/Payload" "$BUILD_DIR/LiveScopes-unsigned.ipa"
mkdir -p "$BUILD_DIR/Payload"
cp -R "$APP_PATH" "$BUILD_DIR/Payload/"
cd "$BUILD_DIR"
zip -r -q LiveScopes-unsigned.ipa Payload
rm -rf Payload

echo ""
echo "IPA 已生成：$BUILD_DIR/LiveScopes-unsigned.ipa"
echo "用 SideStore / AltStore / 爱思助手安装这个文件即可。"
