#!/bin/bash
# Transmission'ın "transmission-daemon" ve "transmission-create" programlarını resmî kaynak paketinden
# (github.com/transmission/transmission) derleyip Vendor/transmission/ altına arm64, yalnızca macOS
# sistem kütüphanelerine bağlı ikililer olarak koyar. transmission-create, uygulamanın "Torrent Oluştur" penceresi için
# dosya ve klasörlerden .torrent üretir (madde 5); kendi kum havuzunda, ayrı bir süreç olarak çalışır. Descarcator Transmission'ı bağlamaz (link etmez); daemon'u ayrı süreç olarak çalıştırır ve yerel RPC ile
# yönetir. (Homebrew'da bu program "transmission-cli" paketindedir.)
#
# Kullanım: build-transmission.sh [--version 4.1.5] [--sha256 ÖZET] [--tarball DOSYA] [--dest DIR] [--cmake DOSYA] [--keep-work]
#   --version SÜRÜM  Derlenecek sürüm (varsayılan: 4.1.5)
#   --sha256 ÖZET    Kaynak paketin beklenen SHA-256'sı (varsayılan sürüm için betikte sabittir; başka sürümde verilmezse
#                    GitHub'ın sürüm dosyası özeti kullanılır)
#   --tarball DOSYA  İndirmek yerine, doğrulanmış bir transmission-X.tar.xz paketinden derle
#   --dest DIR       Çıktı klasörü (varsayılan: Vendor/transmission)
#   --cmake DOSYA    Kullanılacak cmake programı (varsayılan: PATH'teki cmake)
#   --keep-work      Derleme klasörünü silme
#
# Kripto: macOS CommonCrypto (ccrypto). İzleyiciler ve web tohumları: macOS libcurl. libevent, libdeflate, libnatpmp,
# miniupnpc, dht, libpsl, libutp ve libb64 paketin içindeki kopyalarından durağan (static) derlenir. GTK, Qt, Mac
# istemcisi, web arayüzü, testler ve çeviriler derlenmez; yardımcı araçlardan yalnızca transmission-create derlenir
# (edit, remote ve show yapılandırılır ama derlenmez).
set -euo pipefail

# Betik depoda (Scripts/) ve uygulama paketinde (Contents/Resources/EngineBuild/: uygulama içi motor güncellemesi)
# aynıdır: ortak işlevler kendi klasöründen okunur. Pakette her zaman --dest verilir.
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=engine-common.sh
source "$HERE/engine-common.sh"

REPO="transmission/transmission"
VERSION="4.1.5"
DEFAULT_SHA256="187b86e72850fad36d0cc29ec8a7e7983668c497c674c09247be881efe386105"
EXPECTED_SHA256=""
DEST="$ROOT/Vendor/transmission"
KEEP_WORK=0
TARBALL=""
CMAKE=""
THIRD_PARTY_LICENSES=(
  dht/LICENCE fast_float/LICENSE-MIT fmt/LICENSE libb64/LICENSE.md libdeflate/COPYING libevent/LICENSE
  libnatpmp/LICENSE libpsl/COPYING libutp/LICENSE madler-crcany/LICENSE miniupnp/LICENSE rapidjson/license.txt
  small/LICENSE utfcpp/LICENSE wide-integer/LICENSE_1_0.txt
)

while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --sha256) EXPECTED_SHA256="$2"; shift 2 ;;
    --tarball) TARBALL="$2"; shift 2 ;;
    --dest) DEST="$2"; shift 2 ;;
    --cmake) CMAKE="$2"; shift 2 ;;
    --keep-work) KEEP_WORK=1; shift ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Bilinmeyen seçenek: $1" >&2; exit 2 ;;
  esac
done

