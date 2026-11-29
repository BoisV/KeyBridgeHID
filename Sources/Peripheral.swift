import Combine
import CoreBluetooth
import Foundation

private enum UUIDs {
    static func standard(_ short: String) -> CBUUID {
        CBUUID(string: "0000\(short)-0000-1000-8000-00805F9B34FB")
    }

    static let battery = standard("180F")
    static let device = standard("180A")
    static let hid = standard("1812")
    static let map = standard("2A4B")
    static let control = standard("2A4C")
    static let mode = standard("2A4E")
    static let report = standard("2A4D")
}

private enum Endpoint: String, Hashable {
    case keyboard, mouse, bootKeyboard, bootMouse, leds, bootLEDs

    var characteristic: CBMutableCharacteristic {
        let type: CBUUID
        switch self {
        case .keyboard, .mouse, .leds: type = UUIDs.report
        case .bootKeyboard: type = UUIDs.standard("2A22")
        case .bootMouse: type = UUIDs.standard("2A33")
        case .bootLEDs: type = UUIDs.standard("2A32")
        }
        let output = self == .leds || self == .bootLEDs
        let characteristic = CBMutableCharacteristic(type: type,
            properties: output ? [.read, .write, .writeWithoutResponse] : [.read, .notifyEncryptionRequired],
            value: nil, permissions: output ? [.readEncryptionRequired, .writeEncryptionRequired] : .readEncryptionRequired)
        if type == UUIDs.report {
            let reference = Data([self == .mouse ? HIDReports.mouseID : HIDReports.keyboardID, output ? 2 : 1])
            characteristic.descriptors = [CBMutableDescriptor(type: UUIDs.standard("2908"), value: reference as NSData)]
        }
        return characteristic
    }

    var neutral: Data {
        switch self {
        case .keyboard, .bootKeyboard: return HIDReports.keyboardNeutral
        case .mouse: return HIDReports.mouseNeutral
        case .bootMouse: return HIDReports.bootMouseNeutral
        case .leds, .bootLEDs: return Data([0])
        }
    }
}

final class Peripheral: NSObject, ObservableObject, CBPeripheralManagerDelegate {
    static let advertisedName = "KeyBridge HID"

    @Published private(set) var enabled = false
    @Published private(set) var advertising = false
    @Published private(set) var status = "等待打开蓝牙 HID"
    @Published private(set) var mapReads = 0
    @Published private(set) var keyboardSubscribers = 0
    @Published private(set) var mouseSubscribers = 0
    @Published private(set) var ready = false
    @Published private(set) var lastTest = ""

    var onRouteLost: (() -> Void)?
    private var manager: CBPeripheralManager?
    private var serviceStage = 0
    private var databaseReady = false
    private var battery: CBMutableService?
    private var endpoints: [Endpoint: CBMutableCharacteristic] = [:]
    private var subscriptions: [UUID: [Endpoint: CBCentral]] = [:]
    private var bootHosts: Set<UUID> = []
    private var suspended: Set<UUID> = []
    private var leds: [UUID: UInt8] = [:]
    private var baseline: [UUID: Set<Endpoint>] = [:]
    private var batterySubscribers: [UUID: CBCentral] = [:]
    private var batteryLevel: CBMutableCharacteristic?
    private var batteryPending: Set<UUID> = []
    private var route: UUID?
    private var queue = HIDQueue()
    private var blocked = false
    private var drainTimer: Timer?
    private var lastSent = -Double.infinity

    var supportsScrolling: Bool { route.map { !bootHosts.contains($0) } ?? false }

    func start() {
        enabled = true
        lastTest = ""
        if let manager { updateState(manager) }
        else {
            status = "正在初始化蓝牙…"
            manager = CBPeripheralManager(delegate: self, queue: .main)
        }
    }

    func stop() {
        enabled = false
        if route != nil { queue.enqueue(.reset); flush() }
        manager?.stopAdvertising()
        advertising = false
        refresh()
        status = "已停止广播和输入"
    }

    func enqueue(_ event: InputEvent) {
        guard (enabled && ready) || (route != nil && isReset(event)) else { return }
        queue.enqueue(event)
        scheduleInput(immediately: !isMotion(event))
    }

