#!/usr/bin/env bash
#
# EdgeMark release pipeline — signed, notarized direct-download DMG.
#
# Usage:
#   ./scripts/release.sh <version> <build>
#
# Examples:
#   ./scripts/release.sh 2.9.0 41
#   ./scripts/release.sh 2.10.0 42
#
# Pipeline:
#   archive (Developer ID) → export .app → notarize .app → create-dmg
#   → sign + notarize DMG.
#
# Stops at the first failed stage.
#
# Prerequisites (verified at startup):
#   - Developer ID Application cert in the login keychain
#     (pinned by SHA-1 — see DID_IDENTITY below)
#   - notarytool keychain profile (edgemark-notary, or timebarx-notary fallback):
#       xcrun notarytool store-credentials edgemark-notary \
#         --apple-id you@example.com --team-id BQJG2GL3QS --password <app-pw>
#     (override with env var NOTARY_PROFILE)
#   - brew install create-dmg
#   - Xcode command line tools; brew install xcbeautify (optional, prettier logs)

set -euo pipefail

usage() {
    echo "usage: $0 <version> <build>" >&2
    echo "  e.g. $0 2.9.0 41" >&2
    exit 2
}

VERSION=""
BUILD=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage ;;
        -*) echo "unknown flag: $1" >&2; usage ;;
        *)
            if [[ -z "$VERSION" ]]; then VERSION="$1"
            elif [[ -z "$BUILD" ]]; then BUILD="$1"
            else echo "unexpected arg: $1" >&2; usage
            fi
            shift ;;
    esac
done

[[ -n "$VERSION" && -n "$BUILD" ]] || usage
if ! [[ "$BUILD" =~ ^[0-9]+$ ]]; then
    echo "Build number must be an integer, got '$BUILD'." >&2
    exit 2
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="EdgeMark.xcodeproj"
SCHEME="EdgeMark"
BUILD_DIR="build"
CONFIG="Release"

DID_ARCHIVE="$BUILD_DIR/EdgeMark-DeveloperID.xcarchive"
DID_EXPORT="$BUILD_DIR/export-developerid"
APP_PATH="$DID_EXPORT/EdgeMark.app"
ZIP_PATH="$BUILD_DIR/EdgeMark.zip"
DMG_PATH="$BUILD_DIR/EdgeMark-$VERSION.dmg"

# Where preserved dSYMs live. Outside build/ (wiped every run) so symbols for
# a shipped build survive future releases. Keyed by version+build.
DSYM_STORE="dsyms/$VERSION-$BUILD"
ORGANIZER_ARCHIVES="$HOME/Library/Developer/Xcode/Archives"

NOTARY_PROFILE="${NOTARY_PROFILE:-}"
# Prefer an EdgeMark-specific profile; fall back to the shared team profile
# already used by TimeBarX (same Apple ID / team BQJG2GL3QS).
if [[ -z "$NOTARY_PROFILE" ]]; then
    if xcrun notarytool history --keychain-profile edgemark-notary >/dev/null 2>&1; then
        NOTARY_PROFILE="edgemark-notary"
    elif xcrun notarytool history --keychain-profile timebarx-notary >/dev/null 2>&1; then
        NOTARY_PROFILE="timebarx-notary"
    else
        NOTARY_PROFILE="edgemark-notary"
    fi
fi
# Pin the Developer ID Application cert by SHA-1, not name: two identities
# named "Developer ID Application: Eduardo Tapia (BQJG2GL3QS)" are in the
# keychain, so matching by name is ambiguous.
DID_IDENTITY="41DF0DB8089FB04938EDA57F10ABCABB6A5E8385"

log() { printf '\n\033[1;34m▸ %s\033[0m\n' "$*"; }

xcb() {
    if command -v xcbeautify >/dev/null; then
        xcodebuild "$@" | xcbeautify
    else
        xcodebuild "$@"
    fi
}

