#!/usr/bin/env bash
# v0.7.4：MAS（App Store）打包验证——Universal .app + App Sandbox entitlements + pkg。
#
#   bash scripts/macos/bundle-mas.sh
#
# 无证书时生成未签名 pkg（CI/本地结构校验）；提交 App Store 需注入：
#   ZILT_MAS_APP_IDENTITY       Apple Distribution / 3rd Party Mac Developer Application
#   ZILT_MAS_INSTALLER_IDENTITY 3rd Party Mac Developer Installer
set -eu
cd "$(dirname "$0")/../.."

OUT="${ZILT_PACK_OUT:-.zilt-out/macos-mas}"
rm -rf "$OUT"
echo "== MAS pack (out=${OUT})"
ZILT_MAS=1 ZILT_PACK_OUT="$OUT" zig build pack

echo "== Universal（lipo arm64 + x86_64 slice）"
X64_PREFIX=".zilt-out/macos-mas-x64"
zig build -Dtarget=x86_64-macos -p "$X64_PREFIX"
bash "$OUT/universal.sh" "$(pwd)/$X64_PREFIX/bin/zilt-app"

echo "== sandbox entitlements 校验"
plutil -lint "$OUT/mas-entitlements.plist"
grep -q "com.apple.security.app-sandbox" "$OUT/mas-entitlements.plist"

echo "== codesign（sandbox entitlements）+ productbuild"
bash "$OUT/package-mas.sh"

PKG="$OUT/Zilt.pkg"
[ -s "$PKG" ] || {
  echo "::error::MAS pkg 未生成"
  exit 1
}
echo "== pkg 内容（前 20 条）"
pkgutil --payload-files "$PKG" | head -20 || true
echo "MACOS_MAS_PKG=$PKG ($(wc -c < "$PKG") bytes)"
