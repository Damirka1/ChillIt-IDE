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
swift build -c release --arch arm64 --product ChillItIDE
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

step "Assembling $APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Frameworks"
cp "$BIN/ChillItIDE" "$CONTENTS/MacOS/ChillItIDE"
# SwiftPM resource bundles (fonts, shaders) are found in Contents/Resources.
for bundle in "$BIN"/*.bundle; do
    [ -e "$bundle" ] && ditto "$bundle" "$CONTENTS/Resources/$(basename "$bundle")"
done
# UI and file-type icons, the splash art and the window icon (not the icon sources).
mkdir -p "$CONTENTS/Resources/Assets/AppIcon"
for folder in Icons FileIcons Splash; do
    [ -d "$ROOT/Assets/$folder" ] && ditto "$ROOT/Assets/$folder" "$CONTENTS/Resources/Assets/$folder"
done
[ -d "$ROOT/Assets/AppIcon/png" ] && ditto "$ROOT/Assets/AppIcon/png" "$CONTENTS/Resources/Assets/AppIcon/png"
cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$CONTENTS/Resources/"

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
    javac --release 17 -encoding UTF-8 -d "$TOOLS/jdbc" "$ROOT/Scripts/DatabaseBridge.java"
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
    RW_DMG="$DIST/ChillIt-$VERSION-arm64-rw.dmg"
    STAGE="$DIST/dmg"
    VOLNAME="ChillIt IDE"
    rm -rf "$STAGE" "$DMG" "$RW_DMG"
    mkdir -p "$STAGE/.background"
    ditto "$APP" "$STAGE/ChillIt.app"
    ln -s /Applications "$STAGE/Applications"

    # Generate a clean 660x400 background image using CoreGraphics (no external deps).
    BG_PNG="$STAGE/.background/background.png"
    BG_SRC="$DIST/make-dmg-bg.swift"
    BG_BIN="$DIST/make-dmg-bg"
    cat > "$BG_SRC" <<'SWIFT'
import AppKit
import Foundation

let outPath = CommandLine.arguments[1]
let width = 660, height = 400
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
rep.size = NSSize(width: width, height: height)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Subtle light gradient matching ChillIt light chrome.
let colors = [
    NSColor(calibratedRed: 0.965, green: 0.972, blue: 0.985, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.915, green: 0.928, blue: 0.955, alpha: 1).cgColor
] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: 0, y: 0), options: [])

// Arrow between ChillIt.app (x=175) and Applications (x=485) at y=205.
ctx.setStrokeColor(NSColor(calibratedRed: 0.21, green: 0.45, blue: 0.94, alpha: 0.72).cgColor)
ctx.setLineWidth(3.0)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
let cy: CGFloat = 205
ctx.move(to: CGPoint(x: 288, y: cy))
ctx.addLine(to: CGPoint(x: 372, y: cy))
ctx.move(to: CGPoint(x: 358, y: cy + 12))
ctx.addLine(to: CGPoint(x: 372, y: cy))
ctx.addLine(to: CGPoint(x: 358, y: cy - 12))
ctx.strokePath()

// Caption at the bottom.
let caption = "Drag ChillIt IDE to Applications" as NSString
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13, weight: .medium),
    .foregroundColor: NSColor(calibratedRed: 0.35, green: 0.38, blue: 0.45, alpha: 1)
]
let size = caption.size(withAttributes: attrs)
caption.draw(at: NSPoint(x: (CGFloat(width) - size.width) / 2, y: 42), withAttributes: attrs)

NSGraphicsContext.restoreGraphicsState()
let data = rep.representation(using: .png, properties: [:])!
try data.write(to: URL(fileURLWithPath: outPath))
SWIFT
    swiftc -framework AppKit "$BG_SRC" -o "$BG_BIN"
    "$BG_BIN" "$BG_PNG"
    rm -f "$BG_SRC" "$BG_BIN"

    if [ -f "$CONTENTS/Resources/AppIcon.icns" ]; then
        cp "$CONTENTS/Resources/AppIcon.icns" "$STAGE/.VolumeIcon.icns"
    fi

    # Build a writable DMG first so Finder can write .DS_Store layout and volume icon flags.
    hdiutil create -quiet -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW "$RW_DMG"
    rm -rf "$STAGE"

    MOUNT_DIR="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | awk '/\/Volumes\// {print substr($0, index($0, "/Volumes/"))}' | head -n 1)"
    if [ -n "$MOUNT_DIR" ]; then
        if [ -f "$MOUNT_DIR/.VolumeIcon.icns" ] && command -v SetFile >/dev/null 2>&1; then
            SetFile -a C "$MOUNT_DIR" || true
            SetFile -a V "$MOUNT_DIR/.VolumeIcon.icns" || true
        fi
        # Configure Finder window layout (skipped gracefully on headless CI without WindowServer).
        osascript <<APPLESCRIPT 2>/dev/null || true
tell application "Finder"
    tell disk "$VOLNAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {180, 140, 840, 540}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set background picture of viewOptions to file ".background:background.png"
        set position of item "ChillIt.app" of container window to {175, 195}
        set position of item "Applications" of container window to {485, 195}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
        sync
        hdiutil detach -quiet "$MOUNT_DIR" || hdiutil detach -force -quiet "$MOUNT_DIR"
    fi

    hdiutil convert -quiet "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG"
    rm -f "$RW_DMG"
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
