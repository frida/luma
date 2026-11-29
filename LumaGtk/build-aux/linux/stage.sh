#!/usr/bin/env bash
# Stage a /usr tree ready for rpmbuild, dpkg-deb and makepkg.
#
# usage: stage.sh STAGE_DIR BINARY FRIDA_LIBDIR PHARO_LIBDIR [SWIFT_LIBDIR LIBXML2]
#
#   STAGE_DIR     - directory to populate with the installable /usr tree
#   BINARY        - path to the freshly built LumaGtk executable. The
#                   SwiftPM *.resources bundles are picked up from the
#                   same build directory.
#   FRIDA_LIBDIR  - directory holding libfrida-core-1.0.so.* and frida-1.0/
#   PHARO_LIBDIR  - directory holding libPharoVMCore.so and the plugins the
#                   VM dlopens beside it. No distribution packages a Pharo
#                   VM, so the whole of it ships with the app.
#   SWIFT_LIBDIR  - optional; directory holding the Swift runtime .so files
#                   (usually .../lib/swift/linux). Pass when the host
#                   distro doesn't ship a compatible Swift runtime and we
#                   need to bundle our own.
#   LIBXML2       - optional; libxml2 .so to ship beside libFoundationXML;
#                   renamed to libxml2.so.2 so the legacy SONAME the Swift
#                   runtime expects keeps resolving regardless of host ABI
#                   bumps. Omit when the host distro already provides a
#                   matching libxml2.so.2 (declared via package Depends).

set -euo pipefail

stage="$1"
exe="$2"
frida_libdir="$3"
pharo_libdir="$4"
swift_libdir="${5:-}"
libxml2="${6:-}"

here="$(dirname "$(readlink -f "$0")")"
lumagtk_root="$(readlink -f "$here/../..")"
build_dir="$(dirname "$(readlink -f "$exe")")"

luma_lib="$stage/usr/lib/luma"
stage_dirs=("$stage/usr/bin" \
            "$stage/usr/share/applications" \
            "$stage/usr/share/mime/packages" \
            "$luma_lib")
if [ -n "$swift_libdir" ]; then
    stage_dirs+=("$luma_lib/swift")
fi
install -d "${stage_dirs[@]}"

# Install the real binary under /usr/lib/luma so the SwiftPM .resources
# bundles that Bundle.module looks up via /proc/self/exe can sit beside
# it without cluttering /usr/bin. /usr/bin/luma becomes a relative
# symlink, which /proc/self/exe resolves to the real path.
install -m755 "$exe" "$luma_lib/luma"
ln -sf ../lib/luma/luma "$stage/usr/bin/luma"

for bundle in "$build_dir"/*.resources; do
    [ -d "$bundle" ] || continue
    cp -a "$bundle" "$luma_lib/"
done

cp -P "$frida_libdir"/libfrida-core-1.0.so* "$luma_lib/"
rsync -aL --exclude='frida-gadget*' "$frida_libdir/frida-1.0/" "$luma_lib/frida-1.0/"

cp -P "$pharo_libdir"/*.so* "$luma_lib/"
pharo_libs=()
for so in "$pharo_libdir"/*.so*; do
    staged="$luma_lib/$(basename "$so")"
    if [ -f "$staged" ] && [ ! -L "$staged" ]; then
        pharo_libs+=("$staged")
    fi
done

if [ -n "$swift_libdir" ]; then
    for so in "$swift_libdir"/*.so; do
        case "$(basename "$so")" in
            libXCTest.so|libTesting.so|lib_Testing_Foundation.so) continue ;;
        esac
        cp -P "$so" "$luma_lib/swift/"
    done
    if [ -n "$libxml2" ]; then
        install -m644 "$libxml2" "$luma_lib/swift/libxml2.so.2"
    fi
fi

strip --strip-unneeded "$luma_lib/luma"
find "$luma_lib" -name '*.so*' -type f -exec strip --strip-unneeded {} +

if [ -n "$swift_libdir" ]; then
    patchelf --set-rpath '$ORIGIN:$ORIGIN/swift' "$luma_lib/luma"
else
    patchelf --set-rpath '$ORIGIN' "$luma_lib/luma"
fi
# The VM's libraries alone: a plugin that links another resolves it by
# soname along its own path, while frida-core finds its assets by locating
# itself among the mapped modules, and no longer recognizes the mapping
# once patchelf has moved its segments about.
patchelf --set-rpath '$ORIGIN' "${pharo_libs[@]}"
for so in "$luma_lib/frida-1.0"/*/*.so; do
    patchelf --set-rpath '$ORIGIN/../..' "$so"
done

install -Dm644 "$lumagtk_root/Data/re.frida.Luma.desktop" "$stage/usr/share/applications/re.frida.Luma.desktop"
install -Dm644 "$lumagtk_root/Data/re.frida.Luma.xml" "$stage/usr/share/mime/packages/re.frida.Luma.xml"
for size in 32 48 64 128 256 512; do
    install -Dm644 "$lumagtk_root/Data/icons/hicolor/${size}x${size}/apps/re.frida.Luma.png" \
                   "$stage/usr/share/icons/hicolor/${size}x${size}/apps/re.frida.Luma.png"
done
