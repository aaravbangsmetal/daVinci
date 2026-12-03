#!/bin/sh
# Build and run the standalone Renderer tests.
#
# The parent SwiftPM package still owns its manifest (P0.3). Until P8.2 adds a
# Renderer target, this script compiles the library and its test runner with
# the same toolchain. Set UPDATE_GOLDENS=1 to rewrite the committed goldens.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/davinci-renderer.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

swiftc \
  -swift-version 6 \
  -O \
  -o "$tmp/tests" \
  "$here"/*.swift \
  "$here"/Tests/*.swift

exec "$tmp/tests" "$here/Goldens"
