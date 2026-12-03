# CLAUDE.md

Sift is a macOS SwiftUI app (storage cleanup, app management, system checks) plus a Swift CLI
(`sift-cli`). The Xcode project is generated from `project.yml` by XcodeGen; never edit
`Sift.xcodeproj` by hand. `SiftTests/` holds app tests, `cli/` is a separate Swift package.

## Run locally

```sh
brew install xcodegen
xcodegen generate
open Sift.xcodeproj            # or: xcodebuild -project Sift.xcodeproj -scheme Sift build
cd cli && swift run sift-cli   # CLI
```

## Check

```sh
bash scripts/check.sh
```

It regenerates the project, runs the app tests, builds the universal Release app, then runs
`swift test` and `swift build -c release` in `cli/`. CI (`.github/workflows/build.yml`) calls the
same script. Requires macOS with Xcode and `xcodegen`.

## Release

Tags `v*.*.*` run `.github/workflows/release.yml`: Developer ID sign, notarize, staple, publish
`Sift-<version>.dmg`/`.zip`, appcast, and bump Homebrew. Until the signing secrets exist, run
`.github/workflows/release-unsigned.yml` by hand. Steps and secret names: `RELEASING.md`,
`scripts/SECRETS.md`. Version lives in `project.yml` (`MARKETING_VERSION`; keep `Info.plist` in sync).

## Verify after release

`https://github.com/BadryansahBangsawan/Sift/releases/latest` (DMG + `appcast.xml`) and
`https://github.com/BadryansahBangsawan/Sift/releases/latest/download/appcast.xml`.

## Accounts

GitHub `BadryansahBangsawan/Sift`, Apple Developer Team (repository vars `SIFT_TEAM_ID`,
`SIFT_SIGN_ID`), Sparkle Ed25519 signing key (secret `SPARKLE_ED_PRIVATE_KEY`), Homebrew taps under
`homebrew/`. No MCP server is used.

## Never touch

- Never hand-edit `Sift.xcodeproj` or commit `build/`, `build-tests/`, `DerivedData/`.
- Never rotate `SUPublicEDKey` without signing the transition with the old key (Sparkle refuses it).
- Never commit signing certificates, `*.p8`/`*.p12`, or the Sparkle private key. Never print them.
- Do not add third-party dependencies without asking; keep the CLI and app to the existing stack.
