# KeyBridge HID 0.2.3

这是独立的 **Mac → Windows 蓝牙键鼠** 原型。Mac 作为低功耗蓝牙 HID 外设，Windows 使用系统自带的 HID 支持；**没有 Windows 接收端，不需要 Wi‑Fi**。0.2.3 保持原有蓝牙名称和 HID 报告不变，已配对的设备先直接重连，不必先移除记录。

## 菜单栏快捷入口

应用运行时，点 macOS 菜单栏的**键盘图标**即可打开快捷面板。它和主窗口共用同一个连接：可以开始配对、查看连接状态，并在 Windows 已就绪时打开「控制 Windows」。控制期间按 **Control + Option + Esc** 切回 Mac。关闭主窗口不等于退出；点面板里的「打开主窗口」可回到完整设置，点「退出」才会关闭应用和菜单栏图标。

## 手势

默认启用「转发多指手势（内置触控板）」，仅在控制 Windows 时识别。可在开始控制前关闭。

| 手势 | Windows 动作 |
| --- | --- |
| 双指滑动 | 原有的垂直／水平滚动 |
| 双指捏合或张开 | 缩小／放大；默认用 `Ctrl` + 加减键，也可改为 `Ctrl` + 滚轮 |
| 三指向左／右 | `Alt+Shift+Tab`／`Alt+Tab` 切换窗口 |
| 三指上推／下拉 | `Win+Tab` 任务视图／`Win+D` 显示或恢复桌面 |
| 四指向左／右 | `Win+Ctrl+←/→`，切换已有的虚拟桌面 |

这不是 Windows 精确式触控板，也不会继承 Windows 设置中的自定义触控板手势。手势使用 Mac 非公开的多点触控接口，系统版本变化可能影响可用性；如果接口或内置设备不可用，普通键鼠仍能用。若有手势触发了 Mac 本机的 Mission Control 或切换空间，可在 Mac 的「系统设置 → 触控板 → 更多手势」关闭冲突项，不需要改 Windows 设置。

### 捏合不生效怎么查

1. Windows 打开 Edge 或 Chrome，保持页面有焦点。Mac 端连接后、还没点「控制 Windows」时，点「测试放大」。滚轮模式需要光标停在目标窗口内。
2. 如果页面放大，再点「控制 Windows」做捏合或张开。Mac 会显示识别到的方向，以及是系统捏合事件还是触控点识别。两个来源不会为同一个动作同时发送缩放。
3. 如果测试按钮也不放大，先换另一种缩放方式，或确认目标应用是否支持该快捷键。若按钮可用但 Mac 一直显示「尚未发送捏合缩放」，请检查 Mac「系统设置 → 触控板 → 滚动缩放 → 放大或缩小」。即使系统没有产生捏合事件，KeyBridge 也会尝试用内置触控点识别。

## 第一次试用

1. 完全退出 Mac 上的 BT Remote 和旧版 KeyBridge。如果 Windows 已经配对过 BT Remote 或同一台 Mac，在「设置 → 蓝牙和设备」先移除对应的旧记录（不要移除其他键鼠）。旧记录可能仍缓存原来的 HID 报告描述。
2. 在 Mac 解压 `KeyBridge-HID-0.2.3-Mac.zip`，打开 `KeyBridge HID.app`，点「开始蓝牙配对」，按提示允许蓝牙。需要 macOS 13 或更新版本。包是本地签名，未经 Apple 公证；如果系统拦截且你确认文件来自此次交付，可在「系统设置 → 隐私与安全性」中为此应用选择「仍要打开」（如系统提供）。
3. 在 Windows 打开「蓝牙和设备 → 添加设备 → 蓝牙」，选择 `KeyBridge HID`。如果显示的是 Mac 的蓝牙名称，则选择该设备。Windows 需要支持 BLE HID 的蓝牙适配器。
4. Mac 界面出现**键盘订阅 ≥ 1、鼠标订阅 ≥ 1**，并显示「已就绪」，才表示同一主机已订阅两种 HID 报告。先在 Windows 打开记事本，再在 Mac 点「测试按键 A」和「测试移动」。测试无需辅助功能权限。
5. 两项测试有反应后，在 Mac 点「控制 Windows」。首次需在「隐私与安全性 → 辅助功能」允许此 App；如果事件捕获仍失败，再检查「输入监控」。按 **Control + Option + Esc** 切回 Mac。

## 如果显示配对成功，但还没反应

- **两项订阅均为 0，且描述读取为 0**：Mac 未看到主机读取报告描述或订阅输入。确认旧应用已退出、Windows 配对的是当前 Mac 上的 HID 广播。移除旧记录后，退出并重开 KeyBridge HID，再从 Windows 发起配对。如果仍不行，关开两端蓝牙再试；这会暂时断开正在使用的蓝牙设备。
- **有描述读取、只订阅一项或没有订阅**：Windows 发现了部分服务，但尚未完成键鼠绑定。请记录三个数字以及 Windows 版本、蓝牙适配器型号。别下载或安装第三方驱动来试。
- **两项都已订阅，但测试无反应**：先确认记事本有焦点、Windows 处于普通桌面、只有这一台主机连着。测试提示只表示 App 提交了报告，不代表 Windows 已应用它。
- **能用但慢移跳格**：先把 App 的光标速度从 `1.0×` 调到 `0.7×` 试试。App 会累计缩放后未满一格的小位移，不会在每个触控板事件上直接截断；连续输入由蓝牙连接的实际频率决定。

## 本地构建与验证

需要 macOS 和 Xcode Command Line Tools。协议报告、队列、慢移累积可以离线测试；真正的系统配对、HID 绑定和光标手感必须在目标 PC 上验证。

```sh
mkdir -p 'build/KeyBridge HID.app/Contents/MacOS'
cp Info.plist 'build/KeyBridge HID.app/Contents/Info.plist'
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -parse-as-library -O -target "$arch-apple-macosx13.0" Sources/*.swift -o "build/KeyBridgeHID-$arch"
done
lipo -create build/KeyBridgeHID-arm64 build/KeyBridgeHID-x86_64 -output 'build/KeyBridge HID.app/Contents/MacOS/KeyBridgeHID'
codesign --force --sign - 'build/KeyBridge HID.app'
xcrun swiftc -swift-version 5 -parse-as-library Sources/{Reports,Capture,Gestures,Trackpad}.swift Tests/Verify.swift -o build/verify
build/verify
```
