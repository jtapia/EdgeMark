# scripts/

Release tooling for EdgeMark — local signed + notarized DMG builds, and
GitHub release tagging.

The CI workflow (`.github/workflows/build.yml`) still produces **unsigned**
per-architecture DMGs for Homebrew. Use these scripts when you want a
Gatekeeper-clean, notarized universal DMG for direct download.

## release.sh

Archive → Developer ID export → notarize `.app` → `create-dmg` → sign +
notarize the DMG.

```bash
# One-time notarytool setup (app-specific password from appleid.apple.com):
xcrun notarytool store-credentials edgemark-notary \
  --apple-id you@example.com --team-id BQJG2GL3QS --password <app-pw>

brew install create-dmg   # once
# optional: brew install xcbeautify

./scripts/release.sh 2.9.0 41
```

Output:

| Artifact | Path |
|---|---|
| DMG | `build/EdgeMark-<version>.dmg` |
| SHA256 | `build/EdgeMark-<version>.dmg.sha256` |
| dSYMs | `dsyms/<version>-<build>/` (survives the next `build/` wipe) |

Override the notary profile with `NOTARY_PROFILE=...`. By default the script
uses `edgemark-notary` if present, otherwise falls back to `timebarx-notary`
(same Apple team credentials).

The Developer ID certificate is pinned by SHA-1 in both `release.sh` and
`ExportOptions-DeveloperID.plist` (two identically-named identities live in
the keychain).

## tag-release.sh

Reads `MARKETING_VERSION` from the Xcode project, tags `v<version>`, and
publishes a GitHub release (auto-generated notes by default).

```bash
./scripts/tag-release.sh --dry-run
./scripts/tag-release.sh --dmg build/EdgeMark-2.9.0.dmg
./scripts/tag-release.sh --notes-file NOTES.md --dmg build/EdgeMark-2.9.0.dmg
```

Refuses a dirty working tree and an existing tag. Pass `--yes` to skip the
confirm prompt (CI / non-interactive use).

## ExportOptions-DeveloperID.plist

Export config for `xcodebuild -exportArchive`: `developer-id` method, team
`BQJG2GL3QS`, manual signing with the pinned Developer ID cert. No provisioning
profile — EdgeMark has no entitlements that require one.

## Typical flow

```bash
# 1. Bump MARKETING_VERSION / CURRENT_PROJECT_VERSION in Xcode (or pbxproj)
# 2. Commit
# 3. Build + notarize
./scripts/release.sh 2.10.0 42

# 4. Smoke-test the DMG on a clean Mac / fresh user account

# 5. Tag + attach
./scripts/tag-release.sh --dmg build/EdgeMark-2.10.0.dmg
```
