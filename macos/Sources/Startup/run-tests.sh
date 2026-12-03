#!/bin/sh
# Build and run the standalone startup tests.
#
# The parent SwiftPM package still owns its manifest. Until the app adds a
# Startup target, compile the sources and the runner directly with the same
# toolchain. The startup seam names the real P8.3 renderer, so include the
# TerminalView and Renderer sources it assembles.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/davinci-startup.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

swiftc \
  -swift-version 6 \
  -O \
  -framework AppKit \
  -framework CoreText \
  -framework Metal \
  -o "$tmp/tests" \
  "$here"/*.swift \
  "$here"/../TerminalView/*.swift \
  "$here"/../Renderer/*.swift \
  "$here"/Tests/*.swift

exec "$tmp/tests"
