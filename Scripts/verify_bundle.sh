#!/bin/bash
# Derlenmiş Descarcator.app paketinin içeriğini denetler: evrensel uygulama ve üç motor, motorların yalnızca macOS
# sistem kütüphanelerine bağlı olması ve çalışması, lisans ve kaynak dosyaları, dil dosyaları ve imza.
#
# Kullanım: verify_bundle.sh [Descarcator.app]   (varsayılan: build/Descarcator.app)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/Descarcator.app}"
FAILURES=0

fail() { echo "✘ $1" >&2; FAILURES=$((FAILURES + 1)); }
check_file() { [ -f "$1" ] || fail "Eksik: ${1#"$APP/"}"; }
universal() {
  local archs
  archs="$(lipo -archs "$1" 2>/dev/null)"
  [[ "$archs" == *arm64* && "$archs" == *x86_64* ]] || fail "Evrensel değil ($archs): ${1#"$APP/"}"
}

[ -d "$APP" ] || { echo "✘ Paket bulunamadı: $APP" >&2; exit 1; }

for binary in Descarcator aria2c transmission-daemon transmission-create rclone; do
  if [ -x "$APP/Contents/MacOS/$binary" ]; then universal "$APP/Contents/MacOS/$binary"; else fail "Eksik ya da çalıştırılamaz: Contents/MacOS/$binary"; fi
done
for binary in aria2c transmission-daemon transmission-create rclone; do
  [ -x "$APP/Contents/MacOS/$binary" ] || continue
  while IFS= read -r dep; do
    [[ "$dep" == /usr/lib/* || "$dep" == /System/Library/Frameworks/* ]] || fail "$binary sistem dışı bir kütüphaneye bağlı: $dep"
  done < <(otool -L -arch all "$APP/Contents/MacOS/$binary" | awk '$0 !~ /:$/ && $1 ~ /^\// { print $1 }' | sort -u)
done
# Çıktılar bir kez okunur (pipefail altında "| grep -q" SIGPIPE ile başarısız sayılabilir).
ARIA2_VERSION="$(LC_ALL=C "$APP/Contents/MacOS/aria2c" --version 2>/dev/null | head -1)"
[[ "$ARIA2_VERSION" == "aria2 version "* ]] || fail "Paketteki aria2c çalışmıyor"
TRANSMISSION_VERSION="$(LC_ALL=C "$APP/Contents/MacOS/transmission-daemon" --version 2>&1 | head -1)"
[[ "$TRANSMISSION_VERSION" == "transmission-daemon "* ]] || fail "Paketteki transmission-daemon çalışmıyor"
CREATE_VERSION="$(LC_ALL=C "$APP/Contents/MacOS/transmission-create" --version 2>&1 | head -1)"
[[ "$CREATE_VERSION" == "transmission-create "* ]] || fail "Paketteki transmission-create çalışmıyor"
RCLONE_VERSION="$("$APP/Contents/MacOS/rclone" version 2>/dev/null | head -1)"
[[ "$RCLONE_VERSION" == "rclone v"* ]] || fail "Paketteki rclone çalışmıyor"
echo "▸ Motorlar: $ARIA2_VERSION · $TRANSMISSION_VERSION · $CREATE_VERSION · $RCLONE_VERSION"

for file in AppIcon.icns Descarcator-License.txt Third-Party-Notices.txt aria2-License.txt transmission-License.txt rclone-License.txt \
  aria2-SOURCE.txt transmission-SOURCE.txt rclone-SOURCE.txt; do
  check_file "$APP/Contents/Resources/$file"
done
for LPROJ in "$ROOT/Resources/"*.lproj; do
  for FILE in "$LPROJ"/*.strings; do
    check_file "$APP/Contents/Resources/$(basename "$LPROJ")/$(basename "$FILE")"
  done
done
grep -q "GNU GENERAL PUBLIC LICENSE" "$APP/Contents/Resources/Descarcator-License.txt" 2>/dev/null || fail "Descarcator lisansı GPL metni değil"
grep -q "GNU GENERAL PUBLIC LICENSE" "$APP/Contents/Resources/aria2-License.txt" 2>/dev/null || fail "aria2 lisansı GPL metni değil"
grep -q "GNU GENERAL PUBLIC LICENSE" "$APP/Contents/Resources/transmission-License.txt" 2>/dev/null || fail "Transmission lisansında GPL metni yok"
THIRD_PARTY=("$ROOT/Vendor/transmission/licenses/third-party/"*.txt)
[ -f "${THIRD_PARTY[0]}" ] || fail "Vendor/transmission/licenses/third-party boş"
for license in "${THIRD_PARTY[@]}"; do
  [ -f "$license" ] || continue
  grep -qF "==================== third-party/$(basename "$license" .txt) ====" "$APP/Contents/Resources/transmission-License.txt" 2>/dev/null \
    || fail "Transmission lisansında üçüncü taraf lisansı yok: $(basename "$license" .txt)"
done
grep -q "Permission is hereby granted" "$APP/Contents/Resources/rclone-License.txt" 2>/dev/null || fail "rclone lisansı MIT metni değil"
/usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes:0:CFBundleURLSchemes:0" "$APP/Contents/Info.plist" 2>/dev/null | grep -qx magnet \
  || fail "Info.plist magnet şemasını bildirmiyor"

codesign --verify --deep --strict "$APP" 2>/dev/null || fail "İmza doğrulanamadı"

if [ "$FAILURES" -gt 0 ]; then
  echo "✘ Paket denetimi başarısız: $FAILURES sorun." >&2
  exit 1
fi
echo "✓ Paket denetimi geçti: $APP"
