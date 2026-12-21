#!/bin/bash
# Derlenmiş Descarcator.app paketinin içeriğini denetler: arm64 uygulama ve üç motor, motorların yalnızca macOS
# sistem kütüphanelerine bağlı olması ve çalışması, lisans ve kaynak dosyaları, dil dosyaları, Chrome ve Edge eklentisi,
# Finder Hızlı Bakış eklentisi, Safari eklentisi ve imza.
#
# Kullanım: verify_bundle.sh [Descarcator.app]   (varsayılan: build/Descarcator.app)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/Descarcator.app}"
FAILURES=0

fail() { echo "✘ $1" >&2; FAILURES=$((FAILURES + 1)); }
check_file() { [ -f "$1" ] || fail "Eksik: ${1#"$APP/"}"; }
arm64_only() {
  local archs
  archs="$(lipo -archs "$1" 2>/dev/null)"
  [ "$archs" = "arm64" ] || fail "Yalnızca arm64 değil ($archs): ${1#"$APP/"}"
}

[ -d "$APP" ] || { echo "✘ Paket bulunamadı: $APP" >&2; exit 1; }

for binary in Descarcator aria2c transmission-daemon transmission-create rclone; do
  if [ -x "$APP/Contents/MacOS/$binary" ]; then arm64_only "$APP/Contents/MacOS/$binary"; else fail "Eksik ya da çalıştırılamaz: Contents/MacOS/$binary"; fi
