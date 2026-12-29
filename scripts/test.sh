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
# Its own build folder: these flags differ from `swift build`'s, so sharing one
# would rebuild everything each time.
build=(--scratch-path .build/tests)

# These don't need the build, so they run alongside it.
# Every piece of on-screen text must be translated into every language.
/usr/bin/python3 scripts/check-localization.py & localization=$!
# Only SafeFile may move, replace or delete files.
/usr/bin/python3 scripts/check-file-safety.py & safety=$!

status=0
swift build "${build[@]}" --build-tests ${flags[@]+"${flags[@]}"} && swift test "${build[@]}" --skip-build || status=1
wait "$localization" || status=1
wait "$safety" || status=1
exit "$status"
