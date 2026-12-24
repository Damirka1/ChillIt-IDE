#!/usr/bin/env bash
# Builds ChillIt IDE for Linux x64 with the bundled language servers and debuggers:
# dist/ChillIt-<version>-linux-x64.tar.gz and, with appimagetool, an AppImage.
#
#   Scripts/package-linux.sh [--skip-tools] [--no-appimage]
#
# Environment:
#   VERSION       Version in the file names (default 0.1.0).
#   APPIMAGETOOL  Path to appimagetool (default: appimagetool on PATH).
#
# Needs SDL3 (shared library and headers), the Vulkan loader, patchelf, bsdtar and javac.
# The Swift runtime is linked statically; the Vulkan loader, the graphics drivers, glibc and
# the desktop libraries SDL opens at run time come from the user's system.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
VERSION="${VERSION:-0.1.0}"
NAME="ChillIt-$VERSION-linux-x64"
STAGE="$DIST/$NAME"
SKIP_TOOLS=0
MAKE_APPIMAGE=1
for arg in "$@"; do
    case "$arg" in
        --skip-tools) SKIP_TOOLS=1 ;;
        --no-appimage) MAKE_APPIMAGE=0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

step() { printf '\n==> %s\n' "$1"; }

step "Building ChillItIDE (release, x86_64)"
cd "$ROOT"
swift build -c release --static-swift-stdlib --product ChillItIDE
BIN="$(swift build -c release --static-swift-stdlib --show-bin-path)"

step "Assembling $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE/lib"
cp "$BIN/ChillItIDE" "$STAGE/ChillItIDE"
# The IDE compares it with the latest release (AppUpdate.swift).
echo "$VERSION" > "$STAGE/VERSION"
# SwiftPM resource bundles (fonts, shaders) are found next to the executable. The native build
# system names them Module_Target.resources, Swift Build (default since Swift 6.4) Module_Target.bundle.
for bundle in "$BIN"/*.resources "$BIN"/*.bundle; do
    [ -d "$bundle" ] && cp -a "$bundle" "$STAGE/"
done
for module in ChillItIDE_ChillItIDE AlloyUI_AlloyUI; do
    [ -d "$STAGE/$module.resources" ] || [ -d "$STAGE/$module.bundle" ] \
        || { echo "Resource bundle $module (.resources or .bundle) not found in $BIN" >&2; ls "$BIN" >&2; exit 1; }
done
cp -a "$ROOT/Assets" "$STAGE/Assets"
rm -rf "$STAGE/Assets/AppIcon/concepts"
cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/"

# Libraries that are not part of every desktop Linux (SDL3 above all) go into lib/, and the
# executable looks there first. Everything the system must provide itself stays out.
system_library() {
    case "$(basename "$1")" in
        ld-linux*|linux-vdso*|libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libresolv.so*|libutil.so*) return 0 ;;
        libgcc_s.so*|libstdc++.so*|libz.so*) return 0 ;;
        libvulkan.so*|libGL*.so*|libEGL.so*|libOpenGL.so*|libdrm.so*|libgbm.so*) return 0 ;;
        libX*.so*|libxcb*.so*|libxkbcommon*.so*|libwayland*.so*|libdecor*.so*) return 0 ;;
        libasound.so*|libpulse*.so*|libdbus-1.so*|libudev.so*|libsystemd.so*) return 0 ;;
    esac
    return 1
}
bundle_libraries() {
    ldd "$1" | awk '/=> \// { print $3 }' | while read -r library; do
        system_library "$library" && continue
        local target="$STAGE/lib/$(basename "$library")"
        if [ ! -e "$target" ]; then
            echo "    bundling $library"
            cp -L "$library" "$target"
            chmod u+w "$target"
            patchelf --set-rpath '$ORIGIN' "$target"
            bundle_libraries "$target"
        fi
    done
}
bundle_libraries "$STAGE/ChillItIDE"
patchelf --set-rpath '$ORIGIN/lib' "$STAGE/ChillItIDE"
rmdir "$STAGE/lib" 2>/dev/null || true
echo "    needs from the system: $(ldd "$STAGE/ChillItIDE" | awk '/=> \// { print $1 }' | sort | tr '\n' ' ')"
if ldd "$STAGE/ChillItIDE" | grep -q "not found"; then
    ldd "$STAGE/ChillItIDE" | grep "not found" >&2
    exit 1
fi

if [ "$SKIP_TOOLS" = 0 ]; then
    step "Adding bundled tools (linux-x64)"
    TOOLS="$STAGE/ChillItTools"
    if [ -f "$ROOT/Tools/linux-x64/tools.json" ]; then
        cp -a "$ROOT/Tools/linux-x64" "$TOOLS"
    else
        swift "$ROOT/Scripts/fetch-tools.swift" --output "$TOOLS"
        # fetch-tools keeps its download cache next to the output folder, inside the stage.
        rm -rf "$STAGE/.downloads"
    fi
    find "$TOOLS" -maxdepth 1 -name ".extract-*" -exec rm -rf {} +
    javac --release 17 -encoding UTF-8 -d "$TOOLS/jdbc" "$ROOT/Scripts/DatabaseBridge.java"
fi

# Desktop entry and icon: used by the AppImage, and by anyone who unpacks the archive.
cp "$ROOT/Assets/AppIcon/png/256.png" "$STAGE/chillit.png"
cat > "$STAGE/chillit.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=ChillIt IDE
Comment=Fast native IDE
Exec=ChillItIDE %F
Icon=chillit
Terminal=false
Categories=Development;IDE;
StartupWMClass=ChillItIDE
DESKTOP

step "Creating $NAME.tar.gz"
rm -f "$DIST/$NAME.tar.gz"
tar -C "$DIST" -czf "$DIST/$NAME.tar.gz" "$NAME"
echo "    $(du -h "$DIST/$NAME.tar.gz" | cut -f1) $DIST/$NAME.tar.gz"

if [ "$MAKE_APPIMAGE" = 1 ]; then
    step "Creating $NAME.AppImage"
    TOOL="${APPIMAGETOOL:-$(command -v appimagetool || true)}"
    [ -n "$TOOL" ] || { echo "appimagetool was not found; set APPIMAGETOOL or pass --no-appimage." >&2; exit 1; }
    APPDIR="$DIST/AppDir"
    rm -rf "$APPDIR"
    cp -a "$STAGE" "$APPDIR"
    cat > "$APPDIR/AppRun" <<'APPRUN'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/ChillItIDE" "$@"
APPRUN
    chmod +x "$APPDIR/AppRun"
    ln -sf chillit.png "$APPDIR/.DirIcon"
    rm -f "$DIST/$NAME.AppImage"
    ARCH=x86_64 "$TOOL" --no-appstream "$APPDIR" "$DIST/$NAME.AppImage"
    rm -rf "$APPDIR"
    echo "    $(du -h "$DIST/$NAME.AppImage" | cut -f1) $DIST/$NAME.AppImage"
fi
