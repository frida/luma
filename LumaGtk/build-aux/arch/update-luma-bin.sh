#!/usr/bin/env bash
# Point a checkout of the luma-bin AUR package at a release's Arch package,
# taking its dependencies from that package. Rebuilding a release bumps
# pkgrel; a new release starts it over.
#
# usage: update-luma-bin.sh AUR_DIR PACKAGE VERSION

set -euo pipefail

aur="$(readlink -f "$1")"
package="$(readlink -f "$2")"
version="$3"

here="$(dirname "$(readlink -f "$0")")"

sha256=$(sha256sum "$package" | cut -d ' ' -f 1)
published_pkgver=$(sed -n 's/^\tpkgver = //p' "$aur/.SRCINFO")
published_pkgrel=$(sed -n 's/^\tpkgrel = //p' "$aur/.SRCINFO")
published_sha256=$(sed -n 's/^\tsha256sums = //p' "$aur/.SRCINFO")
if [ "$published_pkgver" != "$version" ]; then
    pkgrel=1
elif [ "$published_sha256" = "$sha256" ]; then
    pkgrel=$published_pkgrel
else
    pkgrel=$((published_pkgrel + 1))
fi
depends=$(tar --zstd -xOf "$package" .PKGINFO | sed -n 's/^depend = //p' | LC_ALL=C sort | sed "s/.*/  '&'/")

pkgbuild=$(< "$here/luma-bin.PKGBUILD.in")
pkgbuild=${pkgbuild/@PKGVER@/$version}
pkgbuild=${pkgbuild/@PKGREL@/$pkgrel}
pkgbuild=${pkgbuild/@DEPENDS@/$depends}
pkgbuild=${pkgbuild/@SHA256@/$sha256}
printf '%s\n' "$pkgbuild" > "$aur/PKGBUILD"
cp "$here/luma.install" "$aur/"

docker run --rm --user "$(id -u):$(id -g)" -v "$aur:/pkg" -w /pkg archlinux:latest \
    makepkg --printsrcinfo > "$aur/.SRCINFO"
