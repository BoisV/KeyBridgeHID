import CoreFoundation
import Darwin
import Foundation

final class Trackpad {
    private typealias Callback = @convention(c) (OpaquePointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Void

    private enum Layout {
        static let stride = 96
        static let identifier = 16
        static let state = 20
        static let normalizedX = 32
        static let normalizedY = 36
    }

    private final class Driver {
        typealias DeviceList = @convention(c) () -> Unmanaged<CFArray>?
        typealias BuiltIn = @convention(c) (OpaquePointer) -> Bool
        typealias Register = @convention(c) (OpaquePointer, Callback) -> Void
        typealias Run = @convention(c) (OpaquePointer, Int32) -> Int32
        typealias Stop = @convention(c) (OpaquePointer) -> Int32

        static let shared = Driver()
        let list: DeviceList
        let builtIn: BuiltIn
        let register: Register
        let unregister: Register
        let start: Run
        let stop: Stop

        private init?() {
            let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
            guard let library = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { return nil }
            func symbol<Function>(_ name: String, as type: Function.Type) -> Function? {
                dlsym(library, name).map { unsafeBitCast($0, to: type) }
            }
            guard let list = symbol("MTDeviceCreateList", as: DeviceList.self),
                  let builtIn = symbol("MTDeviceIsBuiltIn", as: BuiltIn.self),
                  let register = symbol("MTRegisterContactFrameCallback", as: Register.self),
                  let unregister = symbol("MTUnregisterContactFrameCallback", as: Register.self),
                  let start = symbol("MTDeviceStart", as: Run.self), let stop = symbol("MTDeviceStop", as: Stop.self) else {
                dlclose(library)
                return nil
            }
            self.list = list
            self.builtIn = builtIn
            self.register = register
            self.unregister = unregister
            self.start = start
            self.stop = stop
        }
    }

    private static let lock = NSLock()
    private static weak var listening: Trackpad?
    private static var listeningDevice: OpaquePointer?
    private static var generation = 0
    private var devices: CFArray?
    private var device: OpaquePointer?
    private var activeGeneration: Int?
    var receive: (([Finger], Double) -> Void)?

    private static let callback: Callback = { device, records, count, _, _ in
        lock.lock()
        let listener = device == listeningDevice ? listening : nil
        let generation = Trackpad.generation
        lock.unlock()
        guard let listener, count >= 0, count <= 16, count == 0 || records != nil else { return }
        var fingers: [Finger] = []
        if let records {
            for index in 0..<Int(count) {
                let touch = records.advanced(by: index * Layout.stride)
                let state = touch.load(fromByteOffset: Layout.state, as: UInt32.self)
                guard state == 3 || state == 4 else { continue }
                let x = Double(touch.load(fromByteOffset: Layout.normalizedX, as: Float.self))
                let y = Double(touch.load(fromByteOffset: Layout.normalizedY, as: Float.self))
                guard x.isFinite, y.isFinite, (-0.1...1.1).contains(x), (-0.1...1.1).contains(y) else { continue }
                fingers.append(Finger(id: touch.load(fromByteOffset: Layout.identifier, as: Int32.self), x: x, y: y))
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let sample = fingers
        DispatchQueue.main.async { [weak listener] in
            guard let listener, listener.activeGeneration == generation else { return }
            listener.receive?(sample, now)
        }
    }

    func start() -> Bool {
        guard device == nil, let driver = Driver.shared, let list = driver.list()?.takeRetainedValue() else { return false }
        for index in 0..<CFArrayGetCount(list) {
            guard let item = CFArrayGetValueAtIndex(list, index) else { continue }
            let candidate = OpaquePointer(item)
            guard driver.builtIn(candidate) else { continue }
            Self.lock.lock()
            guard Self.listening == nil else { Self.lock.unlock(); return false }
            Self.generation += 1
            activeGeneration = Self.generation
            Self.listening = self
            Self.listeningDevice = candidate
            Self.lock.unlock()
            devices = list
            device = candidate
            driver.register(candidate, Self.callback)
            if driver.start(candidate, 0) == 0 { return true }
            stop()
        }
        return false
    }

    func stop() {
        guard let device, let driver = Driver.shared else { return }
        activeGeneration = nil
        Self.lock.lock()
        Self.listening = nil
        Self.listeningDevice = nil
        Self.lock.unlock()
        driver.unregister(device, Self.callback)
        _ = driver.stop(device)
        self.device = nil
        devices = nil
    }
}
