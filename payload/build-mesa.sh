#!/bin/sh
# M2582: build Mesa with the Adreno 825 patch on the phone, replacing the
# distribution package.
#
# Why it has to be built locally: ALARM's mesa 26.2.6 device table has no entry
# for the 825 (its libgallium only mentions 704/810/829/830/840/X2-85/X2-90),
# so fd_dev_info() rejects this chip and the loader silently falls back to
# llvmpipe: EGL comes up and the frame rate looks plausible, but nothing runs on
# the GPU. The patch and its reasoning are in mesa/mesa-a825-26.2.6.patch in
# this repository.
#
# Run it on the phone, not on the host. Prerequisites: pacman can install
# packages (either the phone's own network, or the USB install path with the
# host proxy).
#
# Usage:
#     sh /root/arch-bringup/build-mesa.sh            build and install
#     sh /root/arch-bringup/build-mesa.sh --check    only verify the patch applies
set -eu

MESA_VER=${MESA_VER:-26.2.6}
SRC_TAR=${SRC_TAR:-/root/arch-bringup/mesa-$MESA_VER.tar.xz}
PATCH=${PATCH:-/root/arch-bringup/mesa-a825-$MESA_VER.patch}
BUILD=${BUILD:-/root/mesa-build}
PREFIX=${PREFIX:-/usr}

say() { echo "== $*"; }

say 'dependencies'
# Only freedreno and llvmpipe are built, so clang/llvm are not needed (those are
# for radeonsi). base-devel brings gcc/make/pkgconf, meson/ninja are the build
# system, and the python modules are Mesa's code generators (a missing
# python-packaging fails at setup time with "No module named packaging").
pacman -S --needed --noconfirm \
	base-devel llvm meson ninja python-mako python-yaml python-packaging \
	wayland wayland-protocols libdrm libxcb libx11 libxext libxshmfence \
	libxxf86vm libelf libglvnd expat zlib zstd \
	|| { echo 'installing dependencies failed: check the network and the host proxy'; exit 1; }

say 'unpack and patch'
rm -rf "$BUILD"
mkdir -p "$BUILD"
tar -xJf "$SRC_TAR" -C "$BUILD"
cd "$BUILD/mesa-$MESA_VER"
patch -p1 --dry-run <"$PATCH"
patch -p1 <"$PATCH"
if [ "${1:-}" = '--check' ]; then
	say 'the patch applies, stopping (--check)'
	exit 0
fi

say 'meson setup'
# Every relevant option is explicit: no vulkan, no GLX/X11, no llvm, only
#   freedreno  the target GPU
#   llvmpipe   Mesa's own software renderer, as the fallback when the GPU hangs
# Platforms: wayland only, since KDE runs Wayland here and X11 has neither an
# input stack nor a purpose on this board.
meson setup builddir \
	--prefix="$PREFIX" --libdir="$PREFIX/lib" \
	--buildtype=release \
	-Dgallium-drivers=freedreno,llvmpipe \
	-Dvulkan-drivers= \
	-Dplatforms=wayland \
	-Dglx=disabled \
	-Degl=enabled -Dgbm=enabled -Dopengl=true -Dgles1=disabled -Dgles2=enabled \
	-Dllvm=enabled \
	-Dvideo-codecs= \
	-Dshader-cache=enabled \
	-Dvalgrind=disabled

say 'ninja (8 cores, about 10-20 minutes)'
ninja -C builddir -j"$(nproc)"

say 'install'
ninja -C builddir install
ldconfig

say 'check'
# The criterion is not "it installed" but "the process really got freedreno and
# not llvmpipe".
if [ -x /usr/local/bin/eglprobe ]; then
	/usr/local/bin/eglprobe 2>&1 | grep -E 'GL_VENDOR|GL_RENDERER|VERDICT' || true
else
	echo '  (no eglprobe; the next best check is:)'
	echo "  MESA_DEBUG=1 glxinfo -B 2>/dev/null | grep -i 'renderer' || true"
fi
echo
echo 'The renderer must report freedreno / Adreno (TM) 825, never llvmpipe.'
echo 'Any later pacman -Syu that pulls in mesa overwrites this build; re-run this script.'
