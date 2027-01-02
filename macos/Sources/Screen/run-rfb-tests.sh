#!/bin/sh
# Standalone tests: no running app, remote server or network connection needed.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
swiftc -O -o "$work/rfb-decoder-tests" \
    "$here/RFBWire.swift" "$here/RFBFramebuffer.swift" "$here/RFBHandshake.swift" \
    "$here/RFBModularArithmetic.swift" "$here/RFBAppleAuthentication.swift" \
    "$here/RFBZRLE.swift" "$here/RFBTight.swift" \
    "$here/Tests/RFBDecoderTests.swift" "$here/Tests/RFBHandshakeTests.swift" \
    "$here/Tests/RFBAppleAuthenticationTests.swift" "$here/Tests/RFBZRLETests.swift" \
    "$here/Tests/RFBTightTests.swift"
corpus="$here/../../../tests/fuzz/corpus"
"$work/rfb-decoder-tests" "$corpus/rfb" "$corpus/rfb-updates"
