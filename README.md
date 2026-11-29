# KeyBridge HID

用 Mac 的键盘和内置触控板无线控制 Windows。KeyBridge HID 通过低功耗蓝牙（BLE HID）发送键盘、鼠标和手势操作。**Windows 只需蓝牙配对，不用安装软件，也不用连接 Wi‑Fi。**

## 连接与使用

需要 macOS 13 或更新版本，以及支持 BLE HID 的 Windows PC。

1. 解压 Mac 版安装包或按下方步骤构建，打开 `KeyBridge HID.app`，点「开始蓝牙配对」并允许蓝牙权限。
2. 在 Windows 打开「设置 → 蓝牙和设备 → 添加设备 → 蓝牙」，选择 `KeyBridge HID`（也可能显示为 Mac 的蓝牙名称）。
3. Mac 端显示「已就绪」后，点「控制 Windows」。首次使用时，在 macOS「隐私与安全性 → 辅助功能」允许 KeyBridge HID 捕获输入，并按系统提示授予所需权限。
4. 按 **Control + Option + Esc** 随时切回 Mac。

主窗口可以调整光标速度和手势设置，也可以在开始控制前用「测试按键 A」「测试移动」确认 Windows 已收到输入。

## 菜单栏快捷入口

点 macOS 菜单栏的**键盘图标**，即可查看蓝牙状态、开始配对或开关「控制 Windows」。关闭主窗口后，应用仍在菜单栏运行；点「打开主窗口」进入完整设置，点「退出」关闭应用。

## 手势

默认启用「转发多指手势（内置触控板）」，仅在控制 Windows 时识别。可在开始控制前关闭。

| 手势 | Windows 动作 |
| --- | --- |
| 双指滑动 | 垂直／水平滚动 |
| 双指捏合／张开 | 缩小／放大；默认发送 `Ctrl` + 加减键，也可改为 `Ctrl` + 滚轮 |
| 三指向左／右 | `Alt+Shift+Tab`／`Alt+Tab` 切换窗口 |
| 三指上推／下拉 | `Win+Tab` 任务视图／`Win+D` 显示或恢复桌面 |
| 四指向左／右 | `Win+Ctrl+←/→`，切换已有的虚拟桌面 |

手势以键鼠操作和快捷键转发，不模拟 Windows 精确式触控板，因此不读取 Windows 的自定义触控板手势。捏合缩放取决于目标应用支持的快捷键；可以在主窗口切换缩放方式并使用「测试放大」确认。多点触控识别使用 macOS 非公开接口，可用性可能随系统版本变化。

## 工作原理

开启「控制 Windows」后，Mac 通过 `CGEvent` 事件截获键盘、鼠标和滚轮输入，把多指手势转换为快捷键或滚轮操作，再统一编码为 HID 键鼠报告。`CoreBluetooth` 让 Mac 充当 BLE 外设，通过 GATT 提供标准 HID 服务（HID over GATT，服务 UUID `0x1812`）。Windows 配对后读取 HID 报告描述并订阅键鼠报告通知，由系统自带的蓝牙 HID 驱动将报告转成输入，因此不需要接收端软件。

## 本地构建与验证

在安装了 Xcode Command Line Tools 的 Mac 上，从仓库根目录构建并运行离线测试。产物是支持 Apple 芯片和 Intel 的本地签名应用，未经 Apple 公证。蓝牙配对与输入需在目标 Windows PC 上验证。

```sh
mkdir -p 'build/KeyBridge HID.app/Contents/MacOS'
mkdir -p 'build/KeyBridge HID.app/Contents/Resources'
cp Info.plist 'build/KeyBridge HID.app/Contents/Info.plist'
cp Resources/AppIcon.icns 'build/KeyBridge HID.app/Contents/Resources/'
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -parse-as-library -O -target "$arch-apple-macosx13.0" Sources/*.swift -o "build/KeyBridgeHID-$arch"
done
lipo -create build/KeyBridgeHID-arm64 build/KeyBridgeHID-x86_64 -output 'build/KeyBridge HID.app/Contents/MacOS/KeyBridgeHID'
codesign --force --sign - 'build/KeyBridge HID.app'
xcrun swiftc -swift-version 5 -parse-as-library \
  Sources/Reports.swift Sources/Capture.swift Sources/Gestures.swift Sources/Trackpad.swift \
  Tests/Verify.swift -o build/verify
build/verify
```
