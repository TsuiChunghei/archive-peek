#!/bin/bash
# Regenerates ArchivePeek.xcodeproj from project.yml.
#
# The .xcodeproj is generated output — edit project.yml, not the project file,
# otherwise the next regeneration will discard your changes.
set -euo pipefail
cd "$(dirname "$0")/.."

if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate
else
  echo "XcodeGen is not installed."
  echo "Install it with:  brew install xcodegen"
  echo "Or download a release binary from https://github.com/yonaskolb/XcodeGen/releases"
  exit 1
fi
