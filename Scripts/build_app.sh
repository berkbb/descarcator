#!/bin/bash
# Descarcator.app paketini derler ve hazırlar (varsayılan: evrensel arm64 + x86_64). Üç motor (aria2c,
# transmission-daemon, rclone) Contents/MacOS altına konur; eksik olanı önce derlenir ya da doğrulanarak indirilir.
#
# Ortam değişkenleri:
#   CONFIG        debug | release (varsayılan: release)
#   ARCHS         Derlenecek mimariler (varsayılan: "arm64 x86_64"; yalnızca bu Mac için: ARCHS=native)
#   SIGN_IDENTITY İmza kimliği (varsayılan: "-", ad-hoc). Ör. "Developer ID Application: Ad (TAKIM)";
#                 ad-hoc dışındaki kimliklerde noter onayı için sertleştirilmiş çalışma zamanı ve zaman damgası eklenir.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
APP="$ROOT/build/Descarcator.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [ "$SIGN_IDENTITY" != "-" ]; then SIGN_ARGS+=(--options runtime --timestamp); fi

# Motorlar: depoda olmayan (rclone, GitHub'ın 100 MB sınırını aşar) ya da eksik olan önce hazırlanır.
[ -x "$ROOT/Vendor/aria2/aria2c" ] || "$ROOT/Scripts/build-aria2.sh"
[ -x "$ROOT/Vendor/transmission/transmission-daemon" ] && [ -x "$ROOT/Vendor/transmission/transmission-create" ] \
  || "$ROOT/Scripts/build-transmission.sh"
[ -x "$ROOT/Vendor/rclone/rclone" ] || "$ROOT/Scripts/fetch-rclone.sh"

BUILD_ARGS=(-c "$CONFIG" --package-path "$ROOT")
if [ "$ARCHS" != "native" ]; then
  for arch in $ARCHS; do BUILD_ARGS+=(--arch "$arch"); done
fi

echo "▸ Swift paketi derleniyor ($CONFIG, ${ARCHS})…"
swift build "${BUILD_ARGS[@]}" --product Descarcator
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
  echo "▸ Uygulama simgesi çiziliyor…"
  swift "$ROOT/Scripts/make_icon.swift" "$ROOT/Resources/AppIcon.icns"
fi

echo "▸ Paket hazırlanıyor…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Descarcator" "$APP/Contents/MacOS/Descarcator"
cp "$ROOT/Support/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
cp -R "$ROOT/Resources/"*.lproj "$APP/Contents/Resources/"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/Descarcator-License.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/Third-Party-Notices.txt"

add_engine() {
  local kind="$1" binary="$2"
  echo "▸ Motor ekleniyor: $binary"
  cp "$ROOT/Vendor/$kind/$binary" "$APP/Contents/MacOS/$binary"
  cp "$ROOT/Vendor/$kind/SOURCE.txt" "$APP/Contents/Resources/$kind-SOURCE.txt"
  codesign "${SIGN_ARGS[@]}" "$APP/Contents/MacOS/$binary"
}
add_engine aria2 aria2c
add_engine transmission transmission-daemon
# Torrent Oluştur (madde 5): Transmission'ın aracı, aynı kaynak paketinden ve aynı lisansla.
cp "$ROOT/Vendor/transmission/transmission-create" "$APP/Contents/MacOS/transmission-create"
codesign "${SIGN_ARGS[@]}" "$APP/Contents/MacOS/transmission-create"
add_engine rclone rclone
cp "$ROOT/Vendor/aria2/COPYING" "$APP/Contents/Resources/aria2-License.txt"
cp "$ROOT/Vendor/rclone/COPYING" "$APP/Contents/Resources/rclone-License.txt"
# Transmission'ın COPYING dosyası lisans seçimini anlatır; GPL metinleri, izinli lisanslar ve daemon'a derlenen üçüncü
# taraf kütüphanelerin telif satırlı lisansları arkasına eklenir.
{
  cat "$ROOT/Vendor/transmission/COPYING"
  for license in gpl-2.0.txt gpl-3.0.txt mit.txt bsd-3-clause.txt; do
    if [ -f "$ROOT/Vendor/transmission/licenses/$license" ]; then
      printf '\n\n==================== %s ====================\n\n' "$license"
      cat "$ROOT/Vendor/transmission/licenses/$license"
    fi
  done
  for license in "$ROOT/Vendor/transmission/licenses/third-party/"*.txt; do
    printf '\n\n==================== third-party/%s ====================\n\n' "$(basename "$license" .txt)"
    cat "$license"
  done
} > "$APP/Contents/Resources/transmission-License.txt"

if [ "$SIGN_IDENTITY" = "-" ]; then echo "▸ Ad-hoc imzalanıyor…"; else echo "▸ İmzalanıyor: $SIGN_IDENTITY"; fi
codesign "${SIGN_ARGS[@]}" "$APP"
echo "▸ Mimariler: $(lipo -archs "$APP/Contents/MacOS/Descarcator")"
echo "✓ Hazır: $APP"
