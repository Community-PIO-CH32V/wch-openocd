#!/usr/bin/env bash
# Build WCH's OpenOCD and stage a PlatformIO package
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
# package contains a single self-contained executable that only needs
# libraries every OS install has (checked at the end). Windows builds are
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
LIBUSB_ARGS=()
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
    EXE=openocd.exe
    LDFLAGS_EXTRA="-static -static-libgcc"
    ;;
  darwin-x64|darwin-arm64)
    [ "$TARGET" = darwin-x64 ] && ARCH=x86_64 || ARCH=arm64
    [ "$TARGET" = darwin-x64 ] && SYSTEM='"darwin_x86_64"' || SYSTEM='"darwin_arm64"'
    export MACOSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-11.0}
    export CC="clang -arch $ARCH"
    [ "$(uname -m)" != "$ARCH" ] && HOST_ARGS=(--host=$ARCH-apple-darwin)
    # the static libusb needs these; its libusb-1.0.pc does not list Security
    LDFLAGS_EXTRA="-framework IOKit -framework CoreFoundation -framework Security"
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
   ./configure ${HOST_ARGS[@]+"${HOST_ARGS[@]}"} --prefix="$DEPS" --enable-static --disable-shared ${LIBUSB_ARGS[@]+"${LIBUSB_ARGS[@]}"} &&
   make -j"$JOBS" && make install)
fi

# --- hidapi (static; CMSIS-DAP and the WCH-LinkE DAP mode) ---
if ! ls "$DEPS"/lib/libhidapi*.a >/dev/null 2>&1; then
  fetch "https://github.com/libusb/hidapi/archive/refs/tags/hidapi-$HIDAPI_VER.tar.gz" hidapi.tar.gz
  rm -rf "$WORK/hidapi-hidapi-$HIDAPI_VER"; tar -C "$WORK" -xzf "$WORK/hidapi.tar.gz"
  # hidapi 0.10.1 sets AC_CONFIG_MACRO_DIR twice (lines 14 and 16), which
  # autoconf >= 2.70 rejects; drop the second one
  awk '/^AC_CONFIG_MACRO_DIR/ { if (seen++) next } { print }' \
    "$WORK/hidapi-hidapi-$HIDAPI_VER/configure.ac" > "$WORK/configure.ac.tmp"
  mv "$WORK/configure.ac.tmp" "$WORK/hidapi-hidapi-$HIDAPI_VER/configure.ac"
  (cd "$WORK/hidapi-hidapi-$HIDAPI_VER" && ./bootstrap &&
   PKG_CONFIG_PATH="$DEPS/lib/pkgconfig" ./configure ${HOST_ARGS[@]+"${HOST_ARGS[@]}"} --prefix="$DEPS" --enable-static --disable-shared &&
   make -j"$JOBS" && make install)
  # Linux: use the libusb backend instead of hidraw, so the binary does not
  # depend on libudev.so (OpenOCD's configure would prefer hidapi-hidraw).
  case "$TARGET" in linux-*) rm -f "$DEPS"/lib/libhidapi-hidraw.* "$DEPS"/lib/pkgconfig/hidapi-hidraw.pc ;; esac
fi

# --- OpenOCD ---
# Adapter set as in WCH's own Linux build (CH347 is not buildable from this
# source, ch347.c is missing from Makefile.am), plus J-Link via the internal
# libjaylink.
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"
export PKG_CONFIG="pkg-config --static"
(cd "$SRC" && { [ -f configure ] || ./bootstrap nosubmodule; })
# The source comes with WCH's generated autotools files (configure,
# Makefile.in, doc/openocd.info). A git checkout gives every file the
# checkout time in no particular order, so make would re-run aclocal and
# automake (only works with exactly WCH's automake 1.16) and rewrite tracked
# files. Put the timestamps back in dependency order: inputs, aclocal.m4,
# generated files, doc output.
fix_stamps() {
  (cd "$1" &&
   find . -path ./.git -prune -o \( -name configure.ac -o -name Makefile.am -o \
     \( -name '*.m4' ! -name aclocal.m4 \) -o \( -name '*.texi' ! -name version.texi \) \) \
     -exec touch -t 200001010000 {} + &&
   find . -path ./.git -prune -o -name aclocal.m4 -exec touch -t 200001010001 {} + &&
   find . -path ./.git -prune -o \( -name configure -o -name Makefile.in -o -name config.h.in \) \
     -exec touch -t 200001010002 {} + &&
   find . -path ./.git -prune -o -path '*/doc/*' \( -name stamp-vti -o -name version.texi -o -name '*.info*' \) \
     -exec touch -t 200001010003 {} +)
}
if [ -f "$SRC/aclocal.m4" ] && git -C "$SRC" ls-files --error-unmatch configure >/dev/null 2>&1; then
  fix_stamps "$SRC"
  # new mtimes, same contents: refresh the index, or guess-rev.sh (git
  # diff-index) calls the tree "-dirty"
  git -C "$SRC" update-index -q --refresh || true
