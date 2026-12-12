#!/bin/bash
# Build a self-contained x86_64 Wine.app on an Apple Silicon Mac.
#
# Homebrew no longer ships x86_64 macOS libraries, so the runtime libraries
# (FreeType, GnuTLS, SDL2, MoltenVK), Gecko, Mono and the .app wrapper come from
# the Gcenx Wine package. Everything built from the Wine source is replaced.
#
# Usage: WORK=<dir outside the source tree> [SRC=<source tree>] [SLUG=<name>] build.sh deps|configure|build|package|smoke
set -euo pipefail

BASE_VERSION=11.23
BASE_SHA256=65b8b5c9a3efce2c9048e3f1210d2e16800266fd641b4ed608a74332fad23a40
BASE_URL="https://github.com/Gcenx/macOS_Wine_builds/releases/download/$BASE_VERSION/wine-devel-$BASE_VERSION-macos-x64.tar.xz"
SLUG=${SLUG:-local}
APP_NAME="Wine $SLUG"

SRC=$(cd "${SRC:-$(dirname "$0")/../..}" && pwd)
: "${WORK:?set WORK to a directory outside the source tree}"
mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
APP="$WORK/$APP_NAME.app"
LIBS="$WORK/libs"

deps()
{
    curl -fsSL --retry 3 -o "$WORK/base.tar.xz" "$BASE_URL"
    echo "$BASE_SHA256  $WORK/base.tar.xz" | shasum -a 256 -c -
    rm -rf "$WORK/base" "$LIBS"
    mkdir -p "$WORK/base" "$LIBS"
    tar -xJf "$WORK/base.tar.xz" -C "$WORK/base"

    # Link-time copies. The originals have a bare install name, which configure
    # can't turn into a library name to load at runtime.
    cp -a "$WORK/base"/*.app/Contents/Resources/wine/lib/*.dylib "$LIBS/"
    # Use MoltenVK directly instead of going through the Vulkan loader.
    rm -f "$LIBS"/libvulkan*.dylib
    local lib
    for lib in libfreetype.6 libgnutls.30 libSDL2-2.0.0 libMoltenVK; do
        install_name_tool -id "$LIBS/$lib.dylib" "$LIBS/$lib.dylib"
        codesign -f -s - "$LIBS/$lib.dylib"
    done
}

configure()
{
    local brew
    brew=$(brew --prefix)
    export PATH="$brew/opt/bison/bin:$brew/opt/gettext/bin:$PATH"
    mkdir -p "$WORK/build"
    cd "$WORK/build"

    # PKG_CONFIG=false: it would only find arm64 libraries.
    "$SRC/configure" --build=x86_64-apple-darwin --host=x86_64-apple-darwin \
        --prefix=/ --enable-archs=i386,x86_64 --disable-tests --with-mingw \
        CC="ccache clang -arch x86_64" \
        i386_CC="ccache i686-w64-mingw32-gcc" \
        x86_64_CC="ccache x86_64-w64-mingw32-gcc" \
        CFLAGS="-O2" CROSSCFLAGS="-O2" \
        MACOSX_DEPLOYMENT_TARGET=10.15 \
        LDFLAGS="-L$LIBS -Wl,-rpath,@loader_path/ -Wl,-rpath,@loader_path/../../" \
        PKG_CONFIG=false \
        FREETYPE_CFLAGS="-I$brew/opt/freetype/include/freetype2" FREETYPE_LIBS="-lfreetype" \
        GNUTLS_CFLAGS="-I$brew/opt/gnutls/include" GNUTLS_LIBS="-lgnutls" \
        SDL2_CFLAGS="-I$brew/opt/sdl2-compat/include/SDL2" SDL2_LIBS="-lSDL2" \
        --with-freetype --with-gnutls --with-sdl --with-vulkan \
        --without-ffmpeg --without-gstreamer --without-inotify --without-usb \
        --without-wayland --without-x

    grep -E "SONAME_LIB(FREETYPE|GNUTLS|SDL2|VULKAN)" include/config.h
    local name
    for name in FREETYPE GNUTLS SDL2 VULKAN; do
        grep -qE "^#define SONAME_LIB$name \"lib[^/ ]+\.dylib\"" include/config.h ||
            { echo "error: bad SONAME_LIB$name" >&2; exit 1; }
    done
}

build()
{
    local brew
    brew=$(brew --prefix)
    export PATH="$brew/opt/bison/bin:$brew/opt/gettext/bin:$PATH"
    export MACOSX_DEPLOYMENT_TARGET=10.15
    make -C "$WORK/build" -j"$(sysctl -n hw.ncpu)" > "$WORK/make.log" 2>&1 ||
        { grep -nE "error:|\*\*\*" "$WORK/make.log" | head -40; tail -40 "$WORK/make.log"; exit 1; }
    ccache -s
}

package()
{
    local root="$WORK/install" res version
    rm -rf "$root" "$APP"
    make -s -C "$WORK/build" install-lib DESTDIR="$root"

    cp -a "$WORK/base"/*.app "$APP"
    res="$APP/Contents/Resources/wine"
    # Keep only third-party files from the base package.
    rm -rf "$res/bin" "$res/lib/wine" "$res/share/man" "$res/share/applications"
    find "$res/share/wine" -mindepth 1 -maxdepth 1 ! -name gecko ! -name mono -exec rm -rf {} +
    cp -a "$root/bin" "$res/bin"
    cp -a "$root/lib/wine" "$res/lib/wine"
    cp -a "$root/share/wine/." "$res/share/wine/"

    version=$(git -C "$SRC" rev-parse --short=11 HEAD)
    plutil -replace CFBundleName -string "$APP_NAME" "$APP/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "io.github.loplex.wine.$SLUG" "$APP/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$version" "$APP/Contents/Info.plist"
    echo "Built from commit $(git -C "$SRC" rev-parse HEAD); libraries from $BASE_URL" > "$res/share/wine/BUILD-INFO.txt"
    codesign -f -s - "$APP"

    if otool -L "$res"/lib/wine/x86_64-unix/*.so "$res/bin/wine" "$res/bin/wineserver" |
        grep -E "^\s+(/opt|/usr/local|/Users)"; then
        echo "error: the package depends on files outside of it" >&2; exit 1
    fi
    /usr/bin/tar -cJ --options xz:threads=0 -f "$WORK/wine-$SLUG-$version-macos-x86_64.tar.xz" -C "$WORK" "$APP_NAME.app"
    ls -lh "$WORK"/wine-*.tar.xz
}

smoke()
{
    local wine="$APP/Contents/Resources/wine/bin" out
    export WINEPREFIX="$WORK/prefix" WINEDEBUG=-all
    # Make sure nothing is picked up from the link-time copies.
    [ ! -d "$LIBS" ] || mv "$LIBS" "$LIBS.unused"
    "$wine/wine" --version
    "$wine/wine" wineboot -i 2>&1 | tee "$WORK/wineboot.log"
    "$wine/wineserver" -w
    if grep -i "cannot find the freetype" "$WORK/wineboot.log"; then exit 1; fi
    out=$("$wine/wine" 'C:\windows\system32\cmd.exe' /c echo 64-bit-ok); echo "$out"
    [[ $out == *64-bit-ok* ]]
    out=$("$wine/wine" 'C:\windows\syswow64\cmd.exe' /c echo 32-bit-ok); echo "$out"
    [[ $out == *32-bit-ok* ]]
    "$wine/wineserver" -k || true
    mv "$LIBS.unused" "$LIBS"
}

case "${1:-}" in
    deps|configure|build|package|smoke) "$1" ;;
    *) echo "usage: $0 deps|configure|build|package|smoke" >&2; exit 2 ;;
esac
