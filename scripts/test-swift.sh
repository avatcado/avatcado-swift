#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
options=(--enable-swift-testing --disable-xctest --xunit-output .build/tests.xml)
if [[ "$(uname -s)" == Darwin && "$(xcode-select -p)" == /Library/Developer/CommandLineTools ]]; then
    # The standalone tools ship Testing outside SwiftPM's default framework search path.
    tools="$(xcode-select -p)"
    frameworks="$tools/Library/Developer/Frameworks"
    options+=(-Xswiftc "-F$frameworks" -Xswiftc -plugin-path -Xswiftc "$tools/usr/lib/swift/host/plugins/testing")
    options+=(-Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks")
    if [[ ! -d "$frameworks/_Testing_Foundation.framework/Modules" ]]; then
        options+=(-Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays)
    fi
fi
swift test -j 2 --disable-index-store -Xswiftc -warnings-as-errors "${options[@]}"
