---
name: ios-simulator
description: 在 Mac 上开发或测试 Android 和 iOS App 时，在会话侧栏打开安卓 AVD 或 iOS 模拟器，切换设备、点按、滑动、启动应用和截屏。另支持 iPhone 和 iPad USB 实时镜像、鼠标控制和 XCUITest。
---

# Android 和 iOS 模拟器

## Android 模拟器（3.4.0 起）

- 3.5.0 起，`simulator_status` 的 `streaming=true` 表示当前 Android 视图使用连续推送。静止时会等待新画面。若升级后打开面板直接显示 Invalid parameters，先检查实际运行的服务是否仍早于 3.5.0，完整退出并重开桌面应用可以加载已安装版本。

- 用户提到 Android、安卓或 AVD 时，先调用 `simulator_devices` 查找 `kind=android`，将目标的 `android:名称` 原样传给 `simulator_panel`。空参数仍走 iOS 默认选择。跳过 MissingImage 和 Ambiguous。面板可以在后台启动已关机的本机 AVD。
- 核对目标 `udid`、`visible` 和当前画面后使用 `simulator_action`。支持 home、tap、drag、screenshot、capture、rotate、button 和 launch。launch 的 bundle_id 为已安装应用的 Android 包名。button 可用 back、recents、volumeUp、volumeDown、lock。stream 为 grpc 时可实时触控，为 adb 时低速预览并在松开后发送手势。操作后核对画面。
- Android 仅支持侧栏模拟器。独立窗口、物理设备及下方 XCUITest 流程仅适用于 Apple 平台。

## 在会话里打开

- 开发、调试和演示时按需调用 `simulator_panel`。空参数会优先连接正在运行的设备。用户指定设备或项目有多个候选设备时，用 `simulator_devices` 确认后传入 `udid`。插件在后台启动已关机的设备。
- Codex 负责展示会话侧栏。保持现有窗口和全屏状态，不要另外创建空白标签、打开网页或文档，也不要用窗口覆盖会话。不要从对话直接调用组件专用的 `simulator_viewer`。
- 用 `simulator_status` 检查设备、`mode`、`visible` 和 `frames`。只有 `mode=sidebar` 且最近有帧请求才说明组件正在取画面。工具返回入口描述无法证明用户已看到菜单或画面。
- 从 3.0.0 起，侧栏服务由 Swift 运行，触控与画面分别排队。核对新版本时检查 `serverVersion`，安装目录的版本可能与已打开的会话不同。`frames` 包含未变化的画面，不能直接用来计算实际显示帧率。
- 如果当前会话没有加载入口工具，检查本地插件是否已启用。更新本地插件后需要重启桌面应用并使用本地对话。直接运行命令行脚本不能打开会话侧栏，避免自动退回独立窗口。
- 从 2.6.2 起，工具栏最右端的电源图标会直接关闭当前模拟器，结束这台设备上的应用。显示「已关机」后再点可启动同一台设备。左边两个箭头分别向左和向右旋转整个设备。机身电源键只负责锁屏与唤醒。
- 关闭侧栏标签或使用 `simulator_detach` 只断开视图，设备和应用继续运行。需要确认设备已关机时，用 `simulator_devices` 核对指定 UDID 的状态为 `Shutdown`。

## 多设备与真机测试（3.1.0 起）

