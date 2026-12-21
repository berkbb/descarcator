#!/bin/bash
# Descarcator.app paketini derler ve hazırlar (arm64). Üç motor (aria2c,
# transmission-daemon, rclone) Contents/MacOS altına konur; eksik olanı önce derlenir ya da doğrulanarak indirilir. Finder
# Hızlı Bakış eklentisi (DescarcatorQuickLook.appex) Contents/PlugIns altına, Chrome ve Edge eklentisi (madde 8)
# Contents/Resources/BrowserExtension/Chromium altına, aynı dosyalarla Safari eklentisi (DescarcatorSafari.appex)
# Contents/PlugIns altına konur.
#
# Ortam değişkenleri:
#   CONFIG        debug | release (varsayılan: release)
#   ARCHS         Derlenecek mimariler (varsayılan: "arm64"; yalnızca bu Mac için: ARCHS=native)
#   SIGN_IDENTITY İmza kimliği (varsayılan: "-", ad-hoc). Ör. "Developer ID Application: Ad (TAKIM)";
#                 ad-hoc dışındaki kimliklerde noter onayı için sertleştirilmiş çalışma zamanı ve zaman damgası eklenir.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64}"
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
# Finder Hızlı Bakış eklentisi (madde 123): yalnızca DescarcatorShared'a bağlı ayrı bir yürütülebilir.
swift build "${BUILD_ARGS[@]}" --product DescarcatorQuickLook
# Safari web eklentisi (madde 8): hiçbir hedefe bağlı olmayan küçük bir yürütülebilir.
swift build "${BUILD_ARGS[@]}" --product DescarcatorSafari
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
  echo "▸ Uygulama simgesi çiziliyor…"
  swift "$ROOT/Scripts/make_icon.swift" "$ROOT/Resources/AppIcon.icns"
fi
if [ ! -f "$ROOT/Resources/DocumentIcons/torrent.icns" ] || [ ! -f "$ROOT/Resources/DocumentIcons/metalink.icns" ]; then
  echo "▸ Belge simgeleri çiziliyor…"
  swift "$ROOT/Scripts/make_document_icons.swift" "$ROOT/Resources/DocumentIcons"
fi
for size in 16 32 48 128; do
  if [ ! -f "$ROOT/BrowserExtension/Chromium/icons/icon$size.png" ]; then
    echo "▸ Tarayıcı eklentisinin simgeleri uygulama simgesinden üretiliyor…"
    "$ROOT/Scripts/make_extension_icons.sh"
    break
  fi
done

echo "▸ Paket hazırlanıyor…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Descarcator" "$APP/Contents/MacOS/Descarcator"
cp "$ROOT/Support/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
# Descarcator varsayılan uygulama olduğunda Finder'ın .torrent ve Metalink dosyalarında gösterdiği belge simgeleri
# (Info.plist: CFBundleTypeIconFile).
cp "$ROOT/Resources/DocumentIcons/"*.icns "$APP/Contents/Resources/"
cp -R "$ROOT/Resources/"*.lproj "$APP/Contents/Resources/"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/Descarcator-License.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/Third-Party-Notices.txt"
# Chrome ve Edge eklentisi (madde 8): yalnızca eklentinin dosyaları, sürümü uygulamanınki (tek kaynak Support/Info.plist).
# Ayarlar › Genel › Eklenti Klasörünü Göster onu destek klasörüne kopyalar; tarayıcı oradan yükler.
echo "▸ Tarayıcı eklentisi hazırlanıyor: Contents/Resources/BrowserExtension/Chromium"
"$ROOT/Scripts/stage-browser-extension.sh" "$ROOT/BrowserExtension/Chromium" "$APP/Contents/Resources/BrowserExtension/Chromium" \
  "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Support/Info.plist")"
# Firefox eklentisi: aynı dosyalar, kendi manifest.json'ıyla (Ayarlar › Genel › Firefox Eklenti Klasörünü Göster).
echo "▸ Firefox eklentisi hazırlanıyor: Contents/Resources/BrowserExtension/Firefox"
"$ROOT/Scripts/stage-browser-extension.sh" "$ROOT/BrowserExtension/Chromium" "$APP/Contents/Resources/BrowserExtension/Firefox" \
  "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Support/Info.plist")" "$ROOT/BrowserExtension/Firefox/manifest.json"

