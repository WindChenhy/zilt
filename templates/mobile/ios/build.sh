#!/usr/bin/env bash
# Zilt iOS 打包脚本（v0.9.0）——不依赖 Xcode 工程，CI 与本地都能跑。
#
#   ./ios/build.sh                # 模拟器（当前机器架构），产物 build/ZiltApp.app
#   ./ios/build.sh simulator x86_64
#   ./ios/build.sh device         # 真机（未签名，需自行 codesign）
#
# 依赖：Zig（仓库内）、macOS + Xcode Command Line Tools（clang / xcrun / simctl）。
set -euo pipefail

MODE="${1:-simulator}"
ARCH="${2:-$(uname -m)}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="ZiltApp"
OUT="$ROOT/build/ios-$MODE-$ARCH"

case "$MODE" in
  simulator)
    SDK="iphonesimulator"
    ZIG_ABI="$([ "$ARCH" = "x86_64" ] && echo x86_64-ios-simulator || echo aarch64-ios-simulator)"
    ZIG_DIR="$ROOT/zig-out/ios/ios-sim-$([ "$ARCH" = "x86_64" ] && echo x64 || echo arm64)"
    CLANG_TARGET="$ARCH-apple-ios15.0-simulator"
    ;;
  device)
    SDK="iphoneos"
    ZIG_ABI="aarch64-ios"
    ZIG_DIR="$ROOT/zig-out/ios/ios-arm64"
    CLANG_TARGET="arm64-apple-ios15.0"
    ;;
  *)
    echo "用法: $0 [simulator|device] [arm64|x86_64]" >&2
    exit 2
    ;;
esac

command -v xcrun >/dev/null 2>&1 || { echo "需要 macOS + Xcode（xcrun 未找到）" >&2; exit 3; }
SDK_PATH="$(xcrun --sdk "$SDK" --show-sdk-path)"

echo "==> zig build mobile-ios-lib (${ZIG_ABI})"
( cd "$ROOT" && zig build mobile-ios-lib )
[ -f "$ZIG_DIR/libzilt.a" ] || { echo "缺少 $ZIG_DIR/libzilt.a" >&2; exit 1; }

echo "==> 编译 launcher (${CLANG_TARGET})"
rm -rf "$OUT"
mkdir -p "$OUT/$APP_NAME.app"
clang -isysroot "$SDK_PATH" -target "$CLANG_TARGET" -fobjc-arc -O2 \
  -o "$OUT/$APP_NAME.app/$APP_NAME" \
  "$ROOT/ios/main.m" \
  "$ZIG_DIR/libzilt.a" \
  -framework UIKit -framework WebKit -framework Foundation \
  -framework CoreFoundation -framework CoreGraphics -framework Security -framework QuartzCore -framework CoreLocation

echo "==> 组装 .app"
cp "$ROOT/ios/Info.plist" "$OUT/$APP_NAME.app/Info.plist"
printf 'APPL????' > "$OUT/$APP_NAME.app/PkgInfo"
# v0.9.4：隐私清单（App Store 2024-05 起要求随包分发）
if [ -f "$ROOT/ios/PrivacyInfo.xcprivacy" ]; then
  cp "$ROOT/ios/PrivacyInfo.xcprivacy" "$OUT/$APP_NAME.app/PrivacyInfo.xcprivacy"
else
  echo "   警告：缺少 ios/PrivacyInfo.xcprivacy（上架会被拒）"
fi
# Info.plist 模板里的 $(EXECUTABLE_NAME)/$(PRODUCT_NAME) 是 Xcode 变量；
# 不走 Xcode 时必须落成字面量，否则 simctl 会报 "missing its bundle executable"（CI 实证）
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable ${APP_NAME}" "$OUT/$APP_NAME.app/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName ${APP_NAME}" "$OUT/$APP_NAME.app/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :CFBundleDevelopmentRegion" "$OUT/$APP_NAME.app/Info.plist" 2>/dev/null || true

if [ "$MODE" = "simulator" ]; then
  # arm64 模拟器要求至少有 ad-hoc 签名（Xcode 也是这么做的）。
  # 注意：不能给 ad-hoc 模拟器签名附加受限 entitlements（application-identifier /
  # keychain-access-groups）——taskgated 会判 Invalid Signature 拒绝启动（CI 实证）；
  # Keychain 在模拟器上是否可用由运行时降级语义兜底。
  codesign --force --sign - --timestamp=none "$OUT/$APP_NAME.app"
  codesign -dv "$OUT/$APP_NAME.app" 2>&1 | head -4 || true
else
  echo "   真机产物未签名：codesign -f -s '<identity>' $OUT/$APP_NAME.app"
  # v0.10.4：Universal Links 的 associated-domains 必须随签名传入 entitlements。
  # 模拟器 ad-hoc 分支刻意不带（受限 entitlements 会被 taskgated 判 Invalid Signature）。
  if [ -f "$ROOT/ios/ZiltApp.entitlements" ]; then
    echo "   Universal Links：签名时加 --entitlements ios/ZiltApp.entitlements"
    echo "   （站点需提供 /.well-known/apple-app-site-association，见该文件内注释）"
  else
    echo "   提示：缺少 ios/ZiltApp.entitlements（Universal Links 不会生效）"
  fi
fi

echo "==> 完成: $OUT/$APP_NAME.app"
