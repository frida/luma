#!/usr/bin/env bash
# Print the packages owning the libraries that the ELF files under STAGE_DIR
# link and do not bundle.
#
# usage: linked-depends.sh STAGE_DIR

set -euo pipefail

stage="$1"

mapfile -t elves < <(find "$stage" -type f -exec file --mime-type {} + \
    | sed -n 's/: *application\/x-\(sharedlib\|pie-executable\|executable\)$//p')
dynamic=$(readelf --dynamic "${elves[@]}")
needed=$(sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p' <<< "$dynamic" | sort -u)
bundled=$( (sed -n 's/.*(SONAME).*\[\(.*\)\]$/\1/p' <<< "$dynamic"; printf '%s\n' "${elves[@]##*/}") | sort -u)

comm -23 <(echo "$needed") <(echo "$bundled") \
    | sed 's|^|/usr/lib/|' \
    | xargs pacman -Qqo \
    | sort -u
