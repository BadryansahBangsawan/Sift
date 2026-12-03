#!/bin/bash
# Everything this repo verifies, same as CI: Xcode app tests + release build, then the CLI.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "check: xcodegen not installed (brew install xcodegen)" >&2
  exit 1
fi

xcodegen generate

xcodebuild -project Sift.xcodeproj \
  -scheme Sift \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build-tests \
  CODE_SIGNING_ALLOWED=NO test

xcodebuild -project Sift.xcodeproj \
  -scheme Sift \
  -configuration Release \
  -derivedDataPath build \
  build \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO

(
  cd cli
  swift test
  swift build -c release
)
