#!/bin/bash
# Chrome ve Edge eklentisinin (madde 8) simgelerini uygulama simgesinden üretir: BrowserExtension/Chromium/icons/
# icon16.png, icon32.png, icon48.png ve icon128.png. Yalnızca sistem araçları kullanılır (iconutil, sips); üretilen PNG'ler
# depodadır, build_app.sh bu betiği yalnızca bir simge eksikse çalıştırır.
#
# Kullanım: make_extension_icons.sh [AppIcon.icns] [hedef klasör]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICNS="${1:-$ROOT/Resources/AppIcon.icns}"
OUT="${2:-$ROOT/BrowserExtension/Chromium/icons}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-extension-icons.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

iconutil -c iconset "$ICNS" -o "$WORK/AppIcon.iconset"
mkdir -p "$OUT"
# Her boyut, uygulama simgesinin kendisinden büyük ya da ona eşit en yakın görüntüsünden küçültülür.
for pair in 16:icon_16x16.png 32:icon_32x32.png 48:icon_32x32@2x.png 128:icon_128x128.png; do
  size="${pair%%:*}"
  source="$WORK/AppIcon.iconset/${pair#*:}"
  [ -f "$source" ] || { echo "✘ Uygulama simgesinde ${pair#*:} yok: $ICNS" >&2; exit 1; }
  sips -z "$size" "$size" "$source" --out "$OUT/icon$size.png" >/dev/null
done
echo "✓ Eklenti simgeleri: $OUT"
