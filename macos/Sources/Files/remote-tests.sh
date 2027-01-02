#!/bin/sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/davinci-remote-files.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

swiftc \
  -swift-version 6 \
  -O \
  -o "$tmp/tests" \
  "$here"/FileEntry.swift \
  "$here"/ListingOptions.swift \
  "$here"/RemoteFileListing.swift \
  "$here"/Tests/RemoteFileListingChecks.swift

"$tmp/tests"