# Pakete giren motor, derleme betiğinin SOURCE.txt'ye yazdığı sağlamayla aynı dosya olmalı: Vendor/rclone depoda değildir
# (release.sh'ın temiz ağaç denetimi onu görmez); eski ya da değiştirilmiş bir dosya imzalanıp yayımlanmasın.
check_engine_sha() {
  local file="$1" source="$2" key="$3" expected actual
  expected="$(sed -n "s/^$key=//p" "$source" | head -n 1)"
  actual="$(shasum -a 256 "$file" | cut -d' ' -f1)"
  if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    echo "✗ $file, $source dosyasındaki $key değeriyle eşleşmiyor (beklenen: ${expected:-yok}, bulunan: $actual)" >&2
    exit 1
  fi
}

add_engine() {
  local kind="$1" binary="$2"
  echo "▸ Motor ekleniyor: $binary"
  check_engine_sha "$ROOT/Vendor/$kind/$binary" "$ROOT/Vendor/$kind/SOURCE.txt" sha256
  cp "$ROOT/Vendor/$kind/$binary" "$APP/Contents/MacOS/$binary"
  cp "$ROOT/Vendor/$kind/SOURCE.txt" "$APP/Contents/Resources/$kind-SOURCE.txt"
  codesign "${SIGN_ARGS[@]}" "$APP/Contents/MacOS/$binary"
}
add_engine aria2 aria2c
add_engine transmission transmission-daemon
# Torrent Oluştur (madde 5): Transmission'ın aracı, aynı kaynak paketinden ve aynı lisansla.
check_engine_sha "$ROOT/Vendor/transmission/transmission-create" "$ROOT/Vendor/transmission/SOURCE.txt" create_sha256
cp "$ROOT/Vendor/transmission/transmission-create" "$APP/Contents/MacOS/transmission-create"
codesign "${SIGN_ARGS[@]}" "$APP/Contents/MacOS/transmission-create"
add_engine rclone rclone
# Uygulama içi motor güncellemesi: aria2 ve Transmission kullanıcının Mac'inde bu betiklerle resmî kaynak paketinden
# derlenir (EngineSourceInstaller). Betikler paketin imzalı kaynaklarıdır; depodakilerle aynı dosyalardır.
mkdir -p "$APP/Contents/Resources/EngineBuild"
for script in engine-common.sh build-aria2.sh build-transmission.sh; do
  cp "$ROOT/Scripts/$script" "$APP/Contents/Resources/EngineBuild/$script"
  chmod 755 "$APP/Contents/Resources/EngineBuild/$script"
done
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

# Kestirmeler ve Siri (madde 6): Kestirmeler uygulamanın eylemlerini Contents/Resources/Metadata.appintents'ten okur. Xcode
# bu klasörü appintentsmetadataprocessor ile üretir; SwiftPM üretmez. SwiftPM'in derleyicisi (Swift Build) her mimari için
# sabit değerleri (*.swiftconstvalues: AppIntent ve AppShortcutsProvider uyumları) ve kaynak listesini
# (Descarcator.SwiftFileList) zaten yazar; işlemci bunlarla, Xcode'un AppIntentsMetadata.xcspec'teki seçenekleriyle
# burada çalıştırılır. Cümlelerin çevirileri Resources/<dil>.lproj/AppShortcuts.strings'tedir (yukarıda kopyalandı).
echo "▸ Kestirme üst verisi üretiliyor (Metadata.appintents)…"
INTENTS_PROCESSOR="$(xcrun --find appintentsmetadataprocessor 2>/dev/null || true)"
if [ -z "$INTENTS_PROCESSOR" ]; then
  echo "✘ appintentsmetadataprocessor bulunamadı: Kestirme eylemleri için Xcode gerekir (sudo xcode-select -s /Applications/Xcode.app)." >&2
  exit 1
fi
CONFIG_DIR="$(tr '[:lower:]' '[:upper:]' <<< "${CONFIG:0:1}")${CONFIG:1}"
OBJECTS_ROOT="$(dirname "$(dirname "$BIN_DIR")")/Intermediates.noindex/Descarcator.build/$CONFIG_DIR/Descarcator-p.build/Objects-normal"
INTENTS_ARCH=""
for arch in arm64; do
  if [ -f "$OBJECTS_ROOT/$arch/Descarcator.SwiftFileList" ]; then INTENTS_ARCH="$arch"; break; fi
done
if [ -z "$INTENTS_ARCH" ]; then
  echo "✘ Derleyicinin kaynak listesi bulunamadı: $OBJECTS_ROOT/<mimari>/Descarcator.SwiftFileList" >&2
  exit 1
