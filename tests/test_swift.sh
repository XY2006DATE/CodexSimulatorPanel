#!/bin/bash
# Offline checks for real Swift code paths with in-memory window and HID fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/simulator-swift.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
base=plugins/ios-simulator/scripts
service="$base/service"
native="$base/native"
flags=(-swift-version 5 -parse-as-library -warnings-as-errors)
for test in Placement SplitSessionTests; do
    sources=("$native/Windows.swift")
    if [[ "$test" == SplitSessionTests ]]; then sources+=("$native/SplitSession.swift"); fi
    /usr/bin/xcrun swiftc "${flags[@]}" "${sources[@]}" "tests/$test.swift" -o "$out/$test"
    "$out/$test"
done
/usr/bin/xcrun swiftc "${flags[@]}" "$service"/{Shared,Devices,ExternalWindow}.swift tests/DeviceTests.swift -o "$out/devices"
"$out/devices"
for source in "$base/input/SPInput.m" "$base/surface/SPSurface.m" "$service/AndroidRPC.m"; do
    /usr/bin/xcrun clang -fobjc-arc -fblocks -fmodules -O2 -c "$source" -o "$out/$(basename "$source").o"
done
/usr/bin/xcrun swiftc "${flags[@]}" -import-objc-header "$native/Bridging.h" \
    "$base"/inline/*.swift "$service"/{Shared,Protocol,Devices,Android,AndroidScreen,Physical,USBVideo,DeviceMouse,ExternalWindow,Session,Sidebar}.swift \
    tests/SessionTests.swift "$out"/*.o -framework IOSurface -framework CoreImage -framework ImageIO \
    -framework CoreGraphics -framework Foundation -lcurl -o "$out/sessions"
HOME="$out" CFFIXED_USER_HOME="$out" "$out/sessions"
