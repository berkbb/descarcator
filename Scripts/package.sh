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
  # swift test iki test hedefini ayrı çalıştırır ve çıkış kodu yalnızca sonuncusundan gelir (2026-10-27: çekirdek
  # testlerden biri başarısızken paket yine de hazırlandı); çıktıda başarısız bir koşu da paketi durdurur.
  TEST_LOG="$(mktemp -t descarcator-tests)"
  # Testler kullanıcının ~/Library/Preferences klasörüne ayar dosyası bırakmamalı (TestDefaults): koşudan önceki ve
  # sonraki test biçimli adlar karşılaştırılır (2026-10-30'a dek ~40 000 boş plist birikmişti).
  PREFS_BEFORE="$(mktemp -t descarcator-prefs)"
  trap 'rm -f "$TEST_LOG" "$PREFS_BEFORE"' EXIT
  "$ROOT/Scripts/dev/test-preferences.sh" snapshot "$PREFS_BEFORE"
  # Başarısız koşu da ayar dosyası denetiminden geçer (set -e burada çıkmaz).
  TESTS_FAILED=0
  swift test --package-path "$ROOT" 2>&1 | tee "$TEST_LOG" || TESTS_FAILED=1
  if grep -E -q '^✘ Test run with|^Test Suite .* failed at|^error: Exited with' "$TEST_LOG"; then
    TESTS_FAILED=1
  fi
  PREFS_LEFT=0
  "$ROOT/Scripts/dev/test-preferences.sh" check "$PREFS_BEFORE" || PREFS_LEFT=1
  if [ "$TESTS_FAILED" = 1 ] || [ "$PREFS_LEFT" = 1 ]; then
    [ "$TESTS_FAILED" = 1 ] && echo "✘ Testlerin bir kısmı başarısız oldu; paket hazırlanmadı." >&2
    [ "$PREFS_LEFT" = 1 ] && echo "✘ Testler ~/Library/Preferences içinde ayar dosyası bıraktı; paket hazırlanmadı." >&2
    exit 1
  fi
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
# .dmg'ye giren kopya da imzalı ve Hızlı Bakış eklentisini (madde 123) ve tarayıcı eklentisini (madde 8) içeriyor olmalı.
STAGED_EXTENSION="$STAGING/Descarcator.app/Contents/Resources/BrowserExtension/Chromium"
if [ ! -x "$STAGING/Descarcator.app/Contents/PlugIns/DescarcatorQuickLook.appex/Contents/MacOS/DescarcatorQuickLook" ] \
  || [ "$(plutil -extract version raw -o - "$STAGED_EXTENSION/manifest.json" 2>/dev/null)" != "$VERSION" ] \
  || [ ! -f "$STAGED_EXTENSION/background.js" ] \
  || ! codesign --verify --deep --strict "$STAGING/Descarcator.app" 2>/dev/null; then
  echo "✘ .dmg için kopyalanan paket eksik ya da imzası bozuk (Hızlı Bakış eklentisi, tarayıcı eklentisi)." >&2
  exit 1
fi
ln -s /Applications "$STAGING/Applications"
cp "$ROOT/LICENSE" "$STAGING/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGING/THIRD_PARTY_NOTICES.txt"
# hdiutil ara sıra açıklamasız başarısız olur (-quiet hatayı da gizliyordu): çıktısı saklanır, hata yazılır ve
# birkaç kez yeniden denenir.
DMG_LOG="$STAGING.hdiutil.log"
for attempt in 1 2 3; do
  rm -f "$DIST/$NAME.dmg"
  if hdiutil create -volname "Descarcator $VERSION" -srcfolder "$STAGING" -fs HFS+ -format UDZO "$DIST/$NAME.dmg" >"$DMG_LOG" 2>&1; then
    break
  fi
  echo "▸ hdiutil başarısız oldu (deneme $attempt/3):" >&2
  grep -v 'deprecated' "$DMG_LOG" | tail -5 >&2
  if [ "$attempt" = 3 ]; then
    rm -f "$DMG_LOG"
    echo "✘ .dmg oluşturulamadı." >&2
    exit 1
  fi
  sleep $((attempt * 5))
done
rm -f "$DMG_LOG"

echo "▸ Motor kaynak paketi hazırlanıyor…"
"$ROOT/Scripts/package-engine-sources.sh" "$DIST"

echo "▸ SHA-256 özetleri oluşturuluyor…"
(cd "$DIST" && shasum -a 256 "$NAME.dmg" "$NAME-engine-sources.tar.gz" > SHA256SUMS.txt)

echo "✓ Paketler hazır:"
for file in "$DIST/$NAME.dmg" "$DIST/$NAME-engine-sources.tar.gz" "$DIST/SHA256SUMS.txt"; do
  printf '   %s\t%s\n' "$(du -h "$file" | cut -f1)" "$file"
done
