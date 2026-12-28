#!/usr/bin/env bash
# v1.0.1-b：发布产物 GPG 签名（deb `_gpgorigin` / rpm `--addsign`）+ 校验，就地签名。
#
# 环境：
#   LINUX_GPG_KEY_ID        签名密钥 ID / 指纹（必填）
#   LINUX_GPG_PRIVATE_KEY   ASCII-armored 私钥（提供则导入临时 GNUPGHOME；本地可复用现有 keyring）
#
# 用法：bash scripts/linux/sign-release-packages.sh <dist 目录>
# 覆盖范围：x64 deb 与 rpm（与 sign-packages.sh 能力一致）；AppImage / squashfs / arm64 不在本脚本范围。
set -eu
DIST="${1:?dist dir required}"
KEY="${LINUX_GPG_KEY_ID:-}"
[ -n "$KEY" ] || { echo "set LINUX_GPG_KEY_ID" >&2; exit 2; }

TMP="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP"
  if [ -n "${GNUPGHOME_OWNED:-}" ] && [ -n "${GNUPGHOME:-}" ]; then
    rm -rf "$GNUPGHOME"
  fi
}
trap cleanup EXIT

if [ -n "${LINUX_GPG_PRIVATE_KEY:-}" ] && [ -z "${GNUPGHOME_OWNED:-}" ]; then
  # 私钥经 env 注入：隔离到临时 keyring，不污染 runner 默认目录
  GNUPGHOME="$TMP/gnupg"
  export GNUPGHOME
  GNUPGHOME_OWNED=1
  mkdir -p "$GNUPGHOME"
  chmod 700 "$GNUPGHOME"
  printf '%s\n' "$LINUX_GPG_PRIVATE_KEY" | gpg --batch --import >/dev/null 2>&1
fi
export ZILT_GPG_KEY_ID="$KEY"

shopt -s nullglob
debs=("$DIST"/*_amd64.deb)
rpms=("$DIST"/*.rpm)
[ "${#debs[@]}" -gt 0 ] || { echo "no *_amd64.deb found in $DIST" >&2; exit 3; }
[ "${#rpms[@]}" -gt 0 ] || { echo "no *.rpm found in $DIST" >&2; exit 3; }

for f in "${debs[@]}"; do bash "$(dirname "$0")/sign-packages.sh" sign-deb "$f"; done
for f in "${rpms[@]}"; do bash "$(dirname "$0")/sign-packages.sh" sign-rpm "$f"; done

# 校验：deb 用 gpg --verify；rpm 在独立 rpmdb 导入公钥后 rpm -K
gpg --armor --export "$KEY" > "$TMP/pub.asc"
rpm --dbpath "$TMP/rpmdb" --initdb >/dev/null 2>&1
rpm --dbpath "$TMP/rpmdb" --import "$TMP/pub.asc" >/dev/null 2>&1
for f in "${debs[@]}"; do bash "$(dirname "$0")/sign-packages.sh" verify-deb "$f" >/dev/null; done
for f in "${rpms[@]}"; do
  if ! rpm --dbpath "$TMP/rpmdb" -K "$f" >"$TMP/rpmk.log" 2>&1 || ! grep -q 'signatures OK' "$TMP/rpmk.log"; then
    echo "rpm verify failed: $f" >&2
    cat "$TMP/rpmk.log" >&2 || true
    exit 1
  fi
done
echo "RELEASE_SIGN_OK debs=${#debs[@]} rpms=${#rpms[@]}"
