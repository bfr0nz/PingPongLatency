#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -m) == arm64 && $(uname -s) == Darwin ]] || exit 1
swift build -c release --product Latency
bin=$(swift build -c release --show-bin-path)
app="dist/Ping Pong Latency.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp "$bin/Latency" "$app/Contents/MacOS/Latency"
[[ $(lipo -archs "$app/Contents/MacOS/Latency") == arm64 ]]
cp Scripts/Info.plist "$app/Contents/"
swift Scripts/Icon.swift
iconutil -c icns .build/Latency.iconset -o "$app/Contents/Resources/Latency.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" dist/PingPongLatency-arm64.zip
