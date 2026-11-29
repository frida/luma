#!/usr/bin/env bash
# Print the Depends of the libraries that the ELF files under PKG_DIR
# link and do not bundle, as dpkg-shlibdeps works them out.
#
# usage: deb-depends.sh PKG_DIR
#
#   PKG_DIR - the staged package tree, its DEBIAN directory already made:
#             that is how dpkg-shlibdeps finds the libraries it bundles
#             along their $ORIGIN-relative RUNPATHs.

set -euo pipefail

pkg_dir="$(readlink -f "$1")"

mapfile -t elves < <(find "$pkg_dir" -type f -exec file --mime-type {} + \
    | sed -n 's/: *application\/x-\(sharedlib\|pie-executable\|executable\)$//p')

context="$(mktemp -d)"
trap 'rm -rf "$context"' EXIT
mkdir "$context/debian"
printf 'Source: luma\n\nPackage: luma\nArchitecture: any\n' > "$context/debian/control"

cd "$context"
dpkg-shlibdeps -O "${elves[@]}" | sed -n 's/^shlibs:Depends=//p'