# Preserve an archive's dSYMs into DSYM_STORE and register the archive with
# Xcode's Organizer. Arg: the .xcarchive path. Best-effort — never fails the release.
preserve_symbols() {
    local archive="$1" label="$2"
    [[ -d "$archive" ]] || return 0

    mkdir -p "$DSYM_STORE"
    if [[ -d "$archive/dSYMs" ]]; then
        cp -R "$archive/dSYMs/." "$DSYM_STORE/" 2>/dev/null || true
        echo "  ✓ dSYMs preserved → $DSYM_STORE ($label)"
    else
        echo "  ⚠ no dSYMs in $archive — check DEBUG_INFORMATION_FORMAT" >&2
    fi

    local dated="$ORGANIZER_ARCHIVES/$(date +%Y-%m-%d)"
    mkdir -p "$dated"
    local dest="$dated/EdgeMark-$VERSION-$BUILD-$label.xcarchive"
    if [[ ! -d "$dest" ]]; then
        cp -R "$archive" "$dest" 2>/dev/null \
            && echo "  ✓ archive registered with Organizer ($label)" \
            || echo "  ⚠ could not register archive with Organizer ($label)" >&2
    fi
}

# ─── 0. preflight ────────────────────────────────────────────────────────────
log "Preflight checks"

security find-identity -v -p codesigning | grep -q "$DID_IDENTITY" || {
    echo "Missing signing identity: $DID_IDENTITY" >&2
    echo "Available Developer ID identities:" >&2
    security find-identity -v -p codesigning | grep "Developer ID" >&2 || true
    exit 1
}
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || {
    echo "notarytool profile '$NOTARY_PROFILE' not found in keychain." >&2
    echo "create with: xcrun notarytool store-credentials $NOTARY_PROFILE \\" >&2
    echo "             --apple-id <id> --team-id BQJG2GL3QS --password <app-pw>" >&2
    exit 1
}
command -v create-dmg >/dev/null || {
    echo "create-dmg not installed. brew install create-dmg" >&2
    exit 1
}

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# ─── 1. archive ──────────────────────────────────────────────────────────────
log "[DMG 1/5] archive (Developer ID, v$VERSION build $BUILD)"
# Hardened Runtime is required for notarization; force it on the Release
# archive even if the project setting is unset for day-to-day Debug builds.
xcb -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIG" \
    -archivePath "$DID_ARCHIVE" -destination 'generic/platform=macOS' \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
    ENABLE_HARDENED_RUNTIME=YES \
    archive
[[ -d "$DID_ARCHIVE" ]] || { echo "Developer ID archive failed" >&2; exit 1; }

# Local copy is the ONLY way to symbolicate a DMG user's crash later — the next
# release's rm -rf build/ would otherwise destroy the symbols for good.
preserve_symbols "$DID_ARCHIVE" "DeveloperID"

# ─── 2. export ───────────────────────────────────────────────────────────────
log "[DMG 2/5] export signed .app"
xcb -exportArchive -archivePath "$DID_ARCHIVE" -exportPath "$DID_EXPORT" \
    -exportOptionsPlist scripts/ExportOptions-DeveloperID.plist
[[ -d "$APP_PATH" ]] || {
    APP_PATH=$(find "$DID_EXPORT" -maxdepth 1 -name '*.app' | head -1)
    [[ -d "$APP_PATH" ]] || { echo "Developer ID export produced no .app" >&2; exit 1; }
}

# ─── 3. notarize .app ────────────────────────────────────────────────────────
log "[DMG 3/5] notarize .app"
ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"
xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP_PATH"
spctl -a -vvv -t install "$APP_PATH"

# ─── 4. build DMG ────────────────────────────────────────────────────────────
log "[DMG 4/5] build DMG"
create-dmg \
    --volname "EdgeMark $VERSION" \
    --window-size 540 380 \
    --icon-size 96 \
    --icon "EdgeMark.app" 140 180 \
    --app-drop-link 400 180 \
    --no-internet-enable \
    "$DMG_PATH" \
    "$APP_PATH"

# ─── 5. sign + notarize DMG ──────────────────────────────────────────────────
log "[DMG 5/5] sign + notarize DMG"
codesign --sign "$DID_IDENTITY" --timestamp "$DMG_PATH"
xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG_PATH"
spctl -a -vvv -t install "$DMG_PATH"

# Also write a SHA256 sidecar (matches the CI release asset convention).
shasum -a 256 "$DMG_PATH" > "${DMG_PATH}.sha256"

# ─── summary ─────────────────────────────────────────────────────────────────
log "Done (v$VERSION build $BUILD)."
echo
echo "  DMG    : $DMG_PATH (signed + notarized)"
echo "  SHA256 : ${DMG_PATH}.sha256"
echo "           test on a clean Mac, then:"
echo "           ./scripts/tag-release.sh --dmg $DMG_PATH"
