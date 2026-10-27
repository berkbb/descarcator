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
# Belge simgeleri: her belge türü bir simge dosyası adlandırır, dosya pakette gerçek bir .icns'tir ve 1024 piksellik
# (512@2x) görüntüyü içerir; BitTorrent ve Metalink ayrı simgeler kullanır.
DOCUMENT_ICONS=()
for ((index = 0; ; index++)); do
  /usr/libexec/PlistBuddy -c "Print :CFBundleDocumentTypes:$index" "$APP/Contents/Info.plist" >/dev/null 2>&1 || break
  icon="$(/usr/libexec/PlistBuddy -c "Print :CFBundleDocumentTypes:$index:CFBundleTypeIconFile" "$APP/Contents/Info.plist" 2>/dev/null)"
  type_name="$(/usr/libexec/PlistBuddy -c "Print :CFBundleDocumentTypes:$index:CFBundleTypeName" "$APP/Contents/Info.plist" 2>/dev/null)"
  if [ -z "$icon" ]; then fail "Belge türünün simgesi yok (CFBundleTypeIconFile): $type_name"; continue; fi
  DOCUMENT_ICONS+=("$icon")
  ICNS="$APP/Contents/Resources/${icon%.icns}.icns"
  if [ ! -f "$ICNS" ]; then fail "Eksik: Contents/Resources/${icon%.icns}.icns ($type_name)"; continue; fi
  [ "$(head -c 4 "$ICNS")" = icns ] || fail "Belge simgesi .icns değil: ${icon%.icns}.icns"
  ICON_WORK="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-icon.XXXXXX")"
  ICONSET="$ICON_WORK/${icon%.icns}.iconset"
  if iconutil -c iconset "$ICNS" -o "$ICONSET" >/dev/null 2>&1; then
    for variant in 16x16 32x32 128x128 256x256 512x512 512x512@2x; do
      [ -f "$ICONSET/icon_$variant.png" ] || fail "${icon%.icns}.icns $variant görüntüsünü içermiyor"
    done
  else
    fail "Belge simgesi okunamadı: ${icon%.icns}.icns"
  fi
  rm -rf "$ICON_WORK"
done
[ "$(printf '%s\n' "${DOCUMENT_ICONS[@]}" | sort -u | tr '\n' ' ')" = "metalink torrent " ] \
  || fail "Belge türleri torrent ve metalink simgelerini kullanmıyor (${DOCUMENT_ICONS[*]})"
/usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes:0:CFBundleURLSchemes:0" "$APP/Contents/Info.plist" 2>/dev/null | grep -qx magnet \
  || fail "Info.plist magnet şemasını bildirmiyor"

# Kestirmeler ve Siri (madde 6): üst veri üç eylemi ve kestirme sağlayıcısını listeler, adları ikilideki türlerdir; her
# başlık ve parametre adı her dilin Localizable.strings'inde, her Siri cümlesi her dilin AppShortcuts.strings'inde
# (aynı anahtarlarla ve uygulama adıyla) bulunur.
ACTIONS="$APP/Contents/Resources/Metadata.appintents/extract.actionsdata"
meta() { plutil -extract "$1" raw -o - "$ACTIONS" 2>/dev/null; }
strings_keys() { plutil -convert xml1 -o - "$1" 2>/dev/null | sed -n 's:.*<key>\(.*\)</key>.*:\1:p' | sort; }
LPROJS=()
for LPROJ in "$ROOT/Resources/"*.lproj; do LPROJS+=("$(basename "$LPROJ")"); done
if [ ! -f "$ACTIONS" ]; then
  fail "Eksik: Contents/Resources/Metadata.appintents/extract.actionsdata (Kestirmeler eylemleri bulamaz)"
