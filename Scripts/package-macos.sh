#!/usr/bin/env bash
# Builds dist/ChillIt.app for Apple Silicon with the bundled language servers and
# debuggers, and optionally a disk image.
#
#   Scripts/package-macos.sh [--skip-tools] [--dmg]
#
# Environment:
#   VERSION            Marketing version (default 0.1.0).
#   CODESIGN_IDENTITY  Signing identity, e.g. "Developer ID Application: Name (TEAM)".
#                      Defaults to ad-hoc signing, which runs only on this Mac.
#   NOTARY_PROFILE     notarytool keychain profile. With --dmg and a Developer ID
#                      identity, the image is notarized and stapled.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/ChillIt.app"
CONTENTS="$APP/Contents"
VERSION="${VERSION:-0.1.0}"
IDENTITY="${CODESIGN_IDENTITY:--}"
SKIP_TOOLS=0
MAKE_DMG=0
for arg in "$@"; do
    case "$arg" in
        --skip-tools) SKIP_TOOLS=1 ;;
        --dmg) MAKE_DMG=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

step() { printf '\n==> %s\n' "$1"; }

step "Building ChillItIDE (release, arm64)"
cd "$ROOT"
# The default swiftbuild engine ignores the platform conditions on AlloyApp's Vulkan
# dependencies and links AlloyUI's unused Vulkan backend (and MoltenVK) on macOS.
# The native engine honours them, so the app renders through Metal only.
BUILD=(swift build -c release --arch arm64 --build-system native)
"${BUILD[@]}" --product ChillItIDE 2>&1 | grep -v "has been deprecated" || true
BIN="$("${BUILD[@]}" --show-bin-path 2>/dev/null)"
[ -x "$BIN/ChillItIDE" ] || { echo "error: release build failed" >&2; exit 1; }

step "Assembling $APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Frameworks"
cp "$BIN/ChillItIDE" "$CONTENTS/MacOS/ChillItIDE"
# SwiftPM resource bundles (fonts, shaders) are found in Contents/Resources.
for bundle in "$BIN"/*.bundle; do
    [ -e "$bundle" ] && ditto "$bundle" "$CONTENTS/Resources/$(basename "$bundle")"
done

# Copy libraries that are not part of macOS (MoltenVK from Homebrew, for example)
# into Frameworks and point the executable at the copies.
embed_libraries() {
    local binary="$1"
    otool -L "$binary" | tail -n +2 | awk '{print $1}' | while read -r library; do
        case "$library" in
            /System/*|/usr/lib/*|@executable_path/*|@loader_path/*) continue ;;
            @rpath/*) echo "warning: $(basename "$binary") links $library; it is left as is." >&2; continue ;;
        esac
        local name target
        name="$(basename "$library")"
        target="$CONTENTS/Frameworks/$name"
        if [ ! -e "$target" ]; then
            echo "    embedding $library"
            cp "$library" "$target"
            chmod u+w "$target"
            install_name_tool -id "@executable_path/../Frameworks/$name" "$target"
            embed_libraries "$target"
        fi
        install_name_tool -change "$library" "@executable_path/../Frameworks/$name" "$binary"
    done
}
embed_libraries "$CONTENTS/MacOS/ChillItIDE"
rmdir "$CONTENTS/Frameworks" 2>/dev/null || true

if [ -d "$ROOT/Assets/AppIcon/macos/AppIcon.iconset" ]; then
    iconutil -c icns "$ROOT/Assets/AppIcon/macos/AppIcon.iconset" -o "$CONTENTS/Resources/AppIcon.icns"
fi

BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>ChillIt IDE</string>
    <key>CFBundleExecutable</key><string>ChillItIDE</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>dev.chillit.ide</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>ChillIt</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

if [ "$SKIP_TOOLS" = 0 ]; then
    step "Adding bundled tools"
    TOOLS="$CONTENTS/Resources/ChillItTools"
    if [ -f "$ROOT/Tools/macos-arm64/tools.json" ]; then
        ditto "$ROOT/Tools/macos-arm64" "$TOOLS"
    else
        swift "$ROOT/Scripts/fetch-tools.swift" --output "$TOOLS"
    fi
    find "$TOOLS" -maxdepth 1 -name ".extract-*" -exec rm -rf {} +
fi

step "Signing ($([ "$IDENTITY" = "-" ] && echo ad-hoc || echo "$IDENTITY"))"
SIGN_FLAGS=(--force --sign "$IDENTITY")
TOOL_FLAGS=()
if [ "$IDENTITY" != "-" ]; then
    SIGN_FLAGS+=(--options runtime --timestamp)
    # The JVM and Node.js generate code at run time and load their own libraries.
    ENTITLEMENTS="$DIST/tools.entitlements"
    cat > "$ENTITLEMENTS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.cs.allow-jit</key><true/>
    <key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
    <key>com.apple.security.cs.disable-library-validation</key><true/>
</dict>
</plist>
PLIST
    TOOL_FLAGS=(--entitlements "$ENTITLEMENTS")
fi

# Inner code first, deepest paths first; the app itself last.
count=0
while IFS= read -r file; do
    if file -b "$file" | grep -q "Mach-O"; then
        if [ -x "$file" ] && [[ "$file" != *.dylib ]] && [[ "$file" != *.so ]]; then
            codesign "${SIGN_FLAGS[@]}" ${TOOL_FLAGS[@]+"${TOOL_FLAGS[@]}"} "$file" 2>/dev/null
        else
            codesign "${SIGN_FLAGS[@]}" "$file" 2>/dev/null
        fi
        count=$((count + 1))
    fi
done < <(find "$CONTENTS/Resources" "$CONTENTS/Frameworks" -type f \
            \( -perm -u+x -o -name "*.dylib" -o -name "*.so" -o -name "*.jnilib" -o -name "*.node" \) 2>/dev/null \
         | awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-)
echo "    signed $count embedded binaries"
codesign "${SIGN_FLAGS[@]}" "$APP"
codesign --verify --strict "$APP"
echo "    $(du -sh "$APP" | cut -f1) $APP"

if [ "$MAKE_DMG" = 1 ]; then
    step "Creating disk image"
    DMG="$DIST/ChillIt-$VERSION-arm64.dmg"
    STAGE="$DIST/dmg"
    rm -rf "$STAGE" "$DMG"
    mkdir -p "$STAGE"
    ditto "$APP" "$STAGE/ChillIt.app"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -quiet -volname "ChillIt IDE" -srcfolder "$STAGE" -format UDZO "$DMG"
    rm -rf "$STAGE"
    if [ "$IDENTITY" != "-" ]; then
        codesign --force --sign "$IDENTITY" --timestamp "$DMG"
        if [ -n "${NOTARY_PROFILE:-}" ]; then
            step "Notarizing"
            xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
            xcrun stapler staple "$DMG"
        fi
    fi
    echo "    $(du -sh "$DMG" | cut -f1) $DMG"
fi
