import AppKit
import SwiftUI

struct MenuBarPanel: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var peripheral: Peripheral
    @ObservedObject var control: CaptureState
    private var preferences = ControlPreferences()

    private var controlSwitch: Binding<Bool> {
        Binding(get: { control.active }, set: { enabled in
            if enabled { control.start(peripheral: peripheral, preferences: preferences) }
            else { control.stop() }
        })
    }

    private var status: String {
        if control.active { return "键鼠正在控制 Windows" }
        if peripheral.ready { return "已连接，可以开始控制" }
        return peripheral.status
    }

    private var statusColor: Color {
        if control.active { return .indigo }
        if peripheral.ready { return .green }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "keyboard")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.indigo)
                    .frame(width: 38, height: 36)
                    .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("KeyBridge HID").font(.headline)
                    Text("Mac 键鼠 → Windows").font(.caption).foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: controlSwitch) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("控制 Windows").font(.subheadline.weight(.semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(statusColor)
                            .accessibilityHidden(true)
                        Text(status).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .toggleStyle(.switch)
            .padding(12)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            .disabled(!peripheral.ready && !control.active)

            if control.active {
                Text("按 Control + Option + Esc 切回 Mac")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !peripheral.ready {
                Button {
                    if peripheral.enabled { peripheral.stop() } else { peripheral.start() }
                } label: {
                    Label(peripheral.enabled ? "停止广播" : "开始配对", systemImage: "antenna.radiowaves.left.and.right")
                }
            }
            if !control.help.isEmpty {
                Text(control.help).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Button {
                    openWindow(id: KeyBridgeHID.windowID)
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("打开主窗口", systemImage: "macwindow")
                }
                Spacer()
                Button {
                    control.stop()
                    if peripheral.enabled { peripheral.stop() }
                    NSApp.terminate(nil)
                } label: {
                    Label("退出", systemImage: "power")
                }
            }.buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 310)
    }
}
