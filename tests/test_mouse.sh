#!/bin/bash
# Run with a local XCloudy Debug-iphonesimulator/XCloudy.app.
# Set SP_MOUSE_OUTPUT to an existing directory to retain sample UI snapshots.
set -euo pipefail
if [[ $# != 1 || ! -f "$1/Info.plist" ]]; then
    echo "Usage: $0 path/to/Debug-iphonesimulator/XCloudy.app" >&2
    exit 2
fi
app=$1
bundle=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Info.plist")
if [[ "$bundle" != xcloudy.cn.app ]]; then
    echo "This test requires the XCloudy sample account fixture." >&2
    exit 2
fi
tests=$(cd "$(dirname "$0")" && pwd)
scripts="$tests/../plugins/ios-simulator/scripts"
native="$scripts/native"
build=$(mktemp -d "${TMPDIR:-/tmp}/simulator-mouse.XXXXXXXX")
udid=""
cleanup() {
    if [[ -n "$udid" ]]; then
        xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
        xcrun simctl delete "$udid"
    fi
    rm -r "$build"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

xcrun clang -fobjc-arc -fblocks -fmodules -O2 -c "$scripts/input/SPInput.m" -o "$build/input.o"
xcrun clang -fobjc-arc -fblocks -fmodules -O2 -c "$scripts/surface/SPSurface.m" -o "$build/surface.o"
xcrun swiftc -swift-version 5 -parse-as-library -import-objc-header "$native/Bridging.h" \
    "$native/Phone.swift" "$native/Display.swift" "$native/Touch.swift" "$tests/MouseIntegration.swift" \
    "$build/input.o" "$build/surface.o" -framework IOSurface -framework CoreGraphics -framework CoreVideo \
    -framework CoreImage -framework Metal -framework MetalKit -o "$build/MouseIntegration"

echo "Preparing an isolated iPhone 17e (iOS 26.5)…"
udid=$(xcrun simctl create "Mouse QA ${build##*.}" com.apple.CoreSimulator.SimDeviceType.iPhone-17e \
    com.apple.CoreSimulator.SimRuntime.iOS-26-5)
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl install "$udid" "$app"
xcrun simctl launch "$udid" "$bundle" -sampleAccount -sampleTab services >/dev/null
"$build/MouseIntegration" "$udid"
