# iOS 模拟器

从本地对话右侧的「打开」菜单选择「模拟器」，或让 Codex 在会话侧栏打开模拟器。可直接在画面上点按、长按、拖动或滚动。收起侧栏或关闭内容标签时，设备和应用继续运行。

## 工具栏与机身按键

- 顶部从左到右依次为主屏幕、截屏、向左旋转、向右旋转和设备电源。两个箭头每次将画面、外框和机身按键一起转动 90°。开启系统的「减弱动态效果」时直接切换方向。首次连接会读取设备方向。旋转依赖 Xcode 的 `devicectl device orientation`。只支持竖屏的应用仍由系统决定是否转向。
- 点击右上角电源图标会立即关闭当前模拟器，结束这台设备上运行的应用。系统确认关机后显示「已关机」。再点一次可启动同一台设备，已安装的应用和保存的数据会保留。
- 相机图标将原始分辨率的 PNG 存到 Mac 的 `~/Pictures/模拟器截屏/`。文件按当前方向保存，画面不含外框、鼠标和工具栏。
- 点击机身外沿的音量加、音量减或电源键可执行一次短按。电源键控制锁屏与唤醒，唤醒后从屏幕底部向上拖动即可进入系统。按键位置随机身旋转。
- 以上新增控制适用于会话侧栏。独立浮窗和并排窗口沿用原有操作。

## 会话侧栏

插件通过 [OpenAI 会话入口](https://github.com/openai/mcp-extensions/blob/main/docs/spec.md#thread-entrypoint)提供内容。Codex 管理标题、开合、位置和内容标签。插件不占用空白页，不弹出独立窗口，不调整 Codex 窗口或系统全屏。

3.0.0 起，MCP 服务、会话管理、设备控制和画面处理在一个常驻 Swift 进程内运行。Objective-C 负责接入 CoreSimulator 和 SimulatorKit。每个会话使用独立的串行队列读取 IOSurface 并压缩 JPEG，触控和定时手势由主队列按顺序发送。编码和设备启动都不占用触控队列。图像响应在后台打包，最后与其他 MCP 消息共用宿主的标准输出，按整行写入。宿主读取速度仍会影响回执时间。

侧栏使用本地打包的 MCP App 视图，按可用尺寸和屏幕像素密度等比取图，单帧最多 500 万像素。机身边框位于触控区域以外。视图使用 HTML Canvas，无需浏览器窗口、HTTP 服务、Device Hub 或 Simulator.app。实际帧率受宿主调度、解码和屏幕刷新影响。

需要 macOS、Xcode 和已安装的 iOS 运行时。首次启动时，`scripts/build.sh` 将 Swift 程序编译到 `~/Library/Caches/CodexSimulatorPanel/`，后续按源码、工具链和处理器架构复用编译结果。启动脚本通过 `exec` 交给 Swift 服务，运行时无需 Python。升级 Xcode 后应重新验证。侧栏无需 macOS 辅助功能权限。当前支持单点输入，暂不支持多指和 Mac 键盘透传。

## 设备与操作

| 工具 | 作用 |
| --- | --- |
| simulator_panel | 打开会话侧栏入口，可指定 udid，允许空参数 |
| simulator_devices | 查询本机设备及开关机状态 |
| simulator_status | 查看当前连接的设备、显示模式、侧栏服务版本、最近画面的像素尺寸和取帧次数 |
| simulator_action | 启动应用、回主屏幕、点按、拖动、读取截图，或在侧栏旋转、按键和保存截屏 |
| simulator_detach | 断开当前连接，保留设备及应用 |
| simulator_window | 仅按明确要求打开独立的原生窗口 |

有且仅有一台运行中的设备时优先连接这台设备。有多台时尝试匹配上次独立窗口连接的设备，无法决定时可让 Codex 指定目标。若全部关机，优先恢复上次使用的设备，否则选择可用的较新 iPhone 并在后台开机。

`simulator_viewer` 供侧栏组件使用。连接标识和连续画面通过结果的 `_meta` 交给组件。需要 Codex 核对画面时，使用 `simulator_action` 的 `screenshot` 返回一张图。组件不可见时暂停取帧，长时间空闲会释放连接。意外断开后可点击电源图标重新连接。自动输入需要先核对可见设备的 UDID 和屏幕内容。

从 2.5.4 开始，自动点按和拖动期间可以继续刷新侧栏。鼠标按下会接管同一设备的触控，正在执行的自动手势会中止。同一设备同时只执行一个手势，重复请求不会排队。断开连接也会中止动作。

升级后可以用 `simulator_status` 的 `serverVersion` 核对当前侧栏实际运行的版本。旧版服务没有这个字段。`frames` 统计取帧响应，静止时也会包含画面未变化的响应，不能直接据此计算显示帧率。

## 入口检查

1. 在项目目录用 `codex plugin list --marketplace simpanel-macos` 核对版本和启用状态，用 `codex mcp get ios-simulator --json` 确认加载路径。
2. 更新本地插件后，完整退出并重开桌面应用，进入本地对话。在「打开」的完整菜单中查找「模拟器」。本机安装不会同步给云端对话。
3. 若入口仍缺失，可核对插件在 `~/Library/Caches/CodexSimulatorPanel/sidebar-<版本>/` 中的空文件时间。它们分别表示收到工具列表查询、读取视图、调用入口和建立设备连接。仅记录最近一次成功时间，不记录入参、设备、截图或会话内容。命令行测试也会更新这些时间，不能据此判断菜单是否可见。

## 可选的独立窗口

明确需要并排或悬浮时才使用 `simulator_window`。这两种模式使用 AppKit 和 Metal，需要辅助功能权限。并排模式可能临时退出系统全屏，退出时尝试恢复原布局。如果手动改过窗口尺寸，会保留调整。空间不足时停止，避免自动切到浮窗。

以下命令仅管理独立窗口。启动前将 Codex 主窗口切到前台。

```sh
/bin/bash scripts/build.sh devices
/bin/bash scripts/build.sh start --mode split
/bin/bash scripts/build.sh status
/bin/bash scripts/build.sh stop
```

将 `split` 换为 `floating` 可使用浮窗。可选参数有 `--udid <UDID>` 和 `--compact`。