[ -n "$CMAKE" ] || CMAKE="$(command -v cmake || true)"
[ -n "$CMAKE" ] || fail "cmake bulunamadı (brew install cmake)"
[ -x "$CMAKE" ] || fail "cmake çalıştırılamıyor: $CMAKE"
PACKAGE="transmission-$VERSION.tar.xz"
URL="https://github.com/$REPO/releases/download/$VERSION/$PACKAGE"
if [ -z "$EXPECTED_SHA256" ]; then
  if [ "$VERSION" = "4.1.5" ]; then
    EXPECTED_SHA256="$DEFAULT_SHA256"
  else
    EXPECTED_SHA256="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/tags/$VERSION" \
      | /usr/bin/python3 -I -c 'import json,sys; n=sys.argv[1]; d=json.load(sys.stdin); print(next((a.get("digest") or "" for a in d["assets"] if a["name"]==n), "").removeprefix("sha256:"))' "$PACKAGE")"
    [ -n "$EXPECTED_SHA256" ] || fail "GitHub $PACKAGE için özet yayımlamamış; --sha256 verin"
  fi
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-transmission-build.XXXXXX")"
cleanup() { if [ "$KEEP_WORK" = 1 ]; then echo "Derleme klasörü: $WORK" >&2; else rm -rf "$WORK"; fi; }
trap cleanup EXIT

mkdir -p "$WORK/download" "$WORK/src"
if [ -n "$TARBALL" ]; then
  [ -f "$TARBALL" ] || fail "Paket bulunamadı: $TARBALL"
  cp "$TARBALL" "$WORK/download/$PACKAGE"
  [ "$(sha256_of "$WORK/download/$PACKAGE")" = "$EXPECTED_SHA256" ] || fail "SHA-256 uyuşmuyor: $TARBALL"
else
  download_release_verified "$REPO" "$VERSION" "$URL" "$WORK/download/$PACKAGE" "$EXPECTED_SHA256"
fi
tar -xJf "$WORK/download/$PACKAGE" -C "$WORK/src" --strip-components 1 || fail "Paket açılamadı"

CMAKE_FLAGS=(
  -DCMAKE_BUILD_TYPE=Release
  "-DCMAKE_OSX_ARCHITECTURES=arm64"
  "-DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN_MACOS"
  "-DCMAKE_OSX_SYSROOT=$SDK"
  "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local;/opt/local"
  -DCMAKE_FIND_USE_PACKAGE_REGISTRY=OFF
  -DCMAKE_FIND_FRAMEWORK=LAST
  -DENABLE_DAEMON=ON -DENABLE_GTK=OFF -DENABLE_QT=OFF -DENABLE_MAC=OFF -DENABLE_CLI=OFF -DENABLE_UTILS=ON
  -DENABLE_TESTS=OFF -DENABLE_NLS=OFF -DINSTALL_DOC=OFF -DINSTALL_WEB=OFF -DREBUILD_WEB=OFF -DRUN_CLANG_TIDY=OFF
  -DENABLE_UTP=ON -DWITH_CRYPTO=ccrypto -DWITH_KQUEUE=ON -DWITH_SYSTEMD=OFF
  -DUSE_SYSTEM_EVENT2=OFF -DUSE_SYSTEM_DEFLATE=OFF -DUSE_SYSTEM_DHT=OFF -DUSE_SYSTEM_MINIUPNPC=OFF
  -DUSE_SYSTEM_NATPMP=OFF -DUSE_SYSTEM_UTP=OFF -DUSE_SYSTEM_B64=OFF -DUSE_SYSTEM_PSL=OFF
)

CLEAN_PATH="$(clean_path)"
log "cmake (arm64)"
env -i PATH="$CLEAN_PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
  "$CMAKE" -S "$WORK/src" -B "$WORK/build" -G "Unix Makefiles" "${CMAKE_FLAGS[@]}" > "$WORK/cmake.log" 2>&1 \
  || { tail -40 "$WORK/cmake.log" >&2; fail "cmake başarısız (günlük: $WORK/cmake.log; --keep-work ile saklayın)"; }
log "make transmission-daemon transmission-create"
env -i PATH="$CLEAN_PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
  "$CMAKE" --build "$WORK/build" --target transmission-daemon transmission-create -j "$(sysctl -n hw.ncpu)" > "$WORK/make.log" 2>&1 \
  || { tail -40 "$WORK/make.log" >&2; fail "derleme başarısız (günlük: $WORK/make.log; --keep-work ile saklayın)"; }

