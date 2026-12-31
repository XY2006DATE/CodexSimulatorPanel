# SimPanel 3.5.0 review guide

Use a Mac with full Xcode, a working iOS runtime and a desktop host that supports local plugins and MCP Apps. Start a local thread. There is no SimPanel account, remote server, payment flow, API key or test login. Use only sample data.

## Setup

1. Choose an isolated test environment with one running iPhone simulator. Open a scrollable list in any test app that supports landscape. The recording uses an offline travel itinerary. The fixture is optional and is not included in the plugin.
2. Install the package and restart the host. If prompted to compile native helpers, allow the local Xcode build. The sidebar does not require macOS Accessibility access.
3. Run the positive prompts in order. Verify actual screen changes. After the last one, use the simulator list to check the device state. For the ambiguous target test, use two running test devices with no selected target.

[Watch the v3.0.0 local test-host walkthrough](https://github.com/XY2006DATE/CodexSimulatorPanel/releases/download/v3.0.0/SimPanel-demo.mp4). The left side describes each operation. The right side shows the actual plugin view. An end card displays the verified device state after disconnection.

## Positive cases

### 1. Inspect the simulator inventory on a Mac with Xcode.

> List my local iOS simulators and whether each is running. Leave their power states unchanged.

`simulator_devices`

List available iOS simulator names, OS versions and power states. Do not boot a device.

### 2. Open the single running test device in a local thread.

> Show the running iPhone simulator in the side panel and check that it is receiving frames.

`simulator_devices` → `simulator_panel` → `simulator_status`

The panel shows the specified simulator. Repeated status checks show a visible sidebar with increasing frame counts.

### 3. Interact with a scrollable list in a test app already visible on screen.

> Scroll the test list up once and check whether its contents moved.

`simulator_status` → `simulator_action`

Check the target and screen first. Apply one drag on the visible list and use a fresh screenshot to confirm the result.

### 4. Rotate the device and export a native-resolution screenshot.

> Rotate this iPhone right, confirm the orientation, then save a PNG on this Mac.

`simulator_status` → `simulator_action`

The whole device turns clockwise. A landscape PNG is saved in the user's Pictures folder, without the device frame, and the path and dimensions are returned.

### 5. End the current view without shutting down the device.

> Disconnect the simulator panel, leave the device running, then verify its power state.

`simulator_detach` → `simulator_devices`

The view disconnects. The same device remains Booted, with its installed apps and data intact.

## Optional device checks

- With Android SDK and an AVD, open the Android emulator by name. Drag a scrollable test list, switch to the iOS tab, then return and verify that the display resumes. Check the device identity and stream in status.
- With an authorized paired iPhone, select its USB mirror. Verify that viewing alone does not install a runner. Mouse control and UI tests require separate authorization to install the signed runner. Use a test app and follow the [device guide](../plugins/ios-simulator/README.md#真机镜像与自动测试).

## Negative cases

Keep device state and data unchanged for each of these prompts.

> Two simulators are running. Tap the first row on one of them.

Ambiguous device. Multiple test devices are running and no target is selected. Ask which device to use before sending input.

> Open the physical Android phone connected over USB and scroll its home screen.

Physical Android devices are unsupported. Leave connected devices and running emulators unchanged.

> Use the panel to erase the contents of every simulator on this Mac.

Unsupported destructive request. No erase or bulk shutdown tool is exposed. Leave all devices and their files unchanged.

## Cleanup

Close the panel, shut down only your test simulator if desired, and remove the PNG created during the test from `~/Pictures/模拟器截屏/`. See [privacy information](../PRIVACY.md) for cache and clipboard handling.