fi
OBJECTS="$OBJECTS_ROOT/$INTENTS_ARCH"
INTENTS_WORK="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-intents.XXXXXX")"
trap 'rm -rf "$INTENTS_WORK"' EXIT
# Bütün modül derlemesinde (release) tek dosya; artımlı derlemede (debug) kaynak başına bir dosya (yalnızca listedekiler).
if [ -f "$OBJECTS/Descarcator-primary.swiftconstvalues" ]; then
  echo "$OBJECTS/Descarcator-primary.swiftconstvalues" > "$INTENTS_WORK/constvalues.txt"
else
  while IFS= read -r source; do
    constvalues="$OBJECTS/$(basename "$source" .swift).swiftconstvalues"
    if [ -f "$constvalues" ]; then echo "$constvalues"; fi
  done < "$OBJECTS/Descarcator.SwiftFileList" > "$INTENTS_WORK/constvalues.txt"
fi
if [ ! -s "$INTENTS_WORK/constvalues.txt" ]; then
  echo "✘ Derleyici sabit değer dosyası (*.swiftconstvalues) yazmadı: $OBJECTS" >&2
  exit 1
fi
TOOLCHAIN_DIR="$(dirname "$(dirname "$(dirname "$INTENTS_PROCESSOR")")")"
XCODE_BUILD="$(xcodebuild -version 2>/dev/null | awk '/Build version/ { print $3 }')"
DEPLOYMENT_TARGET="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$ROOT/Support/Info.plist")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$ROOT/Support/Info.plist")"
if ! "$INTENTS_PROCESSOR" \
  --toolchain-dir "$TOOLCHAIN_DIR" --module-name Descarcator --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
  --xcode-version "${XCODE_BUILD:-unknown}" --platform-family macOS --deployment-target "$DEPLOYMENT_TARGET" \
  --bundle-identifier "$BUNDLE_ID" --output "$APP/Contents/Resources" \
  --target-triple "$INTENTS_ARCH-apple-macos$DEPLOYMENT_TARGET" --binary-file "$APP/Contents/MacOS/Descarcator" \
  --source-file-list "$OBJECTS/Descarcator.SwiftFileList" --swift-const-vals-list "$INTENTS_WORK/constvalues.txt" \
  --compile-time-extraction --deployment-aware-processing --force > "$INTENTS_WORK/processor.log" 2>&1; then
  cat "$INTENTS_WORK/processor.log" >&2
  echo "✘ appintentsmetadataprocessor başarısız oldu." >&2
  exit 1
fi
if grep -E -i 'error|warning' "$INTENTS_WORK/processor.log" >&2; then
  echo "✘ appintentsmetadataprocessor uyarı verdi." >&2
  exit 1
fi
if [ ! -f "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" ]; then
  echo "✘ Metadata.appintents üretilmedi." >&2
  exit 1
fi
# Siri'nin cümle tanıma verileri (Xcode'un AppIntentsNLTraining.xcspec adımı): her dilin AppShortcuts.strings'i doğrulanır,
# Metadata.appintents/root.ssu.yaml ve <dil>.lproj/nlu.appintents yazılır.
SHORTCUT_STRINGS=()
for strings in "$APP/Contents/Resources/"*.lproj/AppShortcuts.strings; do SHORTCUT_STRINGS+=(--source-file "$strings"); done
if ! xcrun appintentsnltrainingprocessor --infoplist-path "$APP/Contents/Info.plist" --temp-dir-path "$INTENTS_WORK/ssu" \
  --bundle-id "$BUNDLE_ID" --product-path "$APP/Contents/Resources" \
  --extracted-metadata-path "$APP/Contents/Resources/Metadata.appintents" "${SHORTCUT_STRINGS[@]}" --archive-ssu-assets \
  > "$INTENTS_WORK/training.log" 2>&1; then
  cat "$INTENTS_WORK/training.log" >&2
  echo "✘ appintentsnltrainingprocessor başarısız oldu." >&2
  exit 1
fi
if grep -E -i 'error|warning' "$INTENTS_WORK/training.log" >&2; then
  echo "✘ appintentsnltrainingprocessor uyarı verdi." >&2
  exit 1
fi
# Kestirme eylemleri ve Siri cümleleri yalnızca Takım Kimliği taşıyan bir imzayla pakette kalır: macOS, ad-hoc imzalı
# uygulamanın eylem bağlantısını reddeder (eylem Kestirmeler'de görünür ama çalışmaz). Ad-hoc derlemede üst veri üretilir
# (adımlar sınanmış olur), sonra paketten çıkarılır.
if [ "$SIGN_IDENTITY" = "-" ]; then
  rm -rf "$APP/Contents/Resources/Metadata.appintents" "$APP/Contents/Resources/"*.lproj/nlu.appintents
  echo "▸ Kestirme eylemleri pakete konmadı: ad-hoc imza (SIGN_IDENTITY ile imzalanınca eklenir)."