else
  check_file "$APP/Contents/Resources/Metadata.appintents/version.json"
  check_file "$APP/Contents/Resources/Metadata.appintents/root.ssu.yaml"
  LOCALIZED_KEYS=()
  # Çıktılar bir kez okunur ("| grep -q" pipefail altında SIGPIPE ile başarısız sayılabilir).
  SYMBOLS_ARM64="$(nm -arch arm64 "$APP/Contents/MacOS/Descarcator" 2>/dev/null)"
  SYMBOLS_X86_64="$(nm -arch x86_64 "$APP/Contents/MacOS/Descarcator" 2>/dev/null)"
  for intent in AddLinkIntent PauseAllIntent ResumeAllIntent; do
    mangled="$(meta "actions.$intent.mangledTypeName")"
    [[ "$mangled" == 11Descarcator* ]] || { fail "Üst veride eylem yok ya da modülü yanlış: $intent"; continue; }
    grep -qF " _\$s${mangled}Mn" <<< "$SYMBOLS_ARM64" || fail "Üst verideki tür ikilide yok (arm64): $mangled"
    grep -qF " _\$s${mangled}Mn" <<< "$SYMBOLS_X86_64" || fail "Üst verideki tür ikilide yok (x86_64): $mangled"
    LOCALIZED_KEYS+=("$(meta "actions.$intent.title.key")" "$(meta "actions.$intent.descriptionMetadata.descriptionText.key")")
    count="$(meta "actions.$intent.parameters")"
    for ((index = 0; index < ${count:-0}; index++)); do LOCALIZED_KEYS+=("$(meta "actions.$intent.parameters.$index.title.key")"); done
  done
  [ "$(meta "actions.AddLinkIntent.supportedModes")" = 2 ] || fail "Bağlantı Ekle uygulamayı öne getirmiyor (supportedModes)"
  [ "$(meta "actions.PauseAllIntent.supportedModes")" = 1 ] || fail "Tümünü Duraklat arka planda çalışmıyor (supportedModes)"
  [ "$(meta "actions.ResumeAllIntent.supportedModes")" = 1 ] || fail "Tümünü Sürdür arka planda çalışmıyor (supportedModes)"
  [[ "$(meta autoShortcutProviderMangledName)" == 11Descarcator* ]] || fail "Üst veride kestirme sağlayıcısı yok"
  SHORTCUTS="$(meta autoShortcuts)"
  [ "${SHORTCUTS:-0}" = 3 ] || fail "Üst veride 3 kestirme yok (${SHORTCUTS:-0})"
  PHRASES=()
  for ((index = 0; index < ${SHORTCUTS:-0}; index++)); do
    LOCALIZED_KEYS+=("$(meta "autoShortcuts.$index.shortTitle.key")")
    phrases="$(meta "autoShortcuts.$index.phraseTemplates")"
    for ((phrase = 0; phrase < ${phrases:-0}; phrase++)); do PHRASES+=("$(meta "autoShortcuts.$index.phraseTemplates.$phrase.key")"); done
  done
  EXPECTED_PHRASES="$(strings_keys "$APP/Contents/Resources/en.lproj/AppShortcuts.strings")"
  [ "$(printf '%s\n' "${PHRASES[@]}" | sort)" = "$EXPECTED_PHRASES" ] || fail "Kodun Siri cümleleri en.lproj/AppShortcuts.strings ile aynı değil"
  for lproj in "${LPROJS[@]}"; do
    SHORTCUT_STRINGS="$APP/Contents/Resources/$lproj/AppShortcuts.strings"
    [ "$(strings_keys "$SHORTCUT_STRINGS")" = "$EXPECTED_PHRASES" ] || fail "$lproj/AppShortcuts.strings anahtarları öbür dillerle aynı değil"
    [ "$(plutil -convert xml1 -o - "$SHORTCUT_STRINGS" 2>/dev/null | grep -c '<string>.*\${applicationName}.*</string>')" = "${#PHRASES[@]}" ] \
      || fail "$lproj/AppShortcuts.strings: her cümle \${applicationName} içermeli"
    [ -d "$APP/Contents/Resources/$lproj/nlu.appintents" ] || fail "Eksik: Contents/Resources/$lproj/nlu.appintents (Siri cümle verisi)"
    TABLE_KEYS="$(strings_keys "$APP/Contents/Resources/$lproj/Localizable.strings")"
    for key in "${LOCALIZED_KEYS[@]}"; do
      grep -qxF "$key" <<< "$TABLE_KEYS" || fail "$lproj/Localizable.strings kestirme anahtarını içermiyor: '$key'"
    done
  done
fi

# Finder hizmeti "Descarcator ile İndir" (madde 6): yalnızca BitTorrent belgeleri, menü adı her dilde çevrilmiş.
[ "$(/usr/libexec/PlistBuddy -c "Print :NSServices:0:NSMessage" "$APP/Contents/Info.plist" 2>/dev/null)" = downloadTorrentFiles ] \
  || fail "Info.plist Finder hizmetini (NSServices downloadTorrentFiles) bildirmiyor"
[ "$(/usr/libexec/PlistBuddy -c "Print :NSServices:0:NSSendFileTypes" "$APP/Contents/Info.plist" 2>/dev/null | sed -n 's/^ *//p' | grep -v '[{}]')" = org.bittorrent.torrent ] \
  || fail "Finder hizmeti yalnızca org.bittorrent.torrent dosyalarını almalı"
/usr/libexec/PlistBuddy -c "Print :UTImportedTypeDeclarations:0:UTTypeIdentifier" "$APP/Contents/Info.plist" 2>/dev/null | grep -qx org.bittorrent.torrent \
  || fail "Info.plist org.bittorrent.torrent türünü bildirmiyor"
SERVICE_TITLE="$(/usr/libexec/PlistBuddy -c "Print :NSServices:0:NSMenuItem:default" "$APP/Contents/Info.plist" 2>/dev/null)"
for lproj in "${LPROJS[@]}"; do
  [ "$(strings_keys "$APP/Contents/Resources/$lproj/ServicesMenu.strings")" = "$SERVICE_TITLE" ] \
    || fail "$lproj/ServicesMenu.strings hizmetin adını ('$SERVICE_TITLE') çevirmiyor"
done

codesign --verify --deep --strict "$APP" 2>/dev/null || fail "İmza doğrulanamadı"

if [ "$FAILURES" -gt 0 ]; then
  echo "✘ Paket denetimi başarısız: $FAILURES sorun." >&2
  exit 1
fi
echo "✓ Paket denetimi geçti: $APP"
