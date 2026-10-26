#!/bin/bash
# GPL'nin istediği "karşılık gelen kaynak" paketini hazırlar: aria2 ve Transmission ikililerinin derlendiği değiştirilmemiş
# resmî kaynak paketleri, onları derleyen betikler ve SOURCE.txt kayıtları tek bir .tar.gz olarak DMG'nin yanına konur.
# DMG ile aynı yerden dağıtıldığında depo private olsa bile kaynak koşulu karşılanır (GPLv2 §3, GPLv3 §6(d)).
#
# Kullanım: package-engine-sources.sh [ÇIKTI_KLASÖRÜ]   (varsayılan: dist)
#   Kaynak paketler Vendor/<motor>/SOURCE.txt'teki url ve package_sha256 ile indirilip doğrulanır ve build/engine-sources/
#   altında saklanır; sonraki çalıştırmalar ağa çıkmaz.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=engine-common.sh
source "$ROOT/Scripts/engine-common.sh"

case "${1:-}" in
  -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac
DIST="${1:-$ROOT/dist}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Support/Info.plist")"
NAME="Descarcator-$VERSION-engine-sources"
CACHE="$ROOT/build/engine-sources"

# source_value MOTOR ANAHTAR: Vendor/<motor>/SOURCE.txt içindeki "anahtar=değer" satırının değeri.
source_value() { awk -v key="$2" 'index($0, key "=") == 1 { print substr($0, length(key) + 2); exit }' "$ROOT/Vendor/$1/SOURCE.txt"; }

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/descarcator-sources.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
OUT="$STAGING/$NAME"
mkdir -p "$OUT/Scripts" "$CACHE"

REBUILD=()
for engine in aria2 transmission; do
  url="$(source_value "$engine" url)"
  sha="$(source_value "$engine" package_sha256)"
  version="$(source_value "$engine" version)"
  [ -n "$url" ] && [ -n "$sha" ] && [ -n "$version" ] || fail "Vendor/$engine/SOURCE.txt içinde url, package_sha256 ya da version yok"
  package="$(basename "$url")"
  if [ ! -f "$CACHE/$package" ] || [ "$(sha256_of "$CACHE/$package")" != "$sha" ]; then
    download_verified "$url" "$CACHE/$package.download" "$sha"
    mv -f "$CACHE/$package.download" "$CACHE/$package"
  else
    log "Önbellekten: $package (SHA-256 doğrulandı)"
  fi
  mkdir -p "$OUT/$engine"
  cp "$CACHE/$package" "$ROOT/Vendor/$engine/SOURCE.txt" "$ROOT/Vendor/$engine/COPYING" "$OUT/$engine/"
  REBUILD+=("  ./Scripts/build-$engine.sh --version $version --sha256 $sha \\
      --tarball $engine/$package --dest out/$engine")
done
[ -d "$ROOT/Vendor/transmission/licenses" ] && cp -R "$ROOT/Vendor/transmission/licenses" "$OUT/transmission/licenses"
mkdir -p "$OUT/rclone"
cp "$ROOT/Vendor/rclone/SOURCE.txt" "$ROOT/Vendor/rclone/COPYING" "$OUT/rclone/"
cp "$ROOT/Scripts/engine-common.sh" "$ROOT/Scripts/build-aria2.sh" "$ROOT/Scripts/build-transmission.sh" \
  "$ROOT/Scripts/fetch-rclone.sh" "$OUT/Scripts/"
cp "$ROOT/LICENSE" "$OUT/LICENSE"

cat > "$OUT/README.txt" <<EOF
Descarcator $VERSION - engine sources

This archive is the complete corresponding source for the aria2 and Transmission programs inside Descarcator $VERSION
(Descarcator.app/Contents/MacOS/aria2c, transmission-daemon and transmission-create), as the GNU General Public License
requires. They are built from the unmodified upstream release packages in this archive.

  aria2/          upstream source package, license (COPYING) and build record (SOURCE.txt)
  transmission/   upstream source package, license (COPYING, licenses/) and build record (SOURCE.txt)
  rclone/         rclone is MIT-licensed; SOURCE.txt names the official release binaries that were merged
  Scripts/        the scripts that built the bundled engines (GPL-3.0-or-later, see LICENSE)

SOURCE.txt lists the download URL, the package SHA-256, the exact configure or CMake flags, the SHA-256 of the
bundled binary and its dependencies.

To rebuild the engines on macOS 26 or later with Xcode (Transmission also needs CMake), run from this folder:

$(printf '%s\n' "${REBUILD[@]}")
EOF

mkdir -p "$DIST"
rm -f "$DIST/$NAME.tar.gz"
COPYFILE_DISABLE=1 tar --no-mac-metadata -czf "$DIST/$NAME.tar.gz" -C "$STAGING" "$NAME"
log "Hazır: $DIST/$NAME.tar.gz"
