#!/bin/sh
# Run the bash integration tests. Python 3 comes with the Command Line Tools
# and drives the pseudo-terminals; the shell under test is /bin/bash.
set -eu
exec python3 "$(dirname "$0")/p11.2.py" "$@"
