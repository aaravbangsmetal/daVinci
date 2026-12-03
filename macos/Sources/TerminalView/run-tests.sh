#!/bin/sh
# Build and run the standalone TerminalView fixture tests.
#
# The parent SwiftPM package still owns its manifest (P0.3). Until the app
# integration adds a TerminalView target, this script compiles the library and
# its Swift test runner directly with the same toolchain.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/davinci-terminal-view.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

swiftc \
  -swift-version 6 \
  -O \
  -framework Metal \
  -o "$tmp/tests" \
  "$here"/*.swift \
  "$here"/../Renderer/*.swift \
  "$here"/Tests/*.swift

exec "$tmp/tests" "$here/Fixtures"
