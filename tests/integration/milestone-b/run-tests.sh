#!/bin/sh
# Milestone B: kill the app during a build and during a full-screen editor,
# reopen it, and require the current live screen with a first frame under the
# budget after the window appears.
#
# Usage: tests/integration/milestone-b/run-tests.sh [--iterations N]
#                                                   [--budget-ms M]
#                                                   [--scenario build|editor]
#
# Default is 10 reopens per scenario with a 150 ms first-frame budget, which is
# the P7.6 acceptance target on an 8 GB M2. The runner compiles P7.1's
# TerminalView and P7.4's restore sources with the harness into a temporary
# directory, so the package manifest and the repository build stay untouched.

set -eu

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
    exit 0
fi

cd "$(dirname "$0")/../../.."

if [ "$(uname -s)" != Darwin ]; then
    echo "tests/integration/milestone-b requires macOS" >&2
    exit 1
fi

terminal_view=macos/Sources/TerminalView
restore=macos/Sources/DaVinciKit/Restore
if [ ! -d "$terminal_view" ] || [ ! -d "$restore" ]; then
    echo "tests/integration/milestone-b needs P7.1 ($terminal_view) and P7.4 ($restore) on this branch" >&2
    exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/davinci-milestone-b.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM

swiftc \
    -swift-version 6 \
    -O \
    -o "$work/milestone-b" \
    "$terminal_view"/*.swift \
    "$restore"/*.swift \
    tests/integration/milestone-b/*.swift

exec "$work/milestone-b" "$@"
