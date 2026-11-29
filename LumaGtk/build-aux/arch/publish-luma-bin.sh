#!/usr/bin/env bash
# Publish a release's Arch package as luma-bin on the AUR, signing in with
# the key in AUR_SSH_PRIVATE_KEY.
#
# usage: publish-luma-bin.sh PACKAGE VERSION

set -euo pipefail

package="$1"
version="$2"

here="$(dirname "$(readlink -f "$0")")"
aur="$(mktemp -d)"

install -d -m 700 ~/.ssh
install -m 600 /dev/null ~/.ssh/aur
printf '%s\n' "$AUR_SSH_PRIVATE_KEY" > ~/.ssh/aur
echo "aur.archlinux.org ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEuBKrPzbawxA/k2g6NcyV5jmqwJ2s+zpgZGZ7tpLIcN" > ~/.ssh/known_hosts
export GIT_SSH_COMMAND="ssh -i $HOME/.ssh/aur -o IdentitiesOnly=yes"
git clone ssh://aur@aur.archlinux.org/luma-bin.git "$aur"

"$here/update-luma-bin.sh" "$aur" "$package" "$version"

cd "$aur"
git add -A
if git diff --cached --quiet; then
    echo "luma-bin already has this build of ${version}"
    exit 0
fi
pkgrel=$(sed -n 's/^pkgrel=//p' PKGBUILD)
if [ "$pkgrel" = 1 ]; then
    message="Update luma package to ${version}"
else
    message="Rebuild luma package ${version}-${pkgrel}"
fi
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git commit -m "$message"
git push
