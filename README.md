# SimPanel

在 Mac 的 Codex 侧栏切换 Android 和 iOS 模拟器，或通过 USB 查看 iPhone 和 iPad 真机。点「+」选择设备，点标签切换。「×」只断开视图。支持鼠标操作和 XCUITest 真机测试。

**[3.0.0 版 iOS 演示 · 22 秒](https://github.com/XY2006DATE/CodexSimulatorPanel/releases/download/v3.0.0/SimPanel-demo.mp4)**　[使用说明](plugins/ios-simulator/README.md)　[English](#english)　[下载 v3.5.0](https://github.com/XY2006DATE/CodexSimulatorPanel/releases/tag/v3.5.0)

![SimPanel 在本地测试宿主中显示运行离线行程应用的 iPhone 模拟器](docs/preview.png)

演示右侧是运行中的插件和 Xcode 模拟器，左侧是测试步骤。示例应用仅用于录制。这个版本通过 GitHub 分发，尚未在 ChatGPT 插件目录上架。

## 在 Mac 上安装

1. 安装完整版 Xcode，完成首次启动。使用 iOS 模拟器时安装对应运行时。使用安卓时安装 Android SDK Platform-Tools、Emulator 和系统镜像，在 Android Studio 创建 AVD。
2. 使用支持本地插件和会话侧栏的 Codex 桌面版本。确认 `codex plugin --help` 可用。同名插件只启用一份，以免两个服务竞争。
3. 从终端安装固定版本。

```sh
codex plugin marketplace add https://github.com/XY2006DATE/CodexSimulatorPanel.git --ref v3.5.0
codex plugin add ios-simulator@simpanel-macos
```

完整退出并重开桌面应用，在**本地对话**右侧的「打开」列表中选择「SimPanel」或「模拟器」，或输入“列出本机模拟器，在右侧打开我的 iPad”。首次运行会在本机编译 Swift 与 Objective-C 源码，可能需要等几秒。侧栏无需 Device Hub、Python、独立浏览器窗口或辅助功能权限。

## 用法和限制

- [Android 模拟器](plugins/ios-simulator/README.md#android-模拟器)优先使用本机 gRPC 画面流。屏幕静止时等待更新，离开标签时暂停。gRPC 不可用时回退到 ADB。
- [真机镜像与自动测试](plugins/ios-simulator/README.md#真机镜像与自动测试)需要已配对的测试设备。仅查看屏幕无需安装运行器。启用鼠标或运行测试会在设备上安装本机开发签名的 PanelCheck-Runner，需要 XcodeGen 和开发签名。USB 鼠标控制还需要 libusbmuxd。操作会影响真实设备，请使用测试数据。
- 从早期版本升级后若遇到 Invalid parameters，请完整退出并重新打开桌面应用，让会话加载 3.5.0。

| 目标 | 操作 |
| --- | --- |
| 查看列表与详情 | 鼠标点按、长按、拖动，或用触控板滚动 |
| 检查横屏布局 | 点击工具栏的旋转箭头。应用本身需要支持该方向 |
| 保存清晰截图 | 点击相机，将不带外框的 PNG 保存到 `~/Pictures/模拟器截屏/` |
| 锁屏与唤醒 | 短按机身侧面的电源键 |
| 结束当前设备上的应用并关机 | 点击工具栏最右边的电源键。再次点击可开机 |
| 保留设备运行 | 关闭侧栏标签或让助手断开连接 |

目前支持单点输入。预览采用本地 MCP App 视图和 Canvas，Swift 服务单独处理取帧与触控队列，两者共用本地 stdio 连接。可选的并排与浮窗模式需要 macOS 辅助功能权限。插件依赖 Xcode 的私有模拟器接口，升级 Xcode 后可能需要适配。请用测试数据，宿主可获得设备信息，主动请求的截图可能进入对话。

**看不到入口时**，检查以下两条命令的输出，确认插件已启用，服务工作目录指向已安装的版本。菜单由桌面宿主管理。可以在本地会话中让助手查看 `simulator_status.serverVersion` 和侧栏取帧状态。

```sh
codex plugin list --marketplace simpanel-macos
codex mcp get ios-simulator --json
```

### 卸载

```sh
codex plugin remove ios-simulator@simpanel-macos
codex plugin marketplace remove simpanel-macos
```

卸载不会清除模拟器里的应用和数据。截图和编译缓存的清理方法见[隐私说明](PRIVACY.md)。

## English

SimPanel brings Android emulators, iOS simulators and USB screen mirroring to the Codex sidebar on macOS. Install full Xcode and a desktop host with local plugin support. For iOS simulation, install a runtime. For Android, create an AVD with Android Studio and install Platform-Tools and Emulator. Physical iPhone and iPad control and UI tests install a signed runner and require XcodeGen and development signing. USB mouse control also needs libusbmuxd. Run the two installation commands [above](#在-mac-上安装), restart the desktop app, and ask in a local thread, “Open my iPhone simulator in the side panel.”

Click or drag on the screen, rotate the device or save a native-resolution PNG with the camera button. The toolbar power button **shuts down** the selected simulator. Close the view instead to keep apps running. Only single-touch input is supported. Private Xcode APIs can change with each release. Use test data since the host can see device metadata and requested screenshots.

The v3.0.0 preview shows the actual plugin in a local test host with an offline sample app. This release is distributed through GitHub. No ChatGPT directory listing is implied.

## Development

Run the offline checks on macOS with Xcode and Node.js. They exercise the Swift service, window placement, sidebar controls and MCP messages without starting a device.

```sh
/bin/bash tests/test_swift.sh
node --test tests/test_sidebar_view.js tests/test_swift_protocol.js
```

The optional tab hover check uses Playwright and Chromium. Run `node --test tests/test_tab_hover.js` with `PANEL_BROWSER=chrome` for local Chrome. The separate mouse integration script requires a local sample app build that is not bundled.

[Review guide](docs/REVIEW.md) · [Development log](docs/DEVELOPMENT_LOG.md) · [Privacy](PRIVACY.md) · [Terms](TERMS.md) · [MIT](LICENSE) · [Issues](https://github.com/XY2006DATE/CodexSimulatorPanel/issues)
