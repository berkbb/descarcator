#!/bin/bash
# Chrome ve Edge eklentisini (madde 8) bir klasöre hazırlar: yalnızca eklentinin dosyaları kopyalanır (gizli dosyalar ve
# başka her şey dışarıda kalır) ve manifest.json'daki sürüm verilen sürüm olur. build_app.sh paketin
# Contents/Resources/BrowserExtension/Chromium klasörünü uygulamanın sürümüyle (CFBundleShortVersionString) böyle hazırlar;
# testler geçici bir klasörle çağırır. Firefox eklentisi aynı dosyalardır, yalnızca manifest.json'ı başkadır
# (BrowserExtension/Firefox/manifest.json: `background.scripts` ve `browser_specific_settings`): dördüncü argüman verilirse
# hedefe kaynağın manifest.json'ı yerine o dosya yazılır.
#
# Kullanım: stage-browser-extension.sh <kaynak klasör> <hedef klasör> <sürüm> [manifest.json]
set -euo pipefail

if [ "$#" -ne 3 ] && [ "$#" -ne 4 ]; then
  echo "Kullanım: $(basename "$0") <kaynak klasör> <hedef klasör> <sürüm> [manifest.json]" >&2
  exit 2
fi
SOURCE="$1"
DEST="$2"
VERSION="$3"
MANIFEST="${4:-}"
if [ -n "$MANIFEST" ] && { [ ! -f "$MANIFEST" ] || [ -L "$MANIFEST" ]; }; then
  echo "✘ Verilen manifest.json yok ya da sıradan dosya değil: $MANIFEST" >&2
  exit 1
fi
# Chrome'un sürüm biçimi: noktayla ayrılmış 1-4 sayı, her biri 0-65535, başında sıfır olmadan (BrowserExtension.isValidVersion).
if ! [[ "$VERSION" =~ ^(0|[1-9][0-9]{0,4})(\.(0|[1-9][0-9]{0,4})){0,3}$ ]]; then
  echo "✘ Geçersiz eklenti sürümü: $VERSION" >&2
  exit 2
fi
IFS=. read -r -a VERSION_PARTS <<< "$VERSION"
for part in "${VERSION_PARTS[@]}"; do
  if [ "$part" -gt 65535 ]; then
    echo "✘ Geçersiz eklenti sürümü (65535'ten büyük bir sayı): $VERSION" >&2
    exit 2
  fi
done
# Eklentinin bütün dosyaları (Sources/DescarcatorCore/BrowserExtension.swift'teki `files` ile aynı liste; test denetler).
FILES=(manifest.json background.js _locales/en/messages.json _locales/tr/messages.json _locales/ro/messages.json
  icons/icon16.png icons/icon32.png icons/icon48.png icons/icon128.png)

rm -rf "$DEST"
mkdir -p "$DEST"
for file in "${FILES[@]}"; do
  if [ ! -f "$SOURCE/$file" ] || [ -L "$SOURCE/$file" ]; then
    echo "✘ Eklentide eksik ya da sıradan dosya değil: $file" >&2
    exit 1
  fi
  mkdir -p "$DEST/$(dirname "$file")"
  cp "$SOURCE/$file" "$DEST/$file"
done
if [ -n "$MANIFEST" ]; then cp "$MANIFEST" "$DEST/manifest.json"; fi
# Depodaki manifest.json'da sürüm bir yer tutucudur ("0.0.0"); hazırlanan kopyanın sürümü verilen sürümdür.
if ! grep -q '"version": "0.0.0"' "$DEST/manifest.json"; then
  echo "✘ manifest.json'da sürüm yer tutucusu (\"version\": \"0.0.0\") yok" >&2
  exit 1
fi
sed -i '' "s/\"version\": \"0.0.0\"/\"version\": \"$VERSION\"/" "$DEST/manifest.json"
if [ "$(plutil -extract version raw -o - "$DEST/manifest.json" 2>/dev/null)" != "$VERSION" ]; then
  echo "✘ manifest.json'ın sürümü yazılamadı" >&2
  exit 1
fi
