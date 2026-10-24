#!/bin/bash
# Descarcator'ı dağıtıma hazır paketler: evrensel .app (üç motor dahil), .dmg, motor kaynak paketi ve SHA256SUMS.txt.
# .dmg ile motor kaynak paketi birlikte dağıtılmalıdır (GPL kaynak koşulu).
#
# Kullanım: package.sh [--skip-tests]
#   --skip-tests   Testleri çalıştırmadan paketle
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN_TESTS=1
for arg in "$@"; do
  case "$arg" in
    --skip-tests) RUN_TESTS=0 ;;
    -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Bilinmeyen seçenek: $arg" >&2; exit 2 ;;
  esac
done

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Support/Info.plist")"
DIST="$ROOT/dist"
APP="$ROOT/build/Descarcator.app"
NAME="Descarcator-$VERSION"

if [ "$RUN_TESTS" = 1 ]; then
  echo "▸ Testler çalıştırılıyor…"
  swift test --package-path "$ROOT"
fi

"$ROOT/Scripts/build_app.sh"
"$ROOT/Scripts/verify_bundle.sh" "$APP"

echo "▸ Dağıtım dosyaları hazırlanıyor…"
mkdir -p "$DIST"
rm -f "$DIST/$NAME.dmg" "$DIST/$NAME-engine-sources.tar.gz" "$DIST/SHA256SUMS.txt"

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
# ditto paket üst verisini ve genişletilmiş öznitelikleri (imza dahil) olduğu gibi korur.
ditto "$APP" "$STAGING/Descarcator.app"
ln -s /Applications "$STAGING/Applications"
cp "$ROOT/LICENSE" "$STAGING/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGING/THIRD_PARTY_NOTICES.txt"
hdiutil create -quiet -volname "Descarcator $VERSION" -srcfolder "$STAGING" -fs HFS+ -format UDZO "$DIST/$NAME.dmg"

echo "▸ Motor kaynak paketi hazırlanıyor…"
"$ROOT/Scripts/package-engine-sources.sh" "$DIST"

echo "▸ SHA-256 özetleri oluşturuluyor…"
(cd "$DIST" && shasum -a 256 "$NAME.dmg" "$NAME-engine-sources.tar.gz" > SHA256SUMS.txt)

echo "✓ Paketler hazır:"
for file in "$DIST/$NAME.dmg" "$DIST/$NAME-engine-sources.tar.gz" "$DIST/SHA256SUMS.txt"; do
  printf '   %s\t%s\n' "$(du -h "$file" | cut -f1)" "$file"
done
