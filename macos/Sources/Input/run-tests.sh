#!/bin/sh
# Build and run the standalone text input tests.
#
# The parent SwiftPM package still owns its manifest (P0.3). Until the app
# integration adds an Input target, this script compiles the library and its
# Swift test runner directly with the same toolchain.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/davinci-input.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

swiftc \
  -swift-version 6 \
  -O \
  -o "$tmp/tests" \
  "$here"/*.swift \
  "$here"/Tests/*.swift

exec "$tmp/tests"