fi
mkdir -p "$WORK/openocd"
cd "$WORK/openocd"
if [ ! -f Makefile ]; then
  "$SRC/configure" ${HOST_ARGS[@]+"${HOST_ARGS[@]}"} --prefix=/ \
    CFLAGS="$OCD_CFLAGS" LDFLAGS="$LDFLAGS_EXTRA" \
    --disable-werror --disable-doxygen-html --disable-doxygen-pdf \
    --enable-wlinke --enable-cmsis-dap --enable-jlink --enable-internal-jimtcl \
    --enable-internal-libjaylink \
    --disable-ch347 --disable-linuxgpiod --disable-ftdi --disable-ft232r \
    --disable-opendous --disable-osbdm --disable-ti-icdi --disable-usb-blaster \
    --disable-usb-blaster-2 --disable-ulink --disable-vsllink
fi
make -j"$JOBS"

# --- stage package ---
PKG=$WORK/package
rm -rf "$PKG"; mkdir -p "$PKG/bin" "$PKG/contrib"
cp src/$EXE "$PKG/bin/"
case "$TARGET" in windows-*) i686-w64-mingw32-strip "$PKG/bin/$EXE" ;; *) strip "$PKG/bin/$EXE" ;; esac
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
  "description": "OpenOCD with WCH-LinkE support, community build of WCH's OpenOCD source from MounRiver ($REV)",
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
The source is WCH's OpenOCD as distributed by MounRiver, see that repository.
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

# --- the executable must only need libraries every OS install has ---
BIN="$PKG/bin/$EXE"
case "$TARGET" in
  linux-*)
    LIBS=$(objdump -p "$BIN" | awk '/NEEDED/{print $2}')
    ALLOWED='^(libc\.so\.6|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1|libm\.so\.6|libutil\.so\.1|ld-linux-x86-64\.so\.2)$' ;;
  windows-*)
    LIBS=$(i686-w64-mingw32-objdump -p "$BIN" | awk '/DLL Name/{print tolower($3)}')
    ALLOWED='^(kernel32|user32|advapi32|ws2_32|msvcrt|setupapi|ole32|oleaut32|shell32|gdi32|winmm|hid|cfgmgr32|bcrypt|version)\.dll$' ;;
  darwin-*)
    LIBS=$(otool -L "$BIN" | tail -n +2 | awk '{print $1}')
    ALLOWED='^(/usr/lib/|/System/Library/)' ;;
esac
echo "runtime libraries of $EXE:"; echo "$LIBS" | sed 's/^/  /'
BAD=$(echo "$LIBS" | grep -Ev "$ALLOWED" || true)
if [ -n "$BAD" ]; then echo "ERROR: non-system runtime libraries: $BAD" >&2; exit 1; fi
# Everything else is linked statically, so the executable needs no library
# search path: an RPATH/RUNPATH (Linux) or LC_RPATH/@rpath (macOS) would
# point at the build machine.
case "$TARGET" in
  linux-*) RP=$(readelf -d "$BIN" | grep -E 'RPATH|RUNPATH' || true) ;;
  darwin-*) RP=$( { otool -l "$BIN" | grep -A2 LC_RPATH; echo "$LIBS" | grep -E '^@(rpath|loader_path|executable_path)/'; } || true) ;;
  *) RP="" ;;
esac
if [ -n "$RP" ]; then echo "ERROR: library search path in $EXE: $RP" >&2; exit 1; fi
echo "no RPATH/RUNPATH"

NAME=tool-openocd-riscv-wch-$TARGET-$PKG_VERSION
(cd "$PKG" && tar --format=ustar -czf "$OUT/$NAME.tar.gz" .)
echo "built $OUT/$NAME.tar.gz"
# run it when it is a native build (the test job runs all packages)
if [ ${#HOST_ARGS[@]} -eq 0 ]; then "$BIN" --version 2>&1 | head -1; fi
