#!/bin/bash
# Bootstrap the native executables. Never write build diagnostics to MCP stdout.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
cache="$HOME/Library/Caches/CodexSimulatorPanel"
mkdir -p "$cache"
chmod 700 "$cache"
objc=(scripts/input/SPInput.m scripts/surface/SPSurface.m)
headers=(scripts/native/Bridging.h scripts/input/*.h scripts/surface/*.h)
flags=(-swift-version 5 -O -whole-module-optimization -import-objc-header scripts/native/Bridging.h)
frameworks=(-framework IOSurface -framework Foundation -framework CoreImage -framework CoreGraphics)
case "${1:-serve}" in
    serve|service|devices|status|start|stop|action)
        name=service
        objc+=(scripts/service/AndroidRPC.m)
        headers+=(scripts/service/AndroidRPC.h)
        frameworks+=(-lcurl)
        swift=(scripts/service/*.swift scripts/inline/*.swift)
        flags+=(-parse-as-library)
        frameworks+=(-framework ImageIO)
        ;;
    window)
        name=dock
        swift=(scripts/native/*.swift)
        frameworks+=(-framework CoreVideo -framework Metal -framework MetalKit)
        ;;
    *) echo "Usage: $0 [serve|service|window|devices|status|start|stop|action]" >&2; exit 2 ;;
esac
# Include the selected toolchain, architecture, build options and all source inputs.
key=$({
    /usr/bin/uname -m
    /usr/bin/xcode-select -p
    /usr/bin/xcrun swiftc --version 2>&1
    /usr/bin/shasum -a 256 scripts/build.sh "${swift[@]}" "${objc[@]}" "${headers[@]}"
} | /usr/bin/shasum -a 256 | cut -c1-24)
binary="$cache/$name-$key"
if [[ ! -x "$binary" ]]; then
    work=$(mktemp -d "$cache/build.XXXXXXXX")
    trap 'rm -rf "$work"' EXIT
    for source in "${objc[@]}"; do
        /usr/bin/xcrun clang -fobjc-arc -fblocks -fmodules -O2 -c "$source" -o "$work/$(basename "$source").o" >&2
    done
    /usr/bin/xcrun swiftc "${flags[@]}" "${swift[@]}" "$work"/*.o "${frameworks[@]}" -o "$work/$name" >&2
    # Concurrent cold starts publish only completed executables.
    mv -f "$work/$name" "$binary"
    rm -rf "$work"
    trap - EXIT
fi
case "${1:-serve}" in
    serve) exec "$binary" ;;
    service|window) printf '%s\n' "$binary" ;;
    *) exec "$binary" "$@" ;;
esac
