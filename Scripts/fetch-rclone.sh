#!/bin/bash
# rclone'un resmî macOS ikililerini (github.com/rclone/rclone sürümleri) indirir, SHA256SUMS ile doğrular, arm64 ve amd64
# ikililerini "lipo" ile tek evrensel ikiliye birleştirip Vendor/rclone/ altına koyar. rclone Go ile yazılmıştır ve
# yalnızca macOS sistem kütüphanelerine bağlıdır; Descarcator onu ayrı süreç olarak ("rclone rcd") çalıştırır.
#
# Kullanım: fetch-rclone.sh [--version v1.75.2] [--dest DIR] [--keep-work]
#   --version SÜRÜM  İndirilecek sürüm (varsayılan: v1.75.2)
#   --dest DIR       Çıktı klasörü (varsayılan: Vendor/rclone)
#   --keep-work      Çalışma klasörünü silme
#
# Varsayılan sürümün zip özetleri betikte sabittir. Başka bir sürümde özetler, aynı sürümün SHA256SUMS dosyasından ve
# GitHub'ın sürüm dosyası özetinden (iki ayrı kaynak) okunur ve ikisinin eşleşmesi şart koşulur.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=engine-common.sh
source "$ROOT/Scripts/engine-common.sh"

REPO="rclone/rclone"
VERSION="v1.75.2"
DEST="$ROOT/Vendor/rclone"
KEEP_WORK=0

while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --dest) DEST="$2"; shift 2 ;;
    --keep-work) KEEP_WORK=1; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Bilinmeyen seçenek: $1" >&2; exit 2 ;;
  esac
done
[[ "$VERSION" == v* ]] || VERSION="v$VERSION"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-rclone.XXXXXX")"
cleanup() { if [ "$KEEP_WORK" = 1 ]; then echo "Çalışma klasörü: $WORK" >&2; else rm -rf "$WORK"; fi; }
trap cleanup EXIT

BASE="https://github.com/$REPO/releases/download/$VERSION"
expected_sha() {
  local arch="$1"
  if [ "$VERSION" = "v1.75.2" ]; then
    case "$arch" in
      arm64) echo "610ab7d48615135dfc60b763858b11a426a0d3d1160c1bb76fb0ae6011b02edd" ;;
      amd64) echo "574e1f31cf1c464e5fb0325cb66fcbdeaf1efa1802bd9b17f13c256fd74b6561" ;;
    esac
    return
  fi
  local name="rclone-$VERSION-osx-$arch.zip" sums github
  sums="$(awk -v n="$name" '$2 == n { print $1 }' "$WORK/SHA256SUMS")"
  github="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/tags/$VERSION" \
    | /usr/bin/python3 -I -c 'import json,sys; n=sys.argv[1]; d=json.load(sys.stdin); print(next((a.get("digest") or "" for a in d["assets"] if a["name"]==n), "").removeprefix("sha256:"))' "$name")"
  [ -n "$sums" ] && [ "$sums" = "$github" ] || fail "$name özetleri uyuşmuyor (SHA256SUMS: ${sums:-yok}, GitHub: ${github:-yok})"
  echo "$sums"
}

if [ "$VERSION" != "v1.75.2" ]; then
  log "SHA256SUMS indiriliyor"
  curl -fsSL --proto '=https' -o "$WORK/SHA256SUMS" "$BASE/SHA256SUMS" || fail "SHA256SUMS indirilemedi"
fi

for arch in arm64 amd64; do
  mkdir -p "$WORK/download-$arch" "$WORK/unpacked-$arch"
  zip_name="rclone-$VERSION-osx-$arch.zip"
  download_verified "$BASE/$zip_name" "$WORK/download-$arch/$zip_name" "$(expected_sha "$arch")"
  /usr/bin/ditto -x -k "$WORK/download-$arch/$zip_name" "$WORK/unpacked-$arch" || fail "$zip_name açılamadı"
  binary="$WORK/unpacked-$arch/rclone-$VERSION-osx-$arch/rclone"
  [ -f "$binary" ] || fail "$zip_name içinde rclone yok"
  want="$([ "$arch" = amd64 ] && echo x86_64 || echo arm64)"
  [ "$(lipo -archs "$binary")" = "$want" ] || fail "$zip_name: beklenmeyen mimari $(lipo -archs "$binary")"
done

log "lipo -create"
mkdir -p "$WORK/out"
lipo -create "$WORK/unpacked-arm64/rclone-$VERSION-osx-arm64/rclone" "$WORK/unpacked-amd64/rclone-$VERSION-osx-amd64/rclone" \
  -output "$WORK/out/rclone"
chmod 755 "$WORK/out/rclone"
DEPS="$(check_universal_system_only "$WORK/out/rclone")"
log "Bağımlılıklar: $DEPS"
codesign --force --sign - "$WORK/out/rclone"
codesign --verify --strict "$WORK/out/rclone"

VERSION_LINE="$("$WORK/out/rclone" version 2>/dev/null | head -1)"
[ "$VERSION_LINE" = "rclone $VERSION" ] || fail "Beklenmeyen sürüm: $VERSION_LINE"

# Lisans metni sürümün kendi etiketinden alınır (zip içinde yoktur).
mkdir -p "$WORK/license"
curl -fsSL --proto '=https' -o "$WORK/license/COPYING" "https://raw.githubusercontent.com/$REPO/$VERSION/COPYING" \
  || fail "rclone lisansı indirilemedi"
grep -q "Permission is hereby granted" "$WORK/license/COPYING" || fail "rclone lisansı beklenen MIT metni değil"

install_binary "$WORK/out/rclone" "$DEST" rclone
cp "$WORK/license/COPYING" "$DEST/COPYING"
{
  echo "name=rclone"
  echo "version=$VERSION"
  echo "url=$BASE"
  echo "source=https://github.com/$REPO/tree/$VERSION"
  echo "package_sha256_arm64=$(expected_sha arm64)"
  echo "package_sha256_amd64=$(expected_sha amd64)"
  echo "license=MIT (COPYING)"
  echo "sha256=$(sha256_of "$DEST/rclone")"
  echo "archs=$(lipo -archs "$DEST/rclone")"
  echo "assembly=official release binaries, merged with lipo -create, ad-hoc signed"
  echo "dependencies=$DEPS"
} > "$DEST/SOURCE.txt"

log "Hazır: $DEST/rclone ($VERSION_LINE; $(lipo -archs "$DEST/rclone"))"
echo "STATUS=built"
echo "VERSION=$VERSION"
