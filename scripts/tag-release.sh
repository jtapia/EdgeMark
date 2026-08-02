#!/usr/bin/env bash
#
# Create a GitHub release + git tag for the current EdgeMark version.
#
# Reads MARKETING_VERSION straight from the Xcode project so the tag can never
# drift from what's actually in the binary. Tags `v<version>` at the current
# HEAD, then publishes a GitHub release with auto-generated notes (commits since
# the previous tag) — or hand-written notes if you pass a notes file.
#
# Usage:
#   ./scripts/tag-release.sh                       # auto notes, current version
#   ./scripts/tag-release.sh --notes-file NOTES.md # hand-written release notes
#   ./scripts/tag-release.sh --dmg PATH.dmg        # attach a DMG as release asset
#   ./scripts/tag-release.sh --dry-run             # show what would happen, do nothing
#
# Prerequisites:
#   - gh CLI installed and authenticated (gh auth status)
#   - clean working tree on a pushed branch (the tag should point at a public commit)
#
# Safety: refuses to run with a dirty working tree, refuses to overwrite an
# existing tag, and confirms before the outward-facing `gh release create`
# unless --yes is passed.

set -euo pipefail

cd "$(dirname "$0")/.."

PBXPROJ="EdgeMark.xcodeproj/project.pbxproj"
NOTES_FILE=""
DMG_PATH=""
DRY_RUN=false
ASSUME_YES=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --notes-file) NOTES_FILE="${2:-}"; shift 2 ;;
        --dmg)        DMG_PATH="${2:-}"; shift 2 ;;
        --dry-run)    DRY_RUN=true; shift ;;
        --yes|-y)     ASSUME_YES=true; shift ;;
        -h|--help)    sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown flag: $1" >&2; exit 2 ;;
    esac
done

log() { printf '\n\033[1;34m▸ %s\033[0m\n' "$*"; }
die() { echo "✗ $*" >&2; exit 1; }

# ─── 1. Resolve version from the project (single source of truth) ────────────
VERSION=$(grep -m1 -E 'MARKETING_VERSION = ' "$PBXPROJ" \
            | sed -E 's/.*MARKETING_VERSION = ([^;]+);.*/\1/' | tr -d ' ')
BUILD=$(grep -m1 -E 'CURRENT_PROJECT_VERSION = ' "$PBXPROJ" \
            | sed -E 's/.*CURRENT_PROJECT_VERSION = ([^;]+);.*/\1/' | tr -d ' ')
[[ -n "$VERSION" ]] || die "could not read MARKETING_VERSION from $PBXPROJ"
TAG="v$VERSION"

log "Release $TAG (build $BUILD)"

# ─── 2. Preflight checks ─────────────────────────────────────────────────────
command -v gh >/dev/null || die "gh CLI not installed (brew install gh)"
gh auth status >/dev/null 2>&1 || die "gh not authenticated (run: gh auth login)"

if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    die "working tree has uncommitted tracked changes — commit them before tagging"
fi

if git rev-parse "$TAG" >/dev/null 2>&1; then
    die "tag $TAG already exists. Bump MARKETING_VERSION first, or delete the tag."
fi

# Warn (don't block) if HEAD isn't pushed — the tag should point at a public commit.
BRANCH=$(git branch --show-current)
if ! git rev-parse "origin/$BRANCH" >/dev/null 2>&1 \
   || [[ "$(git rev-parse HEAD)" != "$(git rev-parse "origin/$BRANCH" 2>/dev/null)" ]]; then
    echo "  ⚠  HEAD is not in sync with origin/$BRANCH — push first so the tag is on a public commit."
fi

# Determine the previous tag for the auto-changelog range, if any.
PREV_TAG=$(git describe --tags --abbrev=0 2>/dev/null || true)
[[ -n "$PREV_TAG" ]] && echo "  changelog range: $PREV_TAG..HEAD" \
                     || echo "  no previous tag — auto-notes will cover full history (consider --notes-file)"

# ─── 3. Build the gh command ─────────────────────────────────────────────────
GH_ARGS=(release create "$TAG" --title "EdgeMark $VERSION" --latest)
if [[ -n "$NOTES_FILE" ]]; then
    [[ -f "$NOTES_FILE" ]] || die "notes file not found: $NOTES_FILE"
    GH_ARGS+=(--notes-file "$NOTES_FILE")
else
    GH_ARGS+=(--generate-notes)
    [[ -n "$PREV_TAG" ]] && GH_ARGS+=(--notes-start-tag "$PREV_TAG")
fi
if [[ -n "$DMG_PATH" ]]; then
    [[ -f "$DMG_PATH" ]] || die "DMG not found: $DMG_PATH"
    GH_ARGS+=("$DMG_PATH")
    # Attach the SHA256 sidecar when present (written by release.sh).
    [[ -f "${DMG_PATH}.sha256" ]] && GH_ARGS+=("${DMG_PATH}.sha256")
fi

if $DRY_RUN; then
    log "DRY RUN — would execute:"
    echo "  gh ${GH_ARGS[*]}"
    exit 0
fi

# ─── 4. Confirm (outward-facing publish) ─────────────────────────────────────
if ! $ASSUME_YES; then
    echo
    read -r -p "Publish GitHub release $TAG now? [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]] || die "aborted by user"
fi

# ─── 5. Publish ──────────────────────────────────────────────────────────────
log "Creating release $TAG…"
gh "${GH_ARGS[@]}"

log "Done."
echo "  $(gh release view "$TAG" --json url -q .url 2>/dev/null || echo "release $TAG created")"
echo
echo "Track changes since this release later with:"
echo "  git log --oneline $TAG..HEAD"
echo "  git diff $TAG..HEAD --stat"
