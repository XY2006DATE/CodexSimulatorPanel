# SimPanel privacy notice · 隐私说明

**SimPanel 3.5.0 · XY2006DATE**

## English

SimPanel runs on your Mac. It has no developer-operated backend or analytics. The plugin does not send simulator data to XY2006DATE.

- **Live view.** The plugin reads the selected device’s display and handles gestures, button presses and app launches. It sends preview frames to the host’s sidebar through a local MCP connection. The preview uses memory and creates no video recording.
- **Tool results.** The host can receive device names, identifiers, OS versions, status and file paths. The `screenshot` tool action returns an image that can enter the conversation. The host and the apps you test have their own data handling and retention practices. Use test accounts and keep secrets off screen.
- **Saved images.** The sidebar camera and `capture` save PNG files in `~/Pictures/模拟器截屏/`. The optional window’s copy command replaces the Mac clipboard with a screenshot. Delete saved files and clear the clipboard separately.
- **Cache.** `~/Library/Caches/CodexSimulatorPanel/` holds compiled programs and timestamp markers. Optional windows also store device and layout status there. The plugin normally removes temporary commands, replies and JPEGs after each request. After closing the windows and quitting the host, you can delete this cache. This leaves simulator data and host conversation history intact.

Android control uses the local emulator controller or ADB. USB mirroring reads the paired device screen and may prompt for video access. Mouse control and physical UI tests use local signing and install a runner on the selected device. The plugin reads local development profiles to select a team. Temporary test plans and reports are cleaned up after testing. The runner may remain on the device and can be removed manually. Test actions can affect real accounts.

The sidebar requires no macOS Accessibility permission. Optional floating and side-by-side windows use it to locate the host window and, in side-by-side mode, adjust its layout. You can revoke access in macOS Privacy & Security settings.

## 中文

SimPanel 在你的 Mac 上运行。开发者没有为插件设置数据接收服务或使用分析。插件不会向 XY2006DATE 发送模拟器数据。

- **实时画面。** 插件读取所选设备的屏幕，处理手势、按键和应用启动请求，通过本机 MCP 连接把预览画面交给宿主侧栏。预览使用内存，不会录制视频。
- **工具结果。** 宿主可收到设备名称、标识符、系统版本、状态和文件路径。`screenshot` 操作返回的图片可能进入对话。宿主和被测应用各自处理和保留数据。建议使用测试账号，避免在屏幕上显示敏感信息。
- **保存图片。** 侧栏相机和 `capture` 操作将 PNG 保存至 `~/Pictures/模拟器截屏/`。独立窗口的复制功能会用截图替换 Mac 剪贴板内容。请分别删除保存的文件和清理剪贴板。
- **缓存。** `~/Library/Caches/CodexSimulatorPanel/` 保存编译程序和时间标记。独立窗口还会保存设备与布局状态。插件通常在请求结束时删除临时命令、回执和 JPEG 文件。关闭独立窗口并退出宿主后，可删除该缓存。清理缓存不会删除模拟器数据或宿主的对话记录。

Android 使用本机模拟器控制接口或 ADB。USB 镜像读取配对设备画面，系统可能请求视频权限。真机鼠标控制和自动测试会使用本机开发签名，在所选设备上安装测试运行器。插件会读取本机开发描述文件以匹配签名团队。临时测试计划和报告在使用后清理，设备上可能保留运行器，可手动移除。测试操作可能影响真实账号。

侧栏无需 macOS 辅助功能权限。可选的浮窗和并排模式通过该权限定位宿主窗口，并排模式还会调整窗口布局。可在 macOS「隐私与安全性」设置中撤销授权。

**Contact · 联系方式**　[GitHub Issues](https://github.com/XY2006DATE/CodexSimulatorPanel/issues) is public. Please redact private information. 反馈内容公开，请先移除个人信息和敏感数据。
