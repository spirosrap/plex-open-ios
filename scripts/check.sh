#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
swift test
xcodebuild -quiet -project PlexOpen.xcodeproj -scheme PlexOpen \
  -configuration Release -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
