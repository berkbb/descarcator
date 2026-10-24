#!/bin/bash
# Motor derleme betiklerinin (build-aria2.sh, build-transmission.sh, fetch-rclone.sh) ortak işlevleri.
# Doğrudan çalıştırılmaz; "source" ile yüklenir.
#
# Kurallar (bkz. .agents/AGENTS.md):
#   - Kaynak paketler ve ikililer yalnızca resmî GitHub sürümlerinden indirilir ve SHA-256 ile doğrulanır.
#   - Her indirilen paket kendi boş klasörüne açılır; betikler o klasörün içinden çalıştırılmaz.
#   - Çıktı evrensel (arm64 + x86_64) olmalı ve yalnızca macOS sistem kütüphanelerine bağlanmalıdır
#     (/usr/lib ve /System/Library/Frameworks). Homebrew ya da /usr/local kütüphanesi kabul edilmez.

MIN_MACOS="${MIN_MACOS:-26.0}"

log() { echo "▸ $*" >&2; }
fail() { echo "HATA: $*" >&2; exit 1; }

# Homebrew ve kullanıcı ortamı derlemeye sızmasın: yalnızca sistem araçları, Xcode derleyicisi ve (gerekirse) cmake.
clean_path() {
  local path="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(xcrun -f clang)")"
  echo "$path"
}

# download URL HEDEF BEKLENEN_SHA256
download_verified() {
  local url="$1" target="$2" expected="$3"
  log "İndiriliyor: $url"
  curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -o "$target" "$url" || fail "İndirilemedi: $url"
  local actual
  actual="$(shasum -a 256 "$target" | awk '{ print $1 }')"
  [ "$actual" = "$expected" ] || fail "SHA-256 uyuşmuyor: $(basename "$target") (beklenen $expected, bulunan $actual)"
  log "SHA-256 doğrulandı: $actual"
}

# Verilen ikilinin evrensel olduğunu ve yalnızca sistem kütüphanelerine bağlandığını denetler; bağımlılıkları yazar.
check_universal_system_only() {
  local binary="$1" archs deps
  archs="$(lipo -archs "$binary")"
  [ "$archs" = "x86_64 arm64" ] || [ "$archs" = "arm64 x86_64" ] || fail "Evrensel ikili değil ($archs): $binary"
  deps="$(otool -L -arch all "$binary" | awk '$0 !~ /:$/ && $1 ~ /^\// { print $1 }' | sort -u)"
  while IFS= read -r dep; do
    [ -z "$dep" ] && continue
    [[ "$dep" == /usr/lib/* || "$dep" == /System/Library/Frameworks/* ]] || fail "Sistem dışı bağımlılık ($binary): $dep"
  done <<<"$deps"
  echo "$deps" | tr '\n' ' ' | sed 's/ $//'
}

# Çıktıyı hedef klasöre atomik olarak koyar.
install_binary() {
  local source="$1" dest_dir="$2" name="$3"
  mkdir -p "$dest_dir"
  cp "$source" "$dest_dir/$name.new"
  chmod 755 "$dest_dir/$name.new"
  mv -f "$dest_dir/$name.new" "$dest_dir/$name"
}

sha256_of() { shasum -a 256 "$1" | awk '{ print $1 }'; }