fi

# Finder Hızlı Bakış eklentisi (madde 123): .torrent, .metalink ve .meta4 önizlemesi. Eklenti kendi paketinden okur (kum
# havuzu): uygulamanın dil tabloları ve eklentinin kendi adını taşıyan InfoPlist.strings (Resources/QuickLook) içine
# kopyalanır. Sürüm uygulamanınkidir (tek kaynak Support/Info.plist). Eklenti uygulamadan önce, aynı kimlikle ve yalnızca
# Support/QuickLook.entitlements'taki kum havuzu yetkileriyle imzalanır; uygulamanın imzası onu da kapsar.
echo "▸ Hızlı Bakış eklentisi paketleniyor: DescarcatorQuickLook.appex"
APPEX="$APP/Contents/PlugIns/DescarcatorQuickLook.appex"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
cp "$BIN_DIR/DescarcatorQuickLook" "$APPEX/Contents/MacOS/DescarcatorQuickLook"
cp "$ROOT/Support/QuickLook-Info.plist" "$APPEX/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$ROOT/Support/Info.plist")"
  /usr/libexec/PlistBuddy -c "Add :$key string $value" "$APPEX/Contents/Info.plist"
done
for LPROJ in "$ROOT/Resources/"*.lproj; do
  LANG_DIR="$APPEX/Contents/Resources/$(basename "$LPROJ")"
  mkdir -p "$LANG_DIR"
  cp "$LPROJ/Localizable.strings" "$LANG_DIR/"
  cp "$ROOT/Resources/QuickLook/$(basename "$LPROJ")/InfoPlist.strings" "$LANG_DIR/"
done
codesign "${SIGN_ARGS[@]}" --entitlements "$ROOT/Support/QuickLook.entitlements" "$APPEX"

# Safari web eklentisi (madde 8): Contents/Resources'ı Chrome ve Edge eklentisinin aynı dosyalarıdır (aynı betik, aynı
# sürüm: tek menü öğesi, aynı descarcator://add?url=… adresi); ikili yalnızca uzantı noktasının ana sınıfını taşır (yerel
# mesajlaşma yok). Hızlı Bakış eklentisi gibi uygulamadan önce, aynı kimlikle ve yalnızca Support/Safari.entitlements'taki
# kum havuzu yetkisiyle imzalanır.
echo "▸ Safari eklentisi paketleniyor: DescarcatorSafari.appex"
SAFARI_APPEX="$APP/Contents/PlugIns/DescarcatorSafari.appex"
mkdir -p "$SAFARI_APPEX/Contents/MacOS"
cp "$BIN_DIR/DescarcatorSafari" "$SAFARI_APPEX/Contents/MacOS/DescarcatorSafari"
cp "$ROOT/Support/Safari-Info.plist" "$SAFARI_APPEX/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$ROOT/Support/Info.plist")"
  /usr/libexec/PlistBuddy -c "Add :$key string $value" "$SAFARI_APPEX/Contents/Info.plist"
done
"$ROOT/Scripts/stage-browser-extension.sh" "$ROOT/BrowserExtension/Chromium" "$SAFARI_APPEX/Contents/Resources" \
  "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Support/Info.plist")"
codesign "${SIGN_ARGS[@]}" --entitlements "$ROOT/Support/Safari.entitlements" "$SAFARI_APPEX"

if [ "$SIGN_IDENTITY" = "-" ]; then echo "▸ Ad-hoc imzalanıyor…"; else echo "▸ İmzalanıyor: $SIGN_IDENTITY"; fi
# Madde 529: tek yetki Apple olayları: "Bitince Mac'i Kapat" loginwindow'a kAEShutDown gönderir; sertleştirilmiş çalışma
# zamanı (Developer ID) bu yetki olmadan Apple olayı göndermeyi engeller. Kum havuzu ya da başka bir istisna yoktur.
codesign "${SIGN_ARGS[@]}" --entitlements "$ROOT/Support/Descarcator.entitlements" "$APP"
echo "▸ Mimariler: $(lipo -archs "$APP/Contents/MacOS/Descarcator") · Hızlı Bakış: $(lipo -archs "$APPEX/Contents/MacOS/DescarcatorQuickLook"), $(du -sh "$APPEX" | cut -f1) · Safari: $(lipo -archs "$SAFARI_APPEX/Contents/MacOS/DescarcatorSafari"), $(du -sh "$SAFARI_APPEX" | cut -f1)"
echo "✓ Hazır: $APP"
