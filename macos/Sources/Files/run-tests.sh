#!/bin/sh
# Build and run the standalone Files tests.
#
# Like Workspace, the model compiles on its own until a view needs it as a
# SwiftPM target, which would change the shared manifest.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/davinci-files.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

swiftc \
  -swift-version 6 \
  -O \
  -o "$tmp/tests" \
  "$here"/*.swift \
  "$here"/Tests/*.swift

"$tmp/tests"
