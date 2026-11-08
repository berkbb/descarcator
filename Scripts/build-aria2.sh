#!/bin/bash
# aria2'yi resmî kaynak paketinden (github.com/aria2/aria2) derleyip Vendor/aria2/ altına evrensel (arm64 + x86_64),
# yalnızca macOS sistem kütüphanelerine bağlı bir "aria2c" olarak koyar. Descarcator aria2'yi bağlamaz (link etmez);
# ayrı bir süreç olarak çalıştırır ve yerel JSON-RPC ile yönetir.
#
# Kullanım: build-aria2.sh [--version 1.37.0] [--sha256 ÖZET] [--tarball DOSYA] [--dest DIR] [--keep-work]
#   --version SÜRÜM  Derlenecek sürüm (varsayılan: 1.37.0)
#   --sha256 ÖZET    Kaynak paketin beklenen SHA-256'sı (varsayılan sürüm için betikte sabittir)
#   --tarball DOSYA  İndirmek yerine, doğrulanmış bir aria2-X.tar.xz paketinden derle
#   --dest DIR       Çıktı klasörü (varsayılan: Vendor/aria2)
#   --keep-work      Derleme klasörünü silme (hata ayıklamak için)
#
# Özellikler: HTTP(S) ve FTP (TLS: macOS AppleTLS), Metalink (macOS libexpat), BitTorrent (özetler: CommonCrypto),
# gzip (macOS zlib). Dış bağımlılık gerektiren SFTP (libssh2), c-ares, sqlite3 (Firefox çerezleri) ve gettext kapalıdır;
# SFTP bağlantıları rclone ile yapılır.
#
# x86_64 çapraz derlenir (--host): macOS 27'de Rosetta olmayabilir, configure'ün deneme programları x86_64 olarak
# çalıştırılamaz. Önce yerel (arm64) configure çalışır, sonuçları önbelleğe yazılır; x86_64 aynı önbelleği kullanır.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=engine-common.sh
source "$ROOT/Scripts/engine-common.sh"

REPO_URL="https://github.com/aria2/aria2"
VERSION="1.37.0"
# aria2 GitHub sürüm sayfası özet yayımlamaz; bu değer Homebrew'un aria2 formülündeki özetle çapraz doğrulanmıştır.
DEFAULT_SHA256="60a420ad7085eb616cb6e2bdf0a7206d68ff3d37fb5a956dc44242eb2f79b66b"
EXPECTED_SHA256=""
DEST="$ROOT/Vendor/aria2"
KEEP_WORK=0
TARBALL=""
CONFIGURE_FLAGS=(
  --disable-nls --disable-dependency-tracking --enable-silent-rules
  --with-appletls --without-openssl --without-gnutls --without-libnettle --without-libgmp --without-libgcrypt
  --without-libssh2 --without-libcares --without-sqlite3 --without-libxml2 --with-libexpat --with-libz
  --without-libuv --without-tcmalloc --without-jemalloc
)

while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --sha256) EXPECTED_SHA256="$2"; shift 2 ;;
    --tarball) TARBALL="$2"; shift 2 ;;
    --dest) DEST="$2"; shift 2 ;;
    --keep-work) KEEP_WORK=1; shift ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Bilinmeyen seçenek: $1" >&2; exit 2 ;;
  esac
done
if [ -z "$EXPECTED_SHA256" ]; then
  [ "$VERSION" = "1.37.0" ] || fail "aria2 $VERSION için --sha256 verilmeli (GitHub bu sürüm için özet yayımlamıyor)"
  EXPECTED_SHA256="$DEFAULT_SHA256"
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-aria2-build.XXXXXX")"
cleanup() { if [ "$KEEP_WORK" = 1 ]; then echo "Derleme klasörü: $WORK" >&2; else rm -rf "$WORK"; fi; }
trap cleanup EXIT

PACKAGE="aria2-$VERSION.tar.xz"
URL="$REPO_URL/releases/download/release-$VERSION/$PACKAGE"
mkdir -p "$WORK/download" "$WORK/src"
if [ -n "$TARBALL" ]; then
  [ -f "$TARBALL" ] || fail "Paket bulunamadı: $TARBALL"
  cp "$TARBALL" "$WORK/download/$PACKAGE"
  [ "$(sha256_of "$WORK/download/$PACKAGE")" = "$EXPECTED_SHA256" ] || fail "SHA-256 uyuşmuyor: $TARBALL"
else
  download_release_verified "aria2/aria2" "release-$VERSION" "$URL" "$WORK/download/$PACKAGE" "$EXPECTED_SHA256"
fi
tar -xJf "$WORK/download/$PACKAGE" -C "$WORK/src" --strip-components 1 || fail "Paket açılamadı"

CLEAN_PATH="$(clean_path)"

