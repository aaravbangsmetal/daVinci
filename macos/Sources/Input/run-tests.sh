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

set -- "$here"/*.swift "$here"/Tests/*.swift
# P7.1 owns the drawing view. Compile it in when present so the host test
# exercises the real TerminalView rather than a stand-in. P8.3's draw path
# depends on the P8.1/P8.2 renderer sources and Metal.
if [ -d "$here/../TerminalView" ]; then
  set -- "$@" "$here"/../Renderer/*.swift "$here"/../TerminalView/*.swift
fi

swiftc \
  -swift-version 6 \
  -O \
  -framework Metal \
  -o "$tmp/tests" \
  "$@"

exec "$tmp/tests"
