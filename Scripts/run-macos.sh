#!/usr/bin/env bash
# Builds ChillIt IDE (release), signs it with your Apple Development certificate and starts it.
#
#   Scripts/run-macos.sh [--no-run] [folder or file]
#
# An unsigned build is a new program to macOS after every change, so the Keychain asks for the password
# again each time. A signed one stays the same program: choose "Always Allow" once.
#
# Environment:
#   CODESIGN_IDENTITY  Certificate name or hash. By default the first Apple Development certificate.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN=1
if [ "${1:-}" = "--no-run" ]; then RUN=0; shift; fi

swift build --package-path "$ROOT" -c release --product ChillItIDE
BINARY="$(swift build --package-path "$ROOT" -c release --show-bin-path)/ChillItIDE"

# Sorted, so that the same certificate is used every time when there are several.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { print $2 }' | sort | head -1)}"
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" --identifier dev.chillit.ide.local --timestamp=none "$BINARY"
    codesign --verify --strict "$BINARY"
else
    echo "warning: no Apple Development certificate found (Xcode → Settings → Accounts). The build is not signed, so the Keychain asks again after every build." >&2
fi

if [ "$RUN" = 1 ]; then exec "$BINARY" "$@"; fi
