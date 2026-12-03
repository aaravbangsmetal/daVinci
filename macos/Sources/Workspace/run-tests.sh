#!/bin/sh
# Build and run the standalone Workspace tests.
#
# The parent SwiftPM package still owns its manifest (P0.3). Until P10.2's
# tab host adds a Workspace target, this script compiles the split model, the
# AppKit split host and their test runner with the same toolchain.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/davinci-workspace.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

swiftc \
  -swift-version 6 \
  -O \
  -o "$tmp/tests" \
  "$here"/*.swift \
  "$here"/Tests/*.swift

exec "$tmp/tests"
