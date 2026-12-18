#!/usr/bin/env bash
# Build OpenOCD (WCH v2.13 reconstruction) and stage a PlatformIO package
# (tool-openocd-riscv-wch layout) for one target.
#
#   contrib/pio/build.sh <linux-x64|windows-x86|darwin-x64|darwin-arm64>
#
# Environment:
#   PKG_VERSION  package.json version (default 2.1300.<yymmdd>)
#   OCD_CFLAGS   compiler flags for OpenOCD (default "-O2 -g")
#   JOBS         parallel make jobs (default: number of CPUs)
#
# libusb and hidapi are built from source and linked statically, so the
# package contains a single self-contained executable. Windows builds are
# 32-bit like WCH's own: wlinke.c talks to the WCH-Link through WCH's
# WCHLinkDLL.DLL, which only exists as a 32-bit DLL (installed with the
# WCH-Link driver, not part of this package).
set -euo pipefail

TARGET=${1:?usage: $0 <linux-x64|windows-x86|darwin-x64|darwin-arm64>}
SRC=$(cd "$(dirname "$0")/../.." && pwd)
WORK=${WORK:-$SRC/build-pio/$TARGET}
DEPS=$WORK/deps
OUT=${OUT:-$SRC/dist}
PKG_VERSION=${PKG_VERSION:-2.1300.$(date -u +%y%m%d)}
OCD_CFLAGS=${OCD_CFLAGS:-"-O2 -g"}
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu)}

LIBUSB_VER=1.0.27
HIDAPI_VER=0.10.1

HOST_ARGS=()
EXE=openocd
LDFLAGS_EXTRA=""
case "$TARGET" in
  linux-x64)
    SYSTEM='"linux_x86_64"'
    LIBUSB_ARGS=(--disable-udev)
    ;;
  windows-x86)
    SYSTEM='"windows_x86", "windows_amd64"'
    HOST_ARGS=(--host=i686-w64-mingw32)
    LIBUSB_ARGS=()
    EXE=openocd.exe
    LDFLAGS_EXTRA="-static -static-libgcc"
    ;;
  darwin-x64|darwin-arm64)
    [ "$TARGET" = darwin-x64 ] && ARCH=x86_64 || ARCH=arm64
    [ "$TARGET" = darwin-x64 ] && SYSTEM='"darwin_x86_64"' || SYSTEM='"darwin_arm64"'
    export MACOSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-11.0}
    export CC="clang -arch $ARCH"
    [ "$(uname -m)" != "$ARCH" ] && HOST_ARGS=(--host=$ARCH-apple-darwin)
    LIBUSB_ARGS=()
    ;;
  *) echo "unknown target $TARGET" >&2; exit 1 ;;
esac

mkdir -p "$WORK" "$DEPS" "$OUT"
fetch() { [ -f "$WORK/$2" ] || curl -fsSL -o "$WORK/$2" "$1"; }

# --- libusb (static) ---
if [ ! -f "$DEPS/lib/libusb-1.0.a" ]; then
  fetch "https://github.com/libusb/libusb/releases/download/v$LIBUSB_VER/libusb-$LIBUSB_VER.tar.bz2" libusb.tar.bz2
  rm -rf "$WORK/libusb-$LIBUSB_VER"; tar -C "$WORK" -xjf "$WORK/libusb.tar.bz2"
  (cd "$WORK/libusb-$LIBUSB_VER" &&
   ./configure "${HOST_ARGS[@]}" --prefix="$DEPS" --enable-static --disable-shared "${LIBUSB_ARGS[@]}" &&
   make -j"$JOBS" && make install)
fi

