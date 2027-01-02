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

zig build
work=$(mktemp -d /private/tmp/davinci-b.XXXXXX)
daemon_pid=
cleanup() {
    if [ -n "${daemon_pid:-}" ]; then
        kill "$daemon_pid" 2>/dev/null || true
        wait "$daemon_pid" || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

# Compile only the app modules needed by the standalone CoreText host.
src=macos/Sources
printf 'module CDavinci { header "%s" export * }\n' \
    "$PWD/$src/CDavinci/include/CDavinci.h" > "$work/module.modulemap"
compile_module() {
    name=$1
    shift
    swiftc -swift-version 6 -parse-as-library -O -whole-module-optimization \
        -I "$work" -module-name "$name" -emit-module -emit-object \
        -o "$work/$name.o" "$@"
}
# Match the TerminalView target in macos/Package.swift.
compile_terminal_view() {
    for file in "$src"/TerminalView/*.swift; do
        case "$file" in
            */InstancedDrawPlanner.swift|*/MetalTerminalRenderer.swift) continue ;;
        esac
        set -- "$@" "$file"
    done
    compile_module TerminalView "$@" "$src"/TerminalView/Themes/*.swift
}
compile_terminal_view
compile_module Input "$src"/Input/InputEvent.swift
compile_module TerminalBridge "$src"/TerminalBridge/*.swift

swiftc -swift-version 6 -O -I "$work" -L zig-out/lib -ldavinci_client \
    -o "$work/milestone-b" "$work"/*.o \
    "$src"/DaVinciKit/Client/DavinciClient.swift \
    "$src"/DaVinciKit/Restore/*.swift tests/integration/milestone-b/*.swift

# Run one compilation per line of input. Keep make alive across app exits.
cat > "$work/Makefile" <<'MAKE'
all:
	@echo build-ready; while read -r unit; do \
	    [ "$$unit" != stop ] || break; \
	    echo "int unit_$$unit(void) { return $$unit; }" | /usr/bin/cc -x c -c -o /dev/null - || exit 1; \
	    echo "build-$$unit-done"; \
	done
MAKE
cat > "$work/exercise" <<'SH'
set -eu
cd "$(dirname "$0")"
stty -echo
printf '\033[2J\033[H\033[3J'
echo scrollback-start
/usr/bin/seq 1 100
echo primary-ready
read -r start
case "$1" in
    build) exec /usr/bin/make -s ;;
    editor) exec /usr/bin/vim -Nu NONE -i NONE -n \
        -c 'set noshowcmd noruler' -c 'call setline(1, "editor-ready")' ;;
esac
SH

mkdir -m 700 "$work/run"
export DAVINCI_SOCKET="$work/run/davincid.sock"
zig-out/bin/davincid &
daemon_pid=$!
for attempt in $(seq 1 100); do
    [ ! -S "$DAVINCI_SOCKET" ] || break
    kill -0 "$daemon_pid" || exit 1
    sleep 0.02
done
[ -S "$DAVINCI_SOCKET" ] || { echo "milestone-b: daemon did not start" >&2; exit 1; }
"$work/milestone-b" "$@"
