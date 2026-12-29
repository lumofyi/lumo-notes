#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -d "/Applications/Xcode.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
elif [ -d "/Applications/Xcode-beta.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
elif [ -d "$HOME/Applications/Xcode-27.3/Xcode.app" ]; then
    export DEVELOPER_DIR="$HOME/Applications/Xcode-27.3/Xcode.app/Contents/Developer"
fi

TMP_BIN="$(mktemp -t lumo-notes-tests)"
trap 'rm -f "$TMP_BIN"' EXIT

SRC_FILES=()
for f in Sources/*.swift; do
    [ "$(basename "$f")" = "main.swift" ] && continue
    SRC_FILES+=("$f")
done

xcrun swiftc -DTESTING -swift-version 5 -target arm64-apple-macos13.0 "${SRC_FILES[@]}" Tests/main.swift -o "$TMP_BIN"
"$TMP_BIN"