# --- hidapi (static; CMSIS-DAP and the WCH-LinkE DAP mode) ---
if ! ls "$DEPS"/lib/libhidapi*.a >/dev/null 2>&1; then
  fetch "https://github.com/libusb/hidapi/archive/refs/tags/hidapi-$HIDAPI_VER.tar.gz" hidapi.tar.gz
  rm -rf "$WORK/hidapi-hidapi-$HIDAPI_VER"; tar -C "$WORK" -xzf "$WORK/hidapi.tar.gz"
  (cd "$WORK/hidapi-hidapi-$HIDAPI_VER" && ./bootstrap &&
   PKG_CONFIG_PATH="$DEPS/lib/pkgconfig" ./configure "${HOST_ARGS[@]}" --prefix="$DEPS" --enable-static --disable-shared &&
   make -j"$JOBS" && make install)
fi

# --- OpenOCD ---
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"
export PKG_CONFIG="pkg-config --static"
(cd "$SRC" && { [ -f configure ] || ./bootstrap nosubmodule; })
mkdir -p "$WORK/openocd"
cd "$WORK/openocd"
if [ ! -f Makefile ]; then
  "$SRC/configure" "${HOST_ARGS[@]}" --prefix=/ \
    CFLAGS="$OCD_CFLAGS" LDFLAGS="$LDFLAGS_EXTRA" \
    --disable-werror --disable-doxygen-html --disable-doxygen-pdf \
    --enable-wlinke --enable-cmsis-dap --enable-internal-jimtcl
fi
make -j"$JOBS"

# --- stage package ---
PKG=$WORK/package
rm -rf "$PKG"; mkdir -p "$PKG/bin" "$PKG/contrib"
cp src/$EXE "$PKG/bin/"
case "$TARGET" in windows-*) i686-w64-mingw32-strip "$PKG/bin/$EXE" ;; darwin-*) strip "$PKG/bin/$EXE" ;; *) strip "$PKG/bin/$EXE" ;; esac
cp "$SRC"/contrib/pio/cfg/*.cfg "$PKG/bin/"
cp -R "$SRC/tcl" "$PKG/scripts"
cp "$SRC/contrib/60-openocd.rules" "$SRC/contrib/pio/50-wch.rules" "$PKG/contrib/"
cp "$SRC/COPYING" "$PKG/"
cp -R "$SRC/LICENSES" "$PKG/"
REV=$(cd "$SRC" && git rev-parse --short HEAD 2>/dev/null || echo unknown)
cat > "$PKG/package.json" <<EOF
{
  "name": "tool-openocd-riscv-wch",
  "version": "$PKG_VERSION",
  "description": "OpenOCD with WCH-LinkE support, community build of the reconstructed WCH OpenOCD v2.13 source ($REV)",
  "keywords": ["tools", "debugger", "debug server", "uploader", "risc-v", "wch"],
  "homepage": "https://github.com/Community-PIO-CH32V/wch-openocd",
  "license": "GPL-2.0-or-later",
  "system": [$SYSTEM],
  "repository": {
    "type": "git",
    "url": "https://github.com/Community-PIO-CH32V/wch-openocd"
  }
}
EOF
cat > "$PKG/README.md" <<EOF
# tool-openocd-riscv-wch ($TARGET)

OpenOCD with WCH-Link / WCH-LinkE support, built from
https://github.com/Community-PIO-CH32V/wch-openocd at $REV.
The source is a reconstruction of WCH OpenOCD v2.13, see that repository.
License: GPL-2.0-or-later (see COPYING and LICENSES/).
EOF
case "$TARGET" in
  windows-*) cat >> "$PKG/README.md" <<'EOF'

The WCH-Link (RV mode) is accessed through WCHLinkDLL.DLL, which is installed
together with the WCH-Link USB driver (WCH-LinkUtility / MounRiver Studio).
EOF
  ;;
  linux-*) cat >> "$PKG/README.md" <<'EOF'

Install the udev rules from contrib/ (50-wch.rules, 60-openocd.rules) into
/etc/udev/rules.d/ to use the probe without root.
EOF
  ;;
esac

NAME=tool-openocd-riscv-wch-$TARGET-$PKG_VERSION
(cd "$PKG" && tar --format=ustar -czf "$OUT/$NAME.tar.gz" .)
echo "built $OUT/$NAME.tar.gz"
"$PKG/bin/$EXE" --version 2>&1 | head -1 || true