build_arch() {
  local arch="$1" host_flags=("${@:2}")
  local dir="$WORK/build-$arch"
  cp -R "$WORK/src" "$dir"
  log "[$arch] configure"
  (
    cd "$dir"
    # zlib için pkg-config yoktur: PKG_CHECK_MODULES ortam değişkenleriyle sistem zlib'ine yönlendirilir.
    env -i PATH="$CLEAN_PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
      CC="clang -arch $arch" CXX="clang++ -arch $arch" \
      CFLAGS="-O2 -mmacosx-version-min=$MIN_MACOS -isysroot $SDK" \
      CXXFLAGS="-O2 -mmacosx-version-min=$MIN_MACOS -isysroot $SDK" \
      LDFLAGS="-mmacosx-version-min=$MIN_MACOS -isysroot $SDK" \
      ZLIB_CFLAGS=" " ZLIB_LIBS="-lz" EXPAT_CFLAGS=" " EXPAT_LIBS="-lexpat" \
      PKG_CONFIG=/usr/bin/false \
      ./configure "${CONFIGURE_FLAGS[@]}" "${host_flags[@]}" > "$WORK/configure-$arch.log" 2>&1 \
      || { tail -40 "$WORK/configure-$arch.log" >&2; exit 1; }
    log "[$arch] make"
    env -i PATH="$CLEAN_PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
      make -j"$(sysctl -n hw.ncpu)" > "$WORK/make-$arch.log" 2>&1 \
      || { tail -40 "$WORK/make-$arch.log" >&2; exit 1; }
  ) || fail "[$arch] derleme başarısız (günlük: $WORK/*-$arch.log; --keep-work ile saklayın)"
  [ "$(lipo -archs "$dir/src/aria2c")" = "$arch" ] || fail "[$arch] beklenmeyen mimari: $(lipo -archs "$dir/src/aria2c")"
}

build_arch arm64 --cache-file="$WORK/arm64.cache"
grep -v -E '^(ac_cv_env_|ac_cv_host|ac_cv_build|ac_cv_target|ac_cv_prog_c|ac_cv_prog_cxx|ac_cv_c_compiler|ac_cv_cxx_compiler|ac_cv_objext|ac_cv_exeext)' \
  "$WORK/arm64.cache" > "$WORK/x86_64.cache"
build_arch x86_64 --host=x86_64-apple-darwin --build=aarch64-apple-darwin --cache-file="$WORK/x86_64.cache"

log "lipo -create"
mkdir -p "$WORK/out"
lipo -create "$WORK/build-arm64/src/aria2c" "$WORK/build-x86_64/src/aria2c" -output "$WORK/out/aria2c"
strip -x "$WORK/out/aria2c"
chmod 755 "$WORK/out/aria2c"
DEPS="$(check_universal_system_only "$WORK/out/aria2c")"
log "Bağımlılıklar: $DEPS"
codesign --force --sign - "$WORK/out/aria2c"
codesign --verify --strict "$WORK/out/aria2c"

# Çıktı bir kez okunur (pipefail altında "| grep -q" SIGPIPE ile başarısız sayılabilir).
VERSION_TEXT="$(LC_ALL=C "$WORK/out/aria2c" --version)"
VERSION_LINE="$(head -1 <<<"$VERSION_TEXT")"
[ "$VERSION_LINE" = "aria2 version $VERSION" ] || fail "Derlenen sürüm beklenenden farklı: $VERSION_LINE"
for feature in BitTorrent HTTPS Metalink "Message Digest"; do
  grep -q "$feature" <<<"$VERSION_TEXT" || fail "$feature desteği derlenmemiş"
done

install_binary "$WORK/out/aria2c" "$DEST" aria2c
cp "$WORK/src/COPYING" "$DEST/COPYING"
cp "$WORK/src/NEWS" "$DEST/NEWS"
{
  echo "name=aria2"
  echo "version=$VERSION"
  echo "url=$URL"
  echo "source=$REPO_URL/tree/release-$VERSION"
  echo "package_sha256=$EXPECTED_SHA256"
  echo "license=GPL-2.0-or-later with OpenSSL exception (COPYING)"
  echo "sha256=$(sha256_of "$DEST/aria2c")"
  echo "archs=$(lipo -archs "$DEST/aria2c")"
  echo "min_macos=$MIN_MACOS"
  echo "configure_flags=${CONFIGURE_FLAGS[*]}"
  echo "configure_flags_x86_64_extra=--host=x86_64-apple-darwin --build=aarch64-apple-darwin"
  echo "features=$(grep -i '^Enabled Features:' <<<"$VERSION_TEXT" | sed 's/^Enabled Features: //')"
  echo "dependencies=$DEPS"
  echo "built_with=$(xcrun clang --version | head -1)"
} > "$DEST/SOURCE.txt"

log "Hazır: $DEST/aria2c ($VERSION_LINE; $(lipo -archs "$DEST/aria2c"))"
echo "STATUS=built"
echo "VERSION=$VERSION"
