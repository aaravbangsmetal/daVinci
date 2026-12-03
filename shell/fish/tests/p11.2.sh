#!/bin/sh
# Run the fish integration tests. Python 3 comes with the Command Line Tools
# and drives the pseudo-terminals; set DAVINCI_TEST_FISH to use a fish that is
# not on PATH. The tests are skipped when fish is not installed.
set -eu
exec python3 "$(dirname "$0")/p11.2.py" "$@"
