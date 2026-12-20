#!/bin/bash
# Runs the tests. The Command Line Tools sometimes fail to load the Swift
# Testing macro plugin ("plugin for module 'TestingMacros' not found"). A
# second try works, so the test build is retried once on that error.
set -uo pipefail
cd "$(dirname "$0")/.."
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
if ! swift build --build-tests >"$log" 2>&1; then
    if grep -q "plugin for module 'TestingMacros' not found" "$log"; then
        echo "Retrying the test build (known Command Line Tools plugin issue)…"
        swift build --build-tests || exit 1
    else
        cat "$log"
        exit 1
    fi
fi
swift test --skip-build
