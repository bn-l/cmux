#!/usr/bin/env bash
set -euo pipefail

# Runs the tests/ suite against its own tagged Debug build of cmux (default tag
# tests-v1), and only that build. Same contained runner as run-tests-v2.sh: it
# never kills or connects to any other cmux process or socket.
#
# Usage: ./scripts/run-tests-v1.sh [--tag <tag>] [--derived-data <path>] [--no-build] [tests/test_x.py ...]

exec "$(dirname "$0")/run-tests-v2.sh" --suite tests --tag tests-v1 "$@"
