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

# verify_sha256 DOSYA BEKLENEN_SHA256
verify_sha256() {
  local target="$1" expected="$2" actual
  actual="$(shasum -a 256 "$target" | awk '{ print $1 }')"
  [ "$actual" = "$expected" ] || fail "SHA-256 uyuşmuyor: $(basename "$target") (beklenen $expected, bulunan $actual)"
  log "SHA-256 doğrulandı: $actual"
}

# download URL HEDEF BEKLENEN_SHA256
download_verified() {
  local url="$1" target="$2" expected="$3"
  log "İndiriliyor: $url"
  curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -o "$target" "$url" || fail "İndirilemedi: $url"
  verify_sha256 "$target" "$expected"
}

# github_asset_api_url DEPO ETİKET DOSYA_ADI: sürüm dosyasının GitHub API adresi
# (api.github.com/repos/<depo>/releases/assets/<id>); yalnızca aynı deponun adresiyse yazılır, yoksa boş.
github_asset_api_url() {
  local repo="$1" tag="$2" name="$3" url
  url="$(curl -fsSL --proto '=https' --tlsv1.2 --max-time 30 -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$repo/releases/tags/$tag" 2>/dev/null \
    | /usr/bin/python3 -I -c 'import json,sys; n=sys.argv[1]; d=json.load(sys.stdin); print(next((a.get("url") or "" for a in d.get("assets", []) if a.get("name")==n), ""))' "$name" 2>/dev/null || true)"
  case "$url" in "https://api.github.com/repos/$repo/releases/assets/"*) echo "$url" ;; *) echo "" ;; esac
}

# download_release_file DEPO ETİKET URL HEDEF: GitHub sürüm dosyasını indirir. github.com'un
# releases/download ucu yanıt vermezse (08.11.2026: Frankfurt ucu her depo için 504 verirken API çalışıyordu) aynı dosya
# GitHub API'nin asset adresinden "application/octet-stream" ile iner; adres yalnızca aynı deponun olabilir.
download_release_file() {
  local repo="$1" tag="$2" url="$3" target="$4" api_url
  log "İndiriliyor: $url"
  if curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -o "$target" "$url"; then return 0; fi
  case "$url" in "https://github.com/$repo/releases/download/"*) ;; *) fail "İndirilemedi: $url" ;; esac
  api_url="$(github_asset_api_url "$repo" "$tag" "$(basename "$url")")"
  [ -n "$api_url" ] || fail "İndirilemedi: $url"
  log "github.com indirme adresi yanıt vermedi; GitHub API asset adresinden deneniyor: $api_url"
  curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -H "Accept: application/octet-stream" -o "$target" "$api_url" \
    || fail "İndirilemedi: $url"
}

# download_release_verified DEPO ETİKET URL HEDEF BEKLENEN_SHA256: download_release_file + SHA-256 doğrulaması
# (özet hangi adresten inerse insin aynı şekilde denetlenir).
download_release_verified() {
  download_release_file "$1" "$2" "$3" "$4"
  verify_sha256 "$4" "$5"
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
