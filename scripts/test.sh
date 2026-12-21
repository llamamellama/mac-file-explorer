#!/bin/bash
# Runs the tests.
#
# With only the Command Line Tools, the compiler sometimes can't reach the
# Swift Testing macro plugin through its plugin server ("plugin for module
# 'TestingMacros' not found"). Loading the plugin library directly avoids that.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=()
plugin="$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ -f "$plugin" ]]; then
    flags=(-Xswiftc -load-plugin-library -Xswiftc "$plugin")
fi
swift build --build-tests ${flags[@]+"${flags[@]}"}
swift test --skip-build
# Every piece of on-screen text must be translated into every language.
/usr/bin/python3 scripts/check-localization.py
