#!/bin/bash
# Descarcator'ı dağıtıma hazır paketler: evrensel .app (üç motor dahil), .dmg, .dmg.sig ve .dmg.relsig (Ed25519) ve
# SHA256SUMS.txt.
# Motorların karşılık gelen kaynağı THIRD_PARTY_NOTICES.md'de ve <motor>-SOURCE.txt kayıtlarında gösterilir (Copiator'daki
# gibi); kaynak paketi isteğe bağlı olarak Scripts/package-engine-sources.sh ile üretilir.
#
# Kullanım: package.sh [--skip-tests]
#   --skip-tests   Testleri çalıştırmadan paketle
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN_TESTS=1
for arg in "$@"; do
  case "$arg" in
    --skip-tests) RUN_TESTS=0 ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
rm -f "$DIST/$NAME.dmg" "$DIST/$NAME.dmg.sig" "$DIST/$NAME.dmg.relsig" "$DIST/SHA256SUMS.txt"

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

# Uygulama içi güncelleme yalnızca Ed25519 imzalı .dmg'yi kabul eder (Verificator'daki imzalama). Verificator'dan farkı:
# anahtar eksikse ya da uyuşmuyorsa paket hazırlanmaz, çünkü imzasız bir sürümü uygulama reddeder.
DMG_PATH="$DIST/$NAME.dmg"
SIGNING_TOOL=(xcrun swift "$ROOT/Scripts/update_signing.swift")
APP_PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :DescarcatorUpdatePublicEDKey' "$ROOT/Support/Info.plist" 2>/dev/null || true)"
if [ -z "$APP_PUBLIC_KEY" ]; then
  echo "✘ Support/Info.plist içinde DescarcatorUpdatePublicEDKey yok; .dmg imzalanamadı." >&2
  exit 1
fi
KEYCHAIN_PUBLIC_KEY="$("${SIGNING_TOOL[@]}" public-key 2>/dev/null || true)"
if [ "$APP_PUBLIC_KEY" != "$KEYCHAIN_PUBLIC_KEY" ]; then
  echo "✘ Anahtar zincirindeki imzalama anahtarı Info.plist'teki DescarcatorUpdatePublicEDKey ile uyuşmuyor; .sig üretilemedi." >&2
  exit 1
fi
echo "▸ DMG imzalanıyor (Ed25519)…"
"${SIGNING_TOOL[@]}" sign "$DMG_PATH" > "$DMG_PATH.sig"
"${SIGNING_TOOL[@]}" verify "$DMG_PATH" "$(cat "$DMG_PATH.sig")" "$APP_PUBLIC_KEY"
echo "✓ İmza doğrulandı ($DMG_PATH.sig)"
# Sürüme bağlı imza (.dmg.relsig): sürüm numarasını ve .dmg'nin SHA-256 özetini kapsar, böylece eski bir sürümün imzalı
# .dmg'si yeni sürüm diye sunulamaz. Bu sürümden sonraki uygulamalar yalnızca bunu kabul eder; yukarıdaki .dmg.sig
# (yalnızca .dmg'nin baytları) kurulu eski sürümler içindir ve aynen üretilmeye devam eder. set -e: ikisinden biri
# üretilemez ya da doğrulanamazsa paket hazırlanmaz.
"${SIGNING_TOOL[@]}" sign-release "$VERSION" "$DMG_PATH" > "$DMG_PATH.relsig"
"${SIGNING_TOOL[@]}" verify-release "$VERSION" "$DMG_PATH" "$(cat "$DMG_PATH.relsig")" "$APP_PUBLIC_KEY"
echo "✓ Sürüme bağlı imza doğrulandı ($DMG_PATH.relsig)"

echo "▸ SHA-256 özetleri oluşturuluyor…"
(cd "$DIST" && shasum -a 256 "$NAME.dmg" > SHA256SUMS.txt)

echo "✓ Paketler hazır:"
for file in "$DIST/$NAME.dmg" "$DIST/$NAME.dmg.sig" "$DIST/$NAME.dmg.relsig" "$DIST/SHA256SUMS.txt"; do
  printf '   %s\t%s\n' "$(du -h "$file" | cut -f1)" "$file"
done