done
for binary in aria2c transmission-daemon transmission-create rclone; do
  [ -x "$APP/Contents/MacOS/$binary" ] || continue
  while IFS= read -r dep; do
    [[ "$dep" == /usr/lib/* || "$dep" == /System/Library/Frameworks/* ]] || fail "$binary sistem dışı bir kütüphaneye bağlı: $dep"
  done < <(otool -L -arch arm64 "$APP/Contents/MacOS/$binary" | awk '$0 !~ /:$/ && $1 ~ /^\// { print $1 }' | sort -u)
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
# Uygulama içi motor güncellemesinin derleme betikleri: depodakilerle aynı ve çalıştırılabilir.
for script in engine-common.sh build-aria2.sh build-transmission.sh; do
  BUNDLED_SCRIPT="$APP/Contents/Resources/EngineBuild/$script"
  check_file "$BUNDLED_SCRIPT"
  cmp -s "$ROOT/Scripts/$script" "$BUNDLED_SCRIPT" || fail "Paketteki EngineBuild/$script depodakiyle aynı değil"
  [ -x "$BUNDLED_SCRIPT" ] || fail "Paketteki EngineBuild/$script çalıştırılabilir değil"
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
# Tarayıcı eklentisinin adresleri (madde 8): descarcator: şeması; uygulama hiçbir zaman http ya da https adreslerini
# üstlenmez (tarayıcıların yerine geçmez).
/usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes:1:CFBundleURLSchemes:0" "$APP/Contents/Info.plist" 2>/dev/null | grep -qx descarcator \
  || fail "Info.plist descarcator şemasını bildirmiyor"
URL_SCHEMES="$(/usr/libexec/PlistBuddy -c "Print :CFBundleURLTypes" "$APP/Contents/Info.plist" 2>/dev/null | sed -n 's/^ *//p' | grep -v '[{}=]' | sort | tr '\n' ' ')"
[ "$URL_SCHEMES" = "descarcator magnet " ] || fail "Info.plist beklenmeyen adres şemaları bildiriyor: $URL_SCHEMES"
# İzin sorularının gerekçeleri (madde 451): macOS Info.plist'teki metni, varsa dilin InfoPlist.strings'indekini gösterir.
for key in NSLocalNetworkUsageDescription NSAppleEventsUsageDescription NSDesktopFolderUsageDescription NSDocumentsFolderUsageDescription \
           NSDownloadsFolderUsageDescription NSRemovableVolumesUsageDescription NSNetworkVolumesUsageDescription; do
  [ -n "$(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist" 2>/dev/null)" ] || fail "Info.plist $key bildirmiyor"
  for LPROJ in "$ROOT/Resources/"*.lproj; do
    lang="$(basename "$LPROJ")"
    [ -n "$(plutil -extract "$key" raw -o - "$APP/Contents/Resources/$lang/InfoPlist.strings" 2>/dev/null)" ] \
      || fail "$lang/InfoPlist.strings $key içermiyor"
  done
done

# Kestirmeler ve Siri (madde 6): üst veri on eylemi (madde 97: Dosyaları Yükle; madde 98: tek aktarım, çift, bağlantı ve
# alternatif hız) ve kestirme sağlayıcısını listeler, adları ikilideki türlerdir; her
# başlık ve parametre adı her dilin Localizable.strings'inde, her Siri cümlesi her dilin AppShortcuts.strings'inde
# (aynı anahtarlarla ve uygulama adıyla) bulunur.
ACTIONS="$APP/Contents/Resources/Metadata.appintents/extract.actionsdata"
meta() { plutil -extract "$1" raw -o - "$ACTIONS" 2>/dev/null; }
strings_keys() { plutil -convert xml1 -o - "$1" 2>/dev/null | sed -n 's:.*<key>\(.*\)</key>.*:\1:p' | sort; }
LPROJS=()
for LPROJ in "$ROOT/Resources/"*.lproj; do LPROJS+=("$(basename "$LPROJ")"); done
# Kestirmeler eylemleri: macOS, Takım Kimliği olmayan (ad-hoc) imzanın eylem bağlantısını reddeder. Böyle bir pakette meta
# veri bulunmamalı (eylemler Kestirmeler'de görünür ama çalışmazdı); Takım Kimliği olan pakette bulunmalıdır.
TEAM_ID="$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
if [ -z "$TEAM_ID" ] || [ "$TEAM_ID" = "not set" ]; then
  [ ! -e "$APP/Contents/Resources/Metadata.appintents" ] || fail "Ad-hoc imzalı pakette Kestirmeler üst verisi var (eylemler görünür ama çalışmaz)"
  for lproj in "${LPROJS[@]}"; do
    [ ! -e "$APP/Contents/Resources/$lproj/nlu.appintents" ] || fail "Ad-hoc imzalı pakette Siri cümle verisi var: $lproj/nlu.appintents"
  done
elif [ ! -f "$ACTIONS" ]; then
  fail "Eksik: Contents/Resources/Metadata.appintents/extract.actionsdata (Kestirmeler eylemleri bulamaz)"
else
  check_file "$APP/Contents/Resources/Metadata.appintents/version.json"
  check_file "$APP/Contents/Resources/Metadata.appintents/root.ssu.yaml"
  LOCALIZED_KEYS=()
  # Çıktılar bir kez okunur ("| grep -q" pipefail altında SIGPIPE ile başarısız sayılabilir).
  SYMBOLS_ARM64="$(nm -arch arm64 "$APP/Contents/MacOS/Descarcator" 2>/dev/null)"
  ITEM98_INTENTS=(PauseTransferIntent ResumeTransferIntent SyncNowIntent MountConnectionIntent UnmountConnectionIntent SetAlternativeSpeedIntent)
  for intent in AddLinkIntent PauseAllIntent ResumeAllIntent UploadFilesIntent "${ITEM98_INTENTS[@]}"; do
    mangled="$(meta "actions.$intent.mangledTypeName")"
    [[ "$mangled" == 11Descarcator* ]] || { fail "Üst veride eylem yok ya da modülü yanlış: $intent"; continue; }
    grep -qF " _\$s${mangled}Mn" <<< "$SYMBOLS_ARM64" || fail "Üst verideki tür ikilide yok (arm64): $mangled"
    LOCALIZED_KEYS+=("$(meta "actions.$intent.title.key")" "$(meta "actions.$intent.descriptionMetadata.descriptionText.key")")
    count="$(meta "actions.$intent.parameters")"
    for ((index = 0; index < ${count:-0}; index++)); do LOCALIZED_KEYS+=("$(meta "actions.$intent.parameters.$index.title.key")"); done
  done
  [ "$(meta "actions.AddLinkIntent.supportedModes")" = 2 ] || fail "Bağlantı Ekle uygulamayı öne getirmiyor (supportedModes)"
  [ "$(meta "actions.PauseAllIntent.supportedModes")" = 1 ] || fail "Tümünü Duraklat arka planda çalışmıyor (supportedModes)"
  [ "$(meta "actions.ResumeAllIntent.supportedModes")" = 1 ] || fail "Tümünü Sürdür arka planda çalışmıyor (supportedModes)"
  [ "$(meta "actions.UploadFilesIntent.supportedModes")" = 2 ] || fail "Dosyaları Yükle uygulamayı öne getirmiyor (supportedModes)"
  [ "$(meta "actions.UploadFilesIntent.parameters")" = 3 ] || fail "Dosyaları Yükle'nin üç parametresi yok"
  # Madde 98: tek öğe eylemleri arka planda çalışır ve birer parametre alır.
  for intent in "${ITEM98_INTENTS[@]}"; do
    [ "$(meta "actions.$intent.supportedModes")" = 1 ] || fail "$intent arka planda çalışmıyor (supportedModes)"
    [ "$(meta "actions.$intent.parameters")" = 1 ] || fail "$intent eyleminin bir parametresi yok"
  done
  [[ "$(meta autoShortcutProviderMangledName)" == 11Descarcator* ]] || fail "Üst veride kestirme sağlayıcısı yok"
  SHORTCUTS="$(meta autoShortcuts)"
  [ "${SHORTCUTS:-0}" = 7 ] || fail "Üst veride 7 kestirme yok (${SHORTCUTS:-0})"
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

# Hizmetler menüsü: Finder hizmeti "Descarcator ile İndir" (madde 6) yalnızca BitTorrent ve (madde 125) Metalink belgelerini, "Bağlantıları
# Descarcator ile İndir" (madde 8) yalnızca metin türlerini alır (dosya türleri ya da public.url değil: Finder'ın dosya
# seçimleri, public.file-url, public.url'ye uyar), "Descarcator ile Yükle" (madde 97) yalnızca dosya ve klasörleri
# (public.item) alır; üç girdinin adı farklı ve her dilde çevrilmiş.
service_value() { /usr/libexec/PlistBuddy -c "Print :NSServices:$1" "$APP/Contents/Info.plist" 2>/dev/null; }
[ "$(service_value 0:NSMessage)" = downloadTorrentFiles ] \
  || fail "Info.plist Finder hizmetini (NSServices downloadTorrentFiles) bildirmiyor"
[ "$(service_value 0:NSSendFileTypes | sed -n 's/^ *//p' | grep -v '[{}]' | tr '\n' ' ')" = "org.bittorrent.torrent org.metalinker.metalink " ] \
  || fail "Finder hizmeti yalnızca org.bittorrent.torrent ve org.metalinker.metalink dosyalarını almalı"
service_value 0:NSSendTypes >/dev/null && fail "Finder hizmeti metin türleri (NSSendTypes) almamalı"
[ "$(service_value 1:NSMessage)" = downloadLinks ] \
  || fail "Info.plist bağlantı hizmetini (NSServices downloadLinks) bildirmiyor"
[ "$(service_value 1:NSSendTypes | sed -n 's/^ *//p' | grep -v '[{}]' | sort | tr '\n' ' ')" = "public.html public.rtf public.utf8-plain-text " ] \
  || fail "Bağlantı hizmeti yalnızca düz metin, RTF ve HTML almalı"
service_value 1:NSSendFileTypes >/dev/null && fail "Bağlantı hizmeti dosya (NSSendFileTypes) almamalı"
[ "$(service_value 2:NSMessage)" = uploadFiles ] \
  || fail "Info.plist yükleme hizmetini (NSServices uploadFiles) bildirmiyor"
[ "$(service_value 2:NSSendFileTypes | sed -n 's/^ *//p' | grep -v '[{}]')" = public.item ] \
  || fail "Yükleme hizmeti yalnızca dosya ve klasörleri (public.item) almalı"
service_value 2:NSSendTypes >/dev/null && fail "Yükleme hizmeti metin türleri (NSSendTypes) almamalı"
service_value 3 >/dev/null && fail "Info.plist üçten çok hizmet bildiriyor"
/usr/libexec/PlistBuddy -c "Print :UTImportedTypeDeclarations:0:UTTypeIdentifier" "$APP/Contents/Info.plist" 2>/dev/null | grep -qx org.bittorrent.torrent \
  || fail "Info.plist org.bittorrent.torrent türünü bildirmiyor"
SERVICE_TITLES="$(printf '%s\n%s\n%s\n' "$(service_value 0:NSMenuItem:default)" "$(service_value 1:NSMenuItem:default)" \
  "$(service_value 2:NSMenuItem:default)" | sort)"
[ "$(sort -u <<< "$SERVICE_TITLES" | grep -c .)" = 3 ] || fail "Üç hizmetin adı aynı ya da boş"
for lproj in "${LPROJS[@]}"; do
  [ "$(strings_keys "$APP/Contents/Resources/$lproj/ServicesMenu.strings")" = "$SERVICE_TITLES" ] \
    || fail "$lproj/ServicesMenu.strings hizmetlerin adlarını ($(tr '\n' ' ' <<< "$SERVICE_TITLES")) çevirmiyor"
done

# Chrome ve Edge eklentisi (madde 8): katı JSON ve Manifest V3; anahtarlar, izinler (contextMenus, madde 141'den beri
# seçimin bağlantıları için activeTab ve scripting; ana makine izni yok) ve arka plan
# betiği tam olarak beklenenler (ana makine izni, içerik betiği, externally_connectable, web'e açık kaynak yok); sürüm
# uygulamanınki; yalnızca eklentinin dosyaları, deponun üretilmiş dil dosyaları ve betiğiyle aynı; üç dil aynı anahtarlarla;
# betikte ağ isteği, eval ya da uzak adres yok; simgeler doğru boyutta PNG.
EXTENSION="$APP/Contents/Resources/BrowserExtension/Chromium"
EXTENSION_SOURCE="$ROOT/BrowserExtension/Chromium"
MANIFEST="$EXTENSION/manifest.json"
manifest_value() { plutil -extract "$1" raw -o - "$MANIFEST" 2>/dev/null; }
top_level_keys() { sed -n 's:^	<key>\(.*\)</key>$:\1:p' | sort | tr '\n' ' '; }
if [ ! -f "$MANIFEST" ]; then
  fail "Eksik: Contents/Resources/BrowserExtension/Chromium/manifest.json (tarayıcı eklentisi)"
else
  STRICT_JSON="$(mktemp "${TMPDIR:-/tmp}/descarcator-json.XXXXXX")"
  cat > "$STRICT_JSON" <<'JXA'
ObjC.import("Foundation");
function run(argv) {
  for (const path of argv) {
    const text = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
    if (!text || text.isNil()) { throw new Error("unreadable: " + path); }
    JSON.parse(text.js);
  }
  return "ok";
}
JXA
  JSON_FILES=("$MANIFEST")
  for lang in en tr ro; do JSON_FILES+=("$EXTENSION/_locales/$lang/messages.json"); done
  osascript -l JavaScript "$STRICT_JSON" "${JSON_FILES[@]}" >/dev/null 2>&1 || fail "Tarayıcı eklentisinin JSON dosyaları katı JSON değil ya da eksik"
  rm -f "$STRICT_JSON"
  [ "$(manifest_value manifest_version)" = 3 ] || fail "Tarayıcı eklentisi Manifest V3 değil"
  [ "$(plutil -convert xml1 -o - "$MANIFEST" 2>/dev/null | top_level_keys)" = "background default_locale description icons manifest_version name permissions version " ] \
    || fail "manifest.json beklenmeyen anahtarlar içeriyor: $(plutil -convert xml1 -o - "$MANIFEST" 2>/dev/null | top_level_keys)"
  [ "$(plutil -extract permissions json -o - "$MANIFEST" 2>/dev/null)" = '["contextMenus","activeTab","scripting"]' ] \
    || fail "Tarayıcı eklentisinin izinleri yalnızca contextMenus, activeTab ve scripting değil"
  [ "$(plutil -extract background xml1 -o - "$MANIFEST" 2>/dev/null | top_level_keys)" = "service_worker " ] \
    && [ "$(manifest_value background.service_worker)" = background.js ] || fail "Tarayıcı eklentisinin arka planı yalnızca background.js değil"
  [ "$(manifest_value default_locale)" = en ] || fail "Tarayıcı eklentisinin varsayılan dili en değil"
  [ "$(manifest_value name)" = __MSG_extensionName__ ] && [ "$(manifest_value description)" = __MSG_extensionDescription__ ] \
    || fail "Tarayıcı eklentisinin adı ve açıklaması dil dosyalarından gelmiyor"
  APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null)"
  [ -n "$APP_VERSION" ] && [ "$(manifest_value version)" = "$APP_VERSION" ] \
    || fail "Tarayıcı eklentisinin sürümü ($(manifest_value version)) uygulamanınki ($APP_VERSION) değil"
  EXTENSION_FILES="$(cd "$EXTENSION" && find . -type f | sed 's:^\./::' | sort | tr '\n' ' ')"
  [ "$EXTENSION_FILES" = "_locales/en/messages.json _locales/ro/messages.json _locales/tr/messages.json background.js icons/icon128.png icons/icon16.png icons/icon32.png icons/icon48.png manifest.json " ] \
    || fail "Tarayıcı eklentisi beklenmeyen dosyalar içeriyor: $EXTENSION_FILES"
  cmp -s "$EXTENSION_SOURCE/background.js" "$EXTENSION/background.js" || fail "Paketteki background.js depodakiyle aynı değil"
  diff -q <(sed 's/"version": "[^"]*"/"version": "X"/' "$EXTENSION_SOURCE/manifest.json") <(sed 's/"version": "[^"]*"/"version": "X"/' "$MANIFEST") >/dev/null \
    || fail "Paketteki manifest.json depodakinden sürümden başka bir yerde ayrılıyor"
  LOCALE_KEYS=""
  for lang in en tr ro; do
    MESSAGES="$EXTENSION/_locales/$lang/messages.json"
    cmp -s "$EXTENSION_SOURCE/_locales/$lang/messages.json" "$MESSAGES" || fail "Paketteki $lang/messages.json depodakiyle aynı değil"
    keys="$(plutil -convert xml1 -o - "$MESSAGES" 2>/dev/null | top_level_keys)"
    [ -n "$keys" ] || fail "Tarayıcı eklentisinin $lang dil dosyası boş"
    if [ -z "$LOCALE_KEYS" ]; then LOCALE_KEYS="$keys"; elif [ "$keys" != "$LOCALE_KEYS" ]; then fail "Tarayıcı eklentisinin $lang dil dosyası öbür dillerle aynı anahtarları taşımıyor"; fi
  done
  for key in extensionName extensionDescription menuDownloadLink; do
    grep -qw "$key" <<< "$LOCALE_KEYS" || fail "Tarayıcı eklentisinin dil dosyalarında $key yok"
  done
  if grep -nE '\b(fetch|XMLHttpRequest|eval|importScripts|WebSocket|EventSource|sendBeacon)\b|new Function|Function\(|import\(' "$EXTENSION/background.js" >&2; then
    fail "Tarayıcı eklentisinin betiği ağ isteği, eval ya da dışarıdan kod içeriyor"
  fi
  if grep -nE "(https?|wss?|ftp)://[^*/\"' ]" "$EXTENSION/background.js" >&2; then fail "Tarayıcı eklentisinin betiğinde uzak bir adres var"; fi
  for size in 16 32 48 128; do
    ICON="$EXTENSION/icons/icon$size.png"
    [ "$(head -c 8 "$ICON" 2>/dev/null | xxd -p)" = 89504e470d0a1a0a ] || { fail "Tarayıcı eklentisinin simgesi PNG değil: icon$size.png"; continue; }
    [ "$(sips -g pixelWidth "$ICON" 2>/dev/null | awk '/pixelWidth/ { print $2 }')" = "$size" ] \
      && [ "$(sips -g pixelHeight "$ICON" 2>/dev/null | awk '/pixelHeight/ { print $2 }')" = "$size" ] \
      || fail "Tarayıcı eklentisinin simgesi $size × $size değil: icon$size.png"
  done
  echo "▸ Tarayıcı eklentisi: Manifest V3, sürüm $(manifest_value version), izinler $(plutil -extract permissions json -o - "$MANIFEST" 2>/dev/null)"
  # Firefox eklentisi: Chromium eklentisinin dosyalarının aynısı, yalnızca manifest.json'ı başka (olay sayfası olarak
  # background.js, Mozilla'nın istediği kimlik ve "veri toplamaz" bildirimi); izinler ve sürüm aynı.
  FIREFOX="$APP/Contents/Resources/BrowserExtension/Firefox"
  FIREFOX_MANIFEST="$FIREFOX/manifest.json"
  firefox_value() { plutil -extract "$1" raw -o - "$FIREFOX_MANIFEST" 2>/dev/null; }
  if [ ! -f "$FIREFOX_MANIFEST" ]; then
    fail "Eksik: Contents/Resources/BrowserExtension/Firefox/manifest.json (Firefox eklentisi)"
  else
    [ "$(cd "$FIREFOX" && find . -type f | sed 's:^\./::' | sort | tr '\n' ' ')" = "$EXTENSION_FILES" ] || fail "Firefox eklentisi beklenmeyen dosyalar içeriyor"
    for file in $EXTENSION_FILES; do
      [ "$file" = manifest.json ] || cmp -s "$EXTENSION/$file" "$FIREFOX/$file" || fail "Firefox eklentisinin $file dosyası Chromium eklentisindekiyle aynı değil"
    done
    diff -q <(sed 's/"version": "[^"]*"/"version": "X"/' "$ROOT/BrowserExtension/Firefox/manifest.json") <(sed 's/"version": "[^"]*"/"version": "X"/' "$FIREFOX_MANIFEST") >/dev/null \
      || fail "Paketteki Firefox manifest.json depodakinden sürümden başka bir yerde ayrılıyor"
    [ "$(firefox_value manifest_version)" = 3 ] && [ "$(firefox_value version)" = "$APP_VERSION" ] || fail "Firefox eklentisi Manifest V3 değil ya da sürümü uygulamanınki değil"
    [ "$(plutil -convert xml1 -o - "$FIREFOX_MANIFEST" 2>/dev/null | top_level_keys)" = "background browser_specific_settings default_locale description icons manifest_version name permissions version " ] \
      || fail "Firefox manifest.json beklenmeyen anahtarlar içeriyor"
    [ "$(plutil -extract permissions json -o - "$FIREFOX_MANIFEST" 2>/dev/null)" = '["contextMenus","activeTab","scripting"]' ] \
      || fail "Firefox eklentisinin izinleri yalnızca contextMenus, activeTab ve scripting değil"
    [ "$(plutil -extract background json -o - "$FIREFOX_MANIFEST" 2>/dev/null)" = '{"scripts":["background.js"]}' ] || fail "Firefox eklentisinin arka planı yalnızca background.js değil"
    [ "$(plutil -extract browser_specific_settings json -o - "$FIREFOX_MANIFEST" 2>/dev/null)" = '{"gecko":{"id":"descarcator-firefox@babadogantech","strict_min_version":"140.0","data_collection_permissions":{"required":["none"]}}}' ] \
      || fail "Firefox eklentisinin kimliği, en düşük sürümü ya da veri toplama bildirimi beklenen değil"
    echo "▸ Firefox eklentisi: Manifest V3, sürüm $(firefox_value version), kimlik $(firefox_value browser_specific_settings.gecko.id)"
  fi
fi

# Finder Hızlı Bakış eklentisi (madde 123): arm64, uygulamayla aynı kimlikle imzalı, yalnızca kum havuzu yetkileri,
# Hızlı Bakış önizleme uzantı noktası, uygulamanın .torrent, .metalink ve .meta4 için bildirdiği türlerin tam listesi, aynı
# sürüm, her dilin tablosu ve kendi adı; motor ya da RPC kodu (DescarcatorCore) içermez, yalnızca sistem kütüphanelerine bağlı.
APPEX="$APP/Contents/PlugIns/DescarcatorQuickLook.appex"
APPEX_PLIST="$APPEX/Contents/Info.plist"
APPEX_BINARY="$APPEX/Contents/MacOS/DescarcatorQuickLook"
appex_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$APPEX_PLIST" 2>/dev/null; }
app_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" 2>/dev/null; }
plist_items() { sed -n 's/^ *//p' | grep -v '[{}]'; }
if [ ! -d "$APPEX" ]; then
  fail "Eksik: Contents/PlugIns/DescarcatorQuickLook.appex (Hızlı Bakış eklentisi)"
else
  if [ -x "$APPEX_BINARY" ]; then arm64_only "$APPEX_BINARY"; else fail "Eksik ya da çalıştırılamaz: Hızlı Bakış eklentisinin ikilisi"; fi
  check_file "$APPEX_PLIST"
  [ "$(appex_value CFBundlePackageType)" = 'XPC!' ] || fail "Hızlı Bakış eklentisinin paket türü XPC! değil"
  [ "$(appex_value CFBundleExecutable)" = DescarcatorQuickLook ] || fail "Hızlı Bakış eklentisinin CFBundleExecutable değeri yanlış"
  [ "$(appex_value CFBundleIdentifier)" = "$(app_value CFBundleIdentifier).QuickLook" ] \
    || fail "Hızlı Bakış eklentisinin kimliği uygulamanınkinin altında değil ($(appex_value CFBundleIdentifier))"
  [ "$(appex_value NSExtension:NSExtensionPointIdentifier)" = com.apple.quicklook.preview ] \
    || fail "Hızlı Bakış eklentisinin NSExtensionPointIdentifier değeri com.apple.quicklook.preview değil"
  for key in CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
    [ -n "$(appex_value "$key")" ] && [ "$(appex_value "$key")" = "$(app_value "$key")" ] \
      || fail "Hızlı Bakış eklentisinin $key değeri uygulamanınkiyle aynı değil ($(appex_value "$key"))"
  done
  PRINCIPAL="$(appex_value NSExtension:NSExtensionPrincipalClass)"
  if [ -z "$PRINCIPAL" ]; then
    fail "Hızlı Bakış eklentisinde NSExtensionPrincipalClass yok"
  elif [ -x "$APPEX_BINARY" ]; then
    for arch in arm64; do
      grep -qF "_OBJC_CLASS_\$_$PRINCIPAL" <<< "$(nm -arch "$arch" "$APPEX_BINARY" 2>/dev/null)" \
        || fail "Hızlı Bakış eklentisinin ana sınıfı ($PRINCIPAL) ikilide yok ($arch)"
    done
  fi
  # Önizlenen türler: uygulamanın bildirdiği ya da içe aktardığı türlerden uzantısı torrent, metalink ya da meta4 olanlar,
  # ne bir eksik ne bir fazla.
  EXPECTED_TYPES=()
  for list in UTImportedTypeDeclarations UTExportedTypeDeclarations; do
    for ((index = 0; ; index++)); do
      identifier="$(app_value "$list:$index:UTTypeIdentifier")" || break
      [ -n "$identifier" ] || break
      extensions="$(app_value "$list:$index:UTTypeTagSpecification:public.filename-extension" | plist_items)"
      if grep -qxE 'torrent|metalink|meta4' <<< "$extensions"; then EXPECTED_TYPES+=("$identifier"); fi
    done
  done
  for extension in torrent metalink meta4; do
    covered=0
    for list in UTImportedTypeDeclarations UTExportedTypeDeclarations; do
      for ((index = 0; ; index++)); do
        identifier="$(app_value "$list:$index:UTTypeIdentifier")" || break
        [ -n "$identifier" ] || break
        if grep -qx "$extension" <<< "$(app_value "$list:$index:UTTypeTagSpecification:public.filename-extension" | plist_items)"; then
          covered=1
        fi
      done
    done
    [ "$covered" = 1 ] || fail "Info.plist .$extension uzantısı için bir tür bildirmiyor"
  done
  EXPECTED="$(printf '%s\n' "${EXPECTED_TYPES[@]}" | sort -u)"
  ACTUAL_LIST="$(appex_value NSExtension:NSExtensionAttributes:QLSupportedContentTypes | plist_items)"
  [ -n "$EXPECTED" ] && [ "$(sort <<< "$ACTUAL_LIST")" = "$EXPECTED" ] \
    || fail "QLSupportedContentTypes ($(tr '\n' ' ' <<< "$ACTUAL_LIST")) uygulamanın .torrent/.metalink/.meta4 türleriyle ($(tr '\n' ' ' <<< "$EXPECTED")) aynı değil"
  # Yetkiler: yalnızca kum havuzu ve kullanıcının seçtiği (Finder'ın verdiği) dosyayı okuma; ağ, başka dosyalar, geçici
  # istisnalar ya da uygulama grupları yok.
  ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APPEX" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null)"
  ENTITLEMENT_KEYS="$(sed -n 's:.*<key>\(.*\)</key>.*:\1:p' <<< "$ENTITLEMENTS" | sort | tr '\n' ' ')"
  [ "$ENTITLEMENT_KEYS" = "com.apple.security.app-sandbox com.apple.security.files.user-selected.read-only " ] \
    || fail "Hızlı Bakış eklentisinin yetkileri beklenenden farklı: $ENTITLEMENT_KEYS"
  [ "$(grep -c '<true/>' <<< "$ENTITLEMENTS")" = 2 ] || fail "Hızlı Bakış eklentisinin kum havuzu yetkileri açık değil"
  codesign --verify --strict "$APPEX" 2>/dev/null || fail "Hızlı Bakış eklentisinin imzası doğrulanamadı"
  signer() { codesign -dvv "$1" 2>&1 | grep -E '^(Signature|Authority|TeamIdentifier)=' | sort; }
  [ "$(signer "$APPEX")" = "$(signer "$APP")" ] || fail "Hızlı Bakış eklentisi uygulamayla aynı kimlikle imzalanmamış"
  if [ -x "$APPEX_BINARY" ]; then
    while IFS= read -r dep; do
      [[ "$dep" == /usr/lib/* || "$dep" == /System/Library/Frameworks/* ]] || fail "Hızlı Bakış eklentisi sistem dışı bir kütüphaneye bağlı: $dep"
    done < <(otool -L -arch arm64 "$APPEX_BINARY" | awk '$0 !~ /:$/ && $1 ~ /^\// { print $1 }' | sort -u)
    for arch in arm64; do
      [ "$(grep -c '15DescarcatorCore' <<< "$(nm -arch "$arch" "$APPEX_BINARY" 2>/dev/null)")" = 0 ] \
        || fail "Hızlı Bakış eklentisi DescarcatorCore kodu (motorlar, RPC) içeriyor ($arch)"
    done
  fi
  for LPROJ in "$ROOT/Resources/"*.lproj; do
    lang="$(basename "$LPROJ")"
    check_file "$APPEX/Contents/Resources/$lang/Localizable.strings"
    cmp -s "$LPROJ/Localizable.strings" "$APPEX/Contents/Resources/$lang/Localizable.strings" \
      || fail "Hızlı Bakış eklentisinin $lang/Localizable.strings dosyası uygulamanınkiyle aynı değil"
    QL_STRINGS="$APPEX/Contents/Resources/$lang/InfoPlist.strings"
    check_file "$QL_STRINGS"
    QL_NAME="$(plutil -extract CFBundleDisplayName raw -o - "$QL_STRINGS" 2>/dev/null || true)"
    APP_NAME="$(plutil -extract CFBundleDisplayName raw -o - "$APP/Contents/Resources/$lang/InfoPlist.strings" 2>/dev/null || true)"
    [ -n "$QL_NAME" ] && [ "$QL_NAME" != "$APP_NAME" ] || fail "$lang: Hızlı Bakış eklentisinin adı boş ya da uygulamanınkiyle aynı (\"$QL_NAME\")"
  done
  echo "▸ Hızlı Bakış: $(lipo -archs "$APPEX_BINARY" 2>/dev/null) · $(tr '\n' ' ' <<< "$ACTUAL_LIST")· $(du -sk "$APPEX" | cut -f1) KB"
fi

# Safari web eklentisi (madde 8): arm64, uygulamayla aynı kimlikle imzalı, yalnızca kum havuzu yetkisi, Safari web
# eklentisi uzantı noktası ve ikilide bulunan ana sınıf, aynı sürüm; Contents/Resources yalnızca Chrome ve Edge eklentisinin
# dosyalarıdır ve paketteki kopyasıyla bayt bayt aynıdır (aynı menü öğeleri, aynı adres, aynı izinler, yerel
# mesajlaşma yok); motor ya da uygulama kodu içermez, yalnızca sistem kütüphanelerine bağlı.
SAFARI_APPEX="$APP/Contents/PlugIns/DescarcatorSafari.appex"
SAFARI_PLIST="$SAFARI_APPEX/Contents/Info.plist"
SAFARI_BINARY="$SAFARI_APPEX/Contents/MacOS/DescarcatorSafari"
safari_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$SAFARI_PLIST" 2>/dev/null; }
bundle_signer() { codesign -dvv "$1" 2>&1 | grep -E '^(Signature|Authority|TeamIdentifier)=' | sort; }
if [ ! -d "$SAFARI_APPEX" ]; then
  fail "Eksik: Contents/PlugIns/DescarcatorSafari.appex (Safari eklentisi)"
else
  if [ -x "$SAFARI_BINARY" ]; then arm64_only "$SAFARI_BINARY"; else fail "Eksik ya da çalıştırılamaz: Safari eklentisinin ikilisi"; fi
  check_file "$SAFARI_PLIST"
  [ "$(safari_value CFBundlePackageType)" = 'XPC!' ] || fail "Safari eklentisinin paket türü XPC! değil"
  [ "$(safari_value CFBundleExecutable)" = DescarcatorSafari ] || fail "Safari eklentisinin CFBundleExecutable değeri yanlış"
  [ "$(safari_value CFBundleIdentifier)" = "$(app_value CFBundleIdentifier).Safari" ] \
    || fail "Safari eklentisinin kimliği uygulamanınkinin altında değil ($(safari_value CFBundleIdentifier))"
  [ "$(safari_value NSExtension:NSExtensionPointIdentifier)" = com.apple.Safari.web-extension ] \
    || fail "Safari eklentisinin NSExtensionPointIdentifier değeri com.apple.Safari.web-extension değil"
  for key in CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
    [ -n "$(safari_value "$key")" ] && [ "$(safari_value "$key")" = "$(app_value "$key")" ] \
      || fail "Safari eklentisinin $key değeri uygulamanınkiyle aynı değil ($(safari_value "$key"))"
  done
  SAFARI_PRINCIPAL="$(safari_value NSExtension:NSExtensionPrincipalClass)"
  if [ -z "$SAFARI_PRINCIPAL" ]; then
    fail "Safari eklentisinde NSExtensionPrincipalClass yok"
  elif [ -x "$SAFARI_BINARY" ]; then
    for arch in arm64; do
      grep -qF "_OBJC_CLASS_\$_$SAFARI_PRINCIPAL" <<< "$(nm -arch "$arch" "$SAFARI_BINARY" 2>/dev/null)" \
        || fail "Safari eklentisinin ana sınıfı ($SAFARI_PRINCIPAL) ikilide yok ($arch)"
    done
  fi
  SAFARI_FILES="$(cd "$SAFARI_APPEX/Contents/Resources" 2>/dev/null && find . -type f | sed 's:^\./::' | sort | tr '\n' ' ')"
  CHROMIUM_FILES="$(cd "$EXTENSION" 2>/dev/null && find . -type f | sed 's:^\./::' | sort | tr '\n' ' ')"
  [ -n "$SAFARI_FILES" ] && [ "$SAFARI_FILES" = "$CHROMIUM_FILES" ] \
    || fail "Safari eklentisinin kaynakları Chrome ve Edge eklentisininkiler değil: $SAFARI_FILES"
  for file in $SAFARI_FILES; do
    cmp -s "$EXTENSION/$file" "$SAFARI_APPEX/Contents/Resources/$file" || fail "Safari eklentisinin $file dosyası Chrome ve Edge eklentisininkiyle aynı değil"
  done
  [ "$(plutil -extract permissions json -o - "$SAFARI_APPEX/Contents/Resources/manifest.json" 2>/dev/null)" = '["contextMenus","activeTab","scripting"]' ] \
    || fail "Safari eklentisinin izinleri yalnızca contextMenus, activeTab ve scripting değil"
  if grep -nE 'sendNativeMessage|connectNative|nativeMessaging' "$SAFARI_APPEX/Contents/Resources/background.js" \
    "$SAFARI_APPEX/Contents/Resources/manifest.json" >&2; then
    fail "Safari eklentisi yerel mesajlaşma kullanıyor"
  fi
  SAFARI_ENTITLEMENTS="$(codesign -d --entitlements - --xml "$SAFARI_APPEX" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null)"
  [ "$(sed -n 's:.*<key>\(.*\)</key>.*:\1:p' <<< "$SAFARI_ENTITLEMENTS" | sort | tr '\n' ' ')" = "com.apple.security.app-sandbox " ] \
    && [ "$(grep -c '<true/>' <<< "$SAFARI_ENTITLEMENTS")" = 1 ] \
    || fail "Safari eklentisinin yetkileri yalnızca kum havuzu değil: $(sed -n 's:.*<key>\(.*\)</key>.*:\1:p' <<< "$SAFARI_ENTITLEMENTS" | tr '\n' ' ')"
  codesign --verify --strict "$SAFARI_APPEX" 2>/dev/null || fail "Safari eklentisinin imzası doğrulanamadı"
  [ "$(bundle_signer "$SAFARI_APPEX")" = "$(bundle_signer "$APP")" ] || fail "Safari eklentisi uygulamayla aynı kimlikle imzalanmamış"
  if [ -x "$SAFARI_BINARY" ]; then
    while IFS= read -r dep; do
      [[ "$dep" == /usr/lib/* || "$dep" == /System/Library/Frameworks/* ]] || fail "Safari eklentisi sistem dışı bir kütüphaneye bağlı: $dep"
    done < <(otool -L -arch arm64 "$SAFARI_BINARY" | awk '$0 !~ /:$/ && $1 ~ /^\// { print $1 }' | sort -u)
    for arch in arm64; do
      [ "$(grep -cE '15DescarcatorCore|17DescarcatorShared' <<< "$(nm -arch "$arch" "$SAFARI_BINARY" 2>/dev/null)")" = 0 ] \
        || fail "Safari eklentisi uygulamanın kodunu (DescarcatorCore, DescarcatorShared) içeriyor ($arch)"
    done
  fi
  echo "▸ Safari: $(lipo -archs "$SAFARI_BINARY" 2>/dev/null) · $(safari_value NSExtension:NSExtensionPointIdentifier) · sürüm $(plutil -extract version raw -o - "$SAFARI_APPEX/Contents/Resources/manifest.json" 2>/dev/null) · $(du -sk "$SAFARI_APPEX" | cut -f1) KB"
fi

codesign --verify --deep --strict "$APP" 2>/dev/null || fail "İmza doğrulanamadı"

if [ "$FAILURES" -gt 0 ]; then
  echo "✘ Paket denetimi başarısız: $FAILURES sorun." >&2
  exit 1
fi
echo "✓ Paket denetimi geçti: $APP"