    func enqueueGesture(_ action: TrackpadAction, zoomMethod: ZoomMethod = .keyboard) {
        guard enabled, ready else { return }
        for event in action.events(zoomMethod: zoomMethod) { queue.enqueue(event) }
        scheduleInput(immediately: true)
    }

    func testZoom(method: ZoomMethod) {
        guard ready else { return }
        enqueueGesture(.zoom(1), zoomMethod: method)
        lastTest = "已发送放大测试（\(method.label)）；请观察 Windows 浏览器。"
    }

    private func scheduleInput(immediately: Bool) {
        if queue.count > 160 {
            queue.enqueue(.reset)
            onRouteLost?()
            status = "蓝牙输入积压，已切回 Mac。请稍等后再试。"
        }
        schedule(immediate: immediately)
    }

    private func isMotion(_ event: InputEvent) -> Bool {
        switch event {
        case .move, .scroll: return true
        default: return false
        }
    }

    private func isReset(_ event: InputEvent) -> Bool {
        if case .reset = event { return true }
        return false
    }

    func testMouse() {
        guard ready else { return }
        lastTest = "已提交向右移动测试。请观察 Windows 光标。"
        enqueue(.move(20, 0))
    }

    func testKeyboard() {
        guard ready else { return }
        lastTest = "已提交测试按键（A）。请检查 Windows 记事本。"
        enqueue(.key(0, true))
        enqueue(.key(0, false))
    }

    private func target(for host: UUID) -> (Endpoint, Endpoint) {
        bootHosts.contains(host) ? (.bootKeyboard, .bootMouse) : (.keyboard, .mouse)
    }

    private func refresh() {
        let previous = route
        let candidates = subscriptions.filter { host, entries in
            let (keyboard, mouse) = target(for: host)
            return entries[keyboard] != nil && entries[mouse] != nil && !suspended.contains(host)
        }
        keyboardSubscribers = subscriptions.filter { host, entries in entries[target(for: host).0] != nil }.count
        mouseSubscribers = subscriptions.filter { host, entries in entries[target(for: host).1] != nil }.count
        route = candidates.count == 1 ? candidates.keys.first : nil
        if previous != route {
            if let previous, let previousEndpoints = subscriptions[previous]?.keys {
                baseline[previous, default: []].formUnion(previousEndpoints)
            }
            queue = HIDQueue()
            if previous != nil { onRouteLost?() }
        }
        ready = enabled && route != nil
        guard enabled, databaseReady else { return }
        if candidates.count > 1 { status = "检测到多台主机，请先断开其他已配对主机。" }
        else if let route {
            status = bootHosts.contains(route) ? "Windows 键鼠已就绪（兼容模式，无滚轮）" : "Windows 键盘和鼠标已就绪"
        } else if !suspended.isEmpty { status = "主机暂停了 HID，等待它恢复…" }
        else if keyboardSubscribers > 0 || mouseSubscribers > 0 { status = "仅订阅了一项，请等待另一项。" }
        else if mapReads > 0 { status = "主机读取了 HID 描述，但尚未订阅。请先在 Windows 移除旧配对后重试。" }
        else if advertising { status = "正在广播，等待 Windows 添加蓝牙设备…" }
    }

    private func preferredLatency(for host: UUID) {
        guard let central = subscriptions[host]?[target(for: host).0] else { return }
        manager?.setDesiredConnectionLatency(.low, for: central)
    }

    private func schedule(immediate: Bool = false) {
        guard !blocked, drainTimer == nil || immediate else { return }
        drainTimer?.invalidate()
        let wait = immediate ? 0 : max(0, 1.0 / 120 - (ProcessInfo.processInfo.systemUptime - lastSent))
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            self?.drainTimer = nil
            self?.flush()
        }
        drainTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func flush() {
        guard !blocked, let manager, manager.state == .poweredOn else { return }
        for (host, pending) in baseline {
            for endpoint in pending {
                if let central = subscriptions[host]?[endpoint], let characteristic = endpoints[endpoint],
                   !manager.updateValue(endpoint.neutral, for: characteristic, onSubscribedCentrals: [central]) {
                    blocked = true
                    return
                }
                baseline[host]?.remove(endpoint)
            }
            baseline.removeValue(forKey: host)
        }
        if let batteryLevel {
            for host in batteryPending {
                if let central = batterySubscribers[host], !manager.updateValue(Data([100]), for: batteryLevel, onSubscribedCentrals: [central]) {
                    blocked = true
                    return
                }
                batteryPending.remove(host)
            }
        }
        guard let route, queue.count > 0 else { return }
        let (keyboard, mouse) = target(for: route)
        let endpoints = self.endpoints
        let subscribers = subscriptions[route]
        blocked = !queue.drain(boot: bootHosts.contains(route)) { kind, value in
            let endpoint = kind == .keyboard ? keyboard : mouse
            guard let central = subscribers?[endpoint], let characteristic = endpoints[endpoint] else { return false }
            return manager.updateValue(value, for: characteristic, onSubscribedCentrals: [central])
        }
        lastSent = ProcessInfo.processInfo.systemUptime
        if queue.count > 0 { schedule() }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        blocked = false
        schedule(immediate: true)
    }

