import AppKit
import ApplicationServices
import SwiftUI

struct ControlPreferences: DynamicProperty {
    @AppStorage("pointerSpeed") var speed = 1.0
    @AppStorage("gesturesEnabled") var gesturesEnabled = true
    @AppStorage("zoomMethod") var zoomMethod = ZoomMethod.keyboard
}

final class CaptureState: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var help = ""
    @Published private(set) var lastPinch = "尚未发送捏合缩放"
    let capture = Capture()
    private var observers: [NSObjectProtocol] = []

    init() {
        capture.onStop = { [weak self] in self?.active = false }
        capture.onPinch = { [weak self] source, ticks in
            let action = ticks > 0 ? "放大" : "缩小"
            self?.lastPinch = "已识别\(action) \(abs(ticks)) 格 · \(source.label)"
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.capture.stop() },
            workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.capture.stop() },
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.capture.stop() }
        ]
    }

    func start(peripheral: Peripheral, preferences: ControlPreferences) {
        guard peripheral.ready, !active else { return }
        guard AXIsProcessTrusted() else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            help = "请在「隐私与安全性 → 辅助功能」允许 KeyBridge HID，再点一次。"
            return
        }
        let gesturesEnabled = preferences.gesturesEnabled
        let zoomMethod = preferences.zoomMethod
        capture.speed = preferences.speed
        capture.send = { [weak peripheral] event in peripheral?.enqueue(event) }
        capture.gesture = { [weak peripheral] action in peripheral?.enqueueGesture(action, zoomMethod: zoomMethod) }
        peripheral.onRouteLost = { [weak self] in self?.capture.stop() }
        let zoomEnabled = gesturesEnabled && (zoomMethod == .keyboard || peripheral.supportsScrolling)
        guard capture.start(gesturesEnabled: gesturesEnabled, zoomEnabled: zoomEnabled) else {
            if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
            help = "无法捕获输入，请检查辅助功能和输入监控权限，必要时重开应用。"
            return
        }
        help = gesturesEnabled && !capture.gesturesActive ? "未能读取内置触控点；捏合仍可尝试走系统事件。" : ""
        lastPinch = zoomEnabled ? "尚未发送捏合缩放" : "当前模式未启用捏合缩放"
        active = true
    }

    func stop() { capture.stop() }
}

struct Panel: View {
    @ObservedObject var peripheral: Peripheral
    @ObservedObject var control: CaptureState
    private var preferences = ControlPreferences()

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 13) {
                Image(systemName: "keyboard").font(.system(size: 26)).foregroundStyle(.white)
                    .frame(width: 52, height: 48)
                    .background(.indigo, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("KeyBridge HID").font(.title.bold())
                    Text("原生蓝牙键鼠 · Windows 不用装软件").foregroundStyle(.secondary)
                }
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 9) {
                    Text("在 Windows 选择「添加设备 → 蓝牙」，配对 KeyBridge HID。如果没有这个名称，查看 Mac 的蓝牙名称。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(peripheral.enabled ? "停止广播" : "开始蓝牙配对") {
                        if peripheral.enabled { peripheral.stop() } else { peripheral.start() }
                    }.disabled(control.active)
                    Label(peripheral.status, systemImage: peripheral.ready ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(peripheral.ready ? Color.green : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("描述读取 \(peripheral.mapReads)   ·   键盘订阅 \(peripheral.keyboardSubscribers)   ·   鼠标订阅 \(peripheral.mouseSubscribers)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
            } label: { Text("1  ·  配对状态") }

            GroupBox {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Button("测试移动") { peripheral.testMouse() }
                        Button("测试按键 A") { peripheral.testKeyboard() }
                    }.disabled(!peripheral.ready || control.active)
                    if !peripheral.lastTest.isEmpty { Text(peripheral.lastTest).font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        Text("光标速度")
                        Slider(value: preferences.$speed, in: 0.4...1.6, step: 0.1).accessibilityLabel("光标速度")
                        Text("\(preferences.speed, specifier: "%.1f")×").monospacedDigit().frame(width: 34)
                    }.disabled(control.active)
                    Toggle("转发多指手势（内置触控板）", isOn: preferences.$gesturesEnabled).disabled(control.active)
                    if preferences.gesturesEnabled {
                        Text("两指捏合缩放 · 三指切换窗口／任务视图 · 四指横扫切换桌面")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Picker("捏合缩放", selection: preferences.$zoomMethod) {
                                ForEach(ZoomMethod.allCases) { method in Text(method.label).tag(method) }
                            }.fixedSize()
                            Button("测试放大") { peripheral.testZoom(method: preferences.zoomMethod) }
                                .disabled(!peripheral.ready || (preferences.zoomMethod == .wheel && !peripheral.supportsScrolling))
                        }.disabled(control.active)
                        Text(control.lastPinch).font(.caption).foregroundStyle(.secondary)
                    }
                    Button(control.active ? "正在控制 Windows" : "控制 Windows") {
                        control.start(peripheral: peripheral, preferences: preferences)
                    }.buttonStyle(.borderedProminent).disabled(!peripheral.ready || control.active)
                    Text("按 Control + Option + Esc 切回 Mac。")
                        .foregroundStyle(control.active ? Color.orange : Color.secondary)
                    if !control.help.isEmpty { Text(control.help).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
            } label: { Text("2  ·  测试并控制") }
        }
        .padding(23).frame(width: 500)
    }
}

@main
struct KeyBridgeHID: App {
    static let windowID = "main"

    @StateObject private var peripheral = Peripheral()
    @StateObject private var control = CaptureState()

    var body: some Scene {
        Window("KeyBridge HID", id: Self.windowID) {
            Panel(peripheral: peripheral, control: control)
        }.windowResizability(.contentSize)

        MenuBarExtra("KeyBridge HID", systemImage: "keyboard") {
            MenuBarPanel(peripheral: peripheral, control: control)
        }.menuBarExtraStyle(.window)
    }
}
