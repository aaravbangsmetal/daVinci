#!/bin/sh
# Standalone screen model checks while the Screen target is not yet wired in.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
remote=../DaVinciKit/Remote
swiftc -swift-version 6 -parse-as-library \
    "$remote/RemoteSSHHost.swift" \
    "$remote/RemoteCommand.swift" \
    "$remote/LocalPortAllocation.swift" \
    ScreenTunnel.swift Tests/ScreenTunnelChecks.swift \
    -o "$tmp/screen-tunnel-checks"
"$tmp/screen-tunnel-checks"
