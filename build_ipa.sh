#!/bin/bash
# 在 macOS 里编译出未签名 IPA，供 Windows 端 Sideloadly 签名安装。
# 用法：  chmod +x build_ipa.sh && ./build_ipa.sh

cd "$(dirname "$0")" || exit 1

PROJ="BiliDown.xcodeproj"
TARGET="BiliDown"
BUILD="build"

echo "==> 环境检查"
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "!! 找不到 xcodebuild。请先安装 Xcode，并执行："
  echo "   sudo xcode-select -s /Applications/Xcode.app"
  exit 1
fi
xcodebuild -version | head -2

echo "==> 清理旧产物"
rm -rf "$BUILD" Payload BiliDown.ipa

COMMON_FLAGS=(
  -project "$PROJ"
  -configuration Release
  -sdk iphoneos
  -derivedDataPath "$BUILD"
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  CODE_SIGN_ENTITLEMENTS=""
)

build_scheme() {
  xcodebuild "${COMMON_FLAGS[@]}" \
    -scheme "$TARGET" \
    -destination "generic/platform=iOS" \
    build
}

build_target() {
  xcodebuild "${COMMON_FLAGS[@]}" \
    -target "$TARGET" \
    build
}

echo "==> 开始编译（scheme + generic/platform=iOS）"
if ! build_scheme; then
  echo ""
  echo "!! scheme 方式失败，改用 -target 方式重试"
  if ! build_target; then
    echo ""
    echo "!! 编译失败，请把上面的错误贴出来"
    exit 1
  fi
fi

APP_PATH=$(find "$BUILD/Build/Products/Release-iphoneos" -maxdepth 1 -name "*.app" 2>/dev/null | head -1)

if [ -z "$APP_PATH" ]; then
  echo "!! 编译结束但没找到 .app，检查上面的日志"
  exit 1
fi

echo "==> 产物: $APP_PATH"

echo "==> 打包成 IPA"
mkdir -p Payload
cp -R "$APP_PATH" Payload/
zip -qry BiliDown.ipa Payload
rm -rf Payload

echo ""
echo "完成：$(pwd)/BiliDown.ipa"
echo "把这个文件拷到 Windows，用 Sideloadly 签名安装。"
ls -lh BiliDown.ipa