    private func endpoint(for characteristic: CBCharacteristic) -> Endpoint? {
        if let exact = endpoints.first(where: { $0.value === characteristic })?.key { return exact }
        if characteristic.uuid != UUIDs.report { return endpoints.first { $0.value.uuid == characteristic.uuid }?.key }
        guard let data = characteristic.descriptors?.first(where: { $0.uuid == UUIDs.standard("2908") })?.value as? Data else { return nil }
        if data == Data([HIDReports.keyboardID, 1]) { return .keyboard }
        if data == Data([HIDReports.mouseID, 1]) { return .mouse }
        if data == Data([HIDReports.keyboardID, 2]) { return .leds }
        return nil
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) { updateState(peripheral) }

    private func updateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn {
            guard enabled else { return }
            if databaseReady { advertise(peripheral) }
            else if serviceStage == 0 {
                status = "正在注册低功耗蓝牙 HID 服务…"
                serviceStage = 1
                let service = CBMutableService(type: UUIDs.battery, primary: true)
                let level = CBMutableCharacteristic(type: UUIDs.standard("2A19"), properties: [.read, .notifyEncryptionRequired],
                                                    value: nil, permissions: .readEncryptionRequired)
                service.characteristics = [level]
                batteryLevel = level
                battery = service
                peripheral.add(service)
            }
            return
        }
        databaseReady = false
        serviceStage = 0
        advertising = false
        subscriptions.removeAll()
        bootHosts.removeAll()
        suspended.removeAll()
        leds.removeAll()
        baseline.removeAll()
        batterySubscribers.removeAll()
        batteryPending.removeAll()
        endpoints.removeAll()
        mapReads = 0
        blocked = false
        drainTimer?.invalidate()
        drainTimer = nil
        refresh()
        switch peripheral.state {
        case .poweredOff: status = "请打开 Mac 的蓝牙"
        case .unauthorized: status = "请在系统设置 → 隐私与安全性 → 蓝牙中授权 KeyBridge HID"
        case .unsupported: status = "此 Mac 不支持低功耗蓝牙外设模式"
        default: status = "等待蓝牙初始化…"
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            status = "注册 \(service.uuid.uuidString) 失败：\(error.localizedDescription)"
            databaseReady = false
            serviceStage = 0
            enabled = false
            peripheral.removeAllServices()
            return
        }
        switch service.uuid {
        case UUIDs.battery:
            let info = CBMutableService(type: UUIDs.device, primary: true)
            info.characteristics = [
                CBMutableCharacteristic(type: UUIDs.standard("2A29"), properties: .read, value: Data("KeyBridge".utf8), permissions: .readable),
                CBMutableCharacteristic(type: UUIDs.standard("2A24"), properties: .read, value: Data("HID".utf8), permissions: .readable),
                CBMutableCharacteristic(type: UUIDs.standard("2A50"), properties: .read,
                                        value: Data([1, 0xFF, 0xFF, 0x01, 0x00, 0x00, 0x01]), permissions: .readable)
            ]
            peripheral.add(info)
        case UUIDs.device:
            let hid = CBMutableService(type: UUIDs.hid, primary: true)
            if let battery { hid.includedServices = [battery] }
            let order: [Endpoint] = [.bootMouse, .bootKeyboard, .bootLEDs, .keyboard, .leds, .mouse]
            endpoints = Dictionary(uniqueKeysWithValues: order.map { ($0, $0.characteristic) })
            let control = CBMutableCharacteristic(type: UUIDs.control, properties: .writeWithoutResponse,
                                                  value: nil, permissions: .writeEncryptionRequired)
            let mode = CBMutableCharacteristic(type: UUIDs.mode, properties: [.read, .writeWithoutResponse],
                                               value: nil, permissions: [.readEncryptionRequired, .writeEncryptionRequired])
            let information = CBMutableCharacteristic(type: UUIDs.standard("2A4A"), properties: .read,
                                                      value: Data([0x11, 0x01, 0, 0x02]), permissions: .readEncryptionRequired)
            let map = CBMutableCharacteristic(type: UUIDs.map, properties: .read, value: nil, permissions: .readEncryptionRequired)
            hid.characteristics = [control, mode, information] + order.prefix(3).compactMap { endpoints[$0] }
                + [map] + order.dropFirst(3).compactMap { endpoints[$0] }
            peripheral.add(hid)
        case UUIDs.hid:
            databaseReady = true
            advertise(peripheral)
        default: break
        }
    }

    private func advertise(_ peripheral: CBPeripheralManager) {
        guard enabled, !peripheral.isAdvertising else { return }
        peripheral.startAdvertising([CBAdvertisementDataLocalNameKey: Self.advertisedName,
                                     CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: "1812")]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard enabled else { peripheral.stopAdvertising(); return }
        if let error {
            status = "无法广播 HID：\(error.localizedDescription)"
            enabled = false
            refresh()
        } else {
            advertising = true
            refresh()
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        let host = central.identifier
        if characteristic.uuid == UUIDs.standard("2A19") {
            batterySubscribers[host] = central
            batteryPending.insert(host)
        } else if let endpoint = endpoint(for: characteristic) {
            subscriptions[host, default: [:]][endpoint] = central
            baseline[host, default: []].insert(endpoint)
            refresh()
            if route == host { preferredLatency(for: host) }
        }
        schedule(immediate: true)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        let host = central.identifier
        if characteristic.uuid == UUIDs.standard("2A19") {
            batterySubscribers.removeValue(forKey: host)
            batteryPending.remove(host)
        } else if let endpoint = endpoint(for: characteristic) {
            subscriptions[host]?.removeValue(forKey: endpoint)
            baseline[host]?.remove(endpoint)
            if subscriptions[host]?.isEmpty == true {
                subscriptions.removeValue(forKey: host)
                bootHosts.remove(host)
                suspended.remove(host)
                leds.removeValue(forKey: host)
            }
            refresh()
            schedule(immediate: true)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let host = request.central.identifier
        let data: Data
        switch request.characteristic.uuid {
        case UUIDs.map:
            if request.offset == 0 { mapReads += 1; refresh() }
            data = HIDReports.map
        case UUIDs.mode: data = Data([bootHosts.contains(host) ? 0 : 1])
        case UUIDs.standard("2A19"): data = Data([100])
        default:
            guard let endpoint = endpoint(for: request.characteristic) else {
                peripheral.respond(to: request, withResult: .readNotPermitted)
                return
            }
            if endpoint == .leds || endpoint == .bootLEDs { data = Data([leds[host] ?? 0]) }
            else if host == route && endpoint == target(for: host).0 { data = queue.keyboard }
            else { data = endpoint.neutral }
        }
        guard request.offset <= data.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = data.dropFirst(request.offset)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        for request in requests {
            guard request.offset == 0, let value = request.value, value.count == 1, let byte = value.first else {
                peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
                return
            }
            let host = request.central.identifier
            switch request.characteristic.uuid {
            case UUIDs.mode where byte < 2:
                let changed = bootHosts.contains(host) != (byte == 0)
                if changed, route == host {
                    queue.enqueue(.reset)
                    flush()
                    onRouteLost?()
                }
                if byte == 0 { bootHosts.insert(host) } else { bootHosts.remove(host) }
            case UUIDs.control where byte < 2:
                if byte == 0 { suspended.insert(host) } else { suspended.remove(host) }
            default:
                let report = endpoint(for: request.characteristic)
                guard report == .leds || report == .bootLEDs else {
                    peripheral.respond(to: first, withResult: .writeNotPermitted)
                    return
                }
                leds[host] = byte
            }
        }
        peripheral.respond(to: first, withResult: .success)
        refresh()
        if let route { preferredLatency(for: route) }
        schedule(immediate: true)
    }
}
