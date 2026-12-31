# Development log

## 3.5.0 · 2026-12-31

- Added multi-device tabs with a shared hover background, Android AVD support, paired iPhone and iPad mirroring, mouse control and signed UI tests with progress and cancellation.
- Android streams the latest frame over HTTP/2 with separate touch and screenshot connections. Fixed drag cancellation during frame refresh. ADB provides a fallback.
- The running service keeps its panel in memory and accepts older versioned URIs. A regression test removes the original install directory before requesting the view again.
- Four Swift checks and 43 Node tests passed, including the browser hover check. Local device checks covered Android 15, iOS 27.2 simulation and a USB iPhone with a temporary test app. The desktop host must reload older services to pick up this version.

## 3.0.0 · 2026-12-25

First public source release of the macOS simulator sidebar, published under MIT. The package includes a Swift MCP service, Objective-C simulator adapters, the sidebar view, a local skill and optional AppKit windows. The sidebar has independent queues for screen rendering and touch dispatch. Both use the same stdio connection.

The local marketplace is `simpanel-macos`. The plugin identifier is `ios-simulator`. The package builds its native executables from source on first use. There are no bundled simulator runtimes or prebuilt executables.

### Verification

- macOS 27.3 on Apple silicon with Xcode 27.3 and the iOS 26.5 runtime.
- Four Swift checks passed, including placement, window restoration, device selection, gestures, recovery and shutdown. All 25 Node tests passed for the sidebar and Swift protocol.
- In a local test host with a temporary iPhone 17 Pro simulator, the service returned version 3.0.0 and delivered frames. Mouse input opened a list item and returned to the list. A drag revealed later items. Clockwise rotation produced a 2622 × 1206 PNG. Returning to portrait and disconnecting left the device running. The temporary device was removed after the test.

### Scope

The test host exercises the real sidebar component and service. The desktop app controls the location and availability of the menu entry. Other host versions, Xcode versions and Intel Macs have not been qualified by this release run. Public directory submission and review remain separate steps.