BINARY="$WORK/build/daemon/transmission-daemon"
[ -x "$BINARY" ] || fail "transmission-daemon üretilmedi"
mkdir -p "$WORK/out"
cp "$BINARY" "$WORK/out/transmission-daemon"
strip -x "$WORK/out/transmission-daemon"
DEPS="$(check_arm64_system_only "$WORK/out/transmission-daemon")"
log "Bağımlılıklar: $DEPS"
codesign --force --sign - "$WORK/out/transmission-daemon"
codesign --verify --strict "$WORK/out/transmission-daemon"

VERSION_LINE="$(LC_ALL=C "$WORK/out/transmission-daemon" --version 2>&1 | head -1)"
[[ "$VERSION_LINE" == "transmission-daemon $VERSION "* ]] || fail "Beklenmeyen sürüm: $VERSION_LINE"

CREATE="$WORK/build/utils/transmission-create"
[ -x "$CREATE" ] || fail "transmission-create üretilmedi"
cp "$CREATE" "$WORK/out/transmission-create"
strip -x "$WORK/out/transmission-create"
CREATE_DEPS="$(check_arm64_system_only "$WORK/out/transmission-create")"
log "transmission-create bağımlılıkları: $CREATE_DEPS"
codesign --force --sign - "$WORK/out/transmission-create"
codesign --verify --strict "$WORK/out/transmission-create"
CREATE_LINE="$(LC_ALL=C "$WORK/out/transmission-create" --version 2>&1 | head -1)"
[[ "$CREATE_LINE" == "transmission-create $VERSION "* ]] || fail "Beklenmeyen transmission-create sürümü: $CREATE_LINE"

install_binary "$WORK/out/transmission-daemon" "$DEST" transmission-daemon
install_binary "$WORK/out/transmission-create" "$DEST" transmission-create
cp "$WORK/src/COPYING" "$DEST/COPYING"
# COPYING yalnızca lisans seçimini anlatır; GPL metinleri ve izinli lisanslı üçüncü taraf dosyalarının lisansları ayrıca gelir.
rm -rf "$DEST/licenses"
cp -R "$WORK/src/licenses" "$DEST/licenses"
# licenses/ yalnızca genel metinleri içerir; daemon'a derlenen üçüncü taraf kütüphanelerin telif satırlı lisansları
# third-party/ altına kütüphane adıyla kopyalanır (googletest ve CMake modülleri ikiliye girmez). wildmat kamu malıdır,
# lisans dosyası yoktur. Yeni sürümde liste third-party/ klasörü ve libtransmission/CMakeLists.txt ile karşılaştırılmalı.
mkdir -p "$DEST/licenses/third-party"
for license in "${THIRD_PARTY_LICENSES[@]}"; do
  [ -f "$WORK/src/third-party/$license" ] || fail "Üçüncü taraf lisansı bulunamadı: third-party/$license"
  cp "$WORK/src/third-party/$license" "$DEST/licenses/third-party/${license%%/*}.txt"
done
{
  echo "name=transmission-daemon"
  echo "version=$VERSION"
  echo "url=$URL"
  echo "source=https://github.com/$REPO/tree/$VERSION"
  echo "package_sha256=$EXPECTED_SHA256"
  echo "license=GPL-2.0-only or GPL-3.0-only, with the OpenSSL exception (COPYING)"
  echo "sha256=$(sha256_of "$DEST/transmission-daemon")"
  echo "archs=$(lipo -archs "$DEST/transmission-daemon")"
  echo "min_macos=$MIN_MACOS"
  echo "cmake_flags=${CMAKE_FLAGS[*]}"
  echo "dependencies=$DEPS"
  echo "create_sha256=$(sha256_of "$DEST/transmission-create")"
  echo "create_archs=$(lipo -archs "$DEST/transmission-create")"
  echo "create_dependencies=$CREATE_DEPS"
  echo "built_with=$(xcrun clang --version | head -1); $("$CMAKE" --version | head -1)"
} > "$DEST/SOURCE.txt"

log "Hazır: $DEST/transmission-daemon ($VERSION_LINE; $(lipo -archs "$DEST/transmission-daemon"))"
log "Hazır: $DEST/transmission-create ($CREATE_LINE; $(lipo -archs "$DEST/transmission-create"))"
echo "STATUS=built"
echo "VERSION=$VERSION"
