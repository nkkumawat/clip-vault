#!/bin/bash
# Runs the test suite (Swift Testing; works with Xcode or the Command Line Tools).
set -euo pipefail
cd "$(dirname "$0")/.."
swift test "$@"