- 点「+」添加或查找设备，点标签切换，「×」仅断开对应视图。优先用 `simulator_status(udid)` 检查目标的 `visible` 和 `sessions`，用 `simulator_detach(udid)` 精确断开。后台标签暂停取帧。用户要求 iOS 模拟器时只选 `kind=simulator`。
- 用户明确要求真机时，使用 `simulator_devices` 查找 `kind=physical`，向 `simulator_panel` 传实际硬件 UDID。配对不代表在线。需要解锁、信任 Mac 和开发者模式。只检查测试所需的画面，避免展示私人内容。真机不支持模拟器独立窗口、关机、旋转和机身按键。
- 3.2.0 起，`simulator_status` 中的 `stream=usb` 表示使用 USB 屏幕视频流，`snapshot` 表示低速截屏预览。若用户想亲自操作，在「USB 实时」画面点「启用鼠标」会安装签名的测试运行器，等待「鼠标已开」后可点击、拖动和滚轮滑动。滑动在松开时提交。真机鼠标需要数据线、libusbmuxd、XcodeGen 和开发签名。检查 `mouse` 的 off、starting 或 ready 状态。手动鼠标操作仅限视图，不从对话调用 `simulator_viewer`。运行自动化测试前需在工具栏关闭鼠标控制。
- 用户要求自动测试时，先核对目标项目的 bundle ID、测试范围、设备和前台状态。按需用 `simulator_action` 的 `launch` 启动已安装的 App，`screenshot` 检查当前页面。只有明确授权的真机测试才使用 `action=test`。测试会签名并安装独立的 XCUITest 运行器，需要本机 XcodeGen 和包含该设备的通配开发描述文件。只查看镜像无需安装运行器。
- 一次 `test` 传入 `udid`、`bundle_id` 和 `steps`。用 1 到 12 步描述操作，例如 `[{"action":"expect","element":"nextButton"},{"action":"tapElement","element":"nextButton"},{"action":"expect","element":"confirmationTitle"}]`。优先使用准确的辅助功能标识或唯一名称。也可用 `tap` 加 x、y 和可选 duration，或 `drag` 加 x、y、ex、ey，均按应用区域归一化。最后一步必须为 `expect`。只在返回 Passed 后报告通过。测试激活应用并保留其状态，失败或被打断时先复查画面，避免重复执行有副作用的步骤。
- 3.3.0 起，`expect` 和 `tapElement` 可传 `timeout`（1 至 15 秒，默认 6 秒），后者等待唯一匹配的控件启用且可点击。测试总时限为 110 秒。通过 `simulator_status` 的 `testProgress` 查看当前步骤、总步数和耗时。用户可点工具栏红色方块请求停止并保留镜像，已执行的步骤无法撤回。
- 跨标签切换不会中止已发起的真机测试。关闭该真机连接会请求取消。未获得明确授权时，不发送消息、不付款、不删除数据。

## 模拟器操作与测试

`simulator_action` 需要已确认的设备 `udid` 和动作 `action`。用 `launch` 加 `bundle_id` 启动已安装应用，`home` 回主屏幕，`screenshot` 按需查看一帧。点按用 `tap` 加 `x`、`y`，拖动用 `drag` 再加 `ex`、`ey`。以左上角为原点，坐标按屏幕宽高归一化到 0 至 1。可选 `duration` 为 0.05 至 2 秒。

操作前核对设备和界面，回执只能说明事件已发送。使用样例数据做测试，根据实际画面判断页面是否切换。用户正在操作或动作超时后先重新检查，避免重复点按。发送消息、付款和删除数据等操作需要明确授权。

侧栏 2.6.0 起，可用 `rotate` 加 `direction=left` 或 `right` 旋转 90°，用 `button` 加 `button=lock`、`volumeUp` 或 `volumeDown` 短按机身按键。转向后核对 `simulator_status.rotation` 和新画面再操作，点按位置始终按当前显示方向计算。用户要求保存截屏时用 `capture`，将原生分辨率 PNG 保存到 Mac 的 `~/Pictures/模拟器截屏/` 并返回 `path`、`width` 和 `height`。单纯检查界面用 `screenshot`，无需写入图片文件。

## 可选独立窗口

仅在用户明确要求时调用 `simulator_window`，指定 `mode=floating` 或 `mode=split`。后者可能临时退出系统全屏并改变窗口尺寸。两者均可用 `compact=true` 缩小设备。切换前检查并断开上一个视图。
