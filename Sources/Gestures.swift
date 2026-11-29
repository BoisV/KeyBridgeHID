import Foundation

struct Finger {
    let id: Int32
    let x: Double
    let y: Double
}

enum ZoomMethod: String, CaseIterable, Identifiable {
    case keyboard, wheel

    var id: String { rawValue }
    var label: String { self == .keyboard ? "Ctrl + 加减键" : "Ctrl + 滚轮" }
}

enum TrackpadAction: Equatable {
    case previousWindow, nextWindow, taskView, showDesktop, previousDesktop, nextDesktop, zoom(Int)

    var modifiers: [UInt8] {
        switch self {
        case .previousWindow: return [58, 56]
        case .nextWindow: return [58]
        case .taskView, .showDesktop: return [55]
        case .previousDesktop, .nextDesktop: return [55, 59]
        case .zoom: return [59]
        }
    }

    var key: UInt8? {
        switch self {
        case .previousWindow, .nextWindow, .taskView: return 48
        case .showDesktop: return 2
        case .previousDesktop: return 123
        case .nextDesktop: return 124
        case .zoom: return nil
        }
    }

    func events(zoomMethod: ZoomMethod = .keyboard) -> [InputEvent] {
        var result = modifiers.map { InputEvent.key($0, true) }
        if let key {
            result.append(.key(key, true))
            result.append(.key(key, false))
        } else if case let .zoom(ticks) = self {
            if zoomMethod == .wheel {
                result.append(.scroll(ticks, 0))
            } else {
                let key: UInt8 = ticks > 0 ? 24 : 27
                for _ in 0..<abs(ticks) {
                    result.append(.key(key, true))
                    result.append(.key(key, false))
                }
            }
        }
        result.append(contentsOf: modifiers.reversed().map { .key($0, false) })
        return result
    }
}

struct PinchInput {
    enum Source: Equatable {
        case system, rawTouches
        var label: String { self == .system ? "系统事件" : "触控点" }
    }

    private var owner: Source?
    private var lastEvent = -Double.infinity
    private var suppressedUntil = 0.0
    private var remainder = 0.0

    func suppressesScroll(at time: Double) -> Bool {
        time < suppressedUntil
    }

    mutating func system(delta: Double, at time: Double) -> Int {
        guard delta.isFinite, delta != 0 else { return 0 }
        if time - lastEvent > 0.32 {
            owner = nil
            remainder = 0
        }
        guard owner != .rawTouches else { return 0 }
        owner = .system
        lastEvent = time
        suppressedUntil = time + 0.15
        remainder += log1p(max(-0.5, min(0.5, delta)))
        let ticks = max(-3, min(3, Int(remainder / 0.075)))
        remainder -= Double(ticks) * 0.075
        return ticks
    }

    mutating func raw(ticks: Int, at time: Double) -> Int {
        guard ticks != 0, owner != .system || time - lastEvent > 0.32 else { return 0 }
        owner = .rawTouches
        lastEvent = time
        suppressedUntil = time + 0.15
        remainder = 0
        return ticks
    }

    mutating func systemEnded() {
        if owner == .system { remainder = 0 }
    }
}

struct GestureRecognizer {
    private var anchor: [Finger] = []
    private var since = 0.0
    private var peakCount = 0
    private var consumed = false
    private var scrollLocked = false
    private var zoomBase: Double?
    private var quietUntil = 0.0
    private var lastFrame = -Double.infinity

    func suppressesPointer(at time: Double) -> Bool {
        (anchor.count == 3 || anchor.count == 4) && time - since <= 0.9
    }

    func suppressesScroll(at time: Double) -> Bool {
        (zoomBase != nil && time - lastFrame < 0.3) || suppressesPointer(at: time) || time < quietUntil
    }

    mutating func update(_ rawFingers: [Finger], at time: Double, zoomEnabled: Bool = true) -> TrackpadAction? {
        if time - lastFrame > 0.3 {
            anchor.removeAll(keepingCapacity: true)
            peakCount = 0
            consumed = false
            zoomBase = nil
            scrollLocked = false
        }
        lastFrame = time
        let fingers = rawFingers.sorted { $0.id < $1.id }
        if fingers.isEmpty {
            if zoomBase != nil { quietUntil = time + 0.13 }
            anchor.removeAll(keepingCapacity: true)
            peakCount = 0
            consumed = false
            scrollLocked = false
            zoomBase = nil
            return nil
        }
        let count = fingers.count
        if count != anchor.count || !zip(fingers, anchor).allSatisfy({ $0.id == $1.id }) {
            if zoomBase != nil {
                quietUntil = time + 0.13
                consumed = true
            }
            anchor = fingers
            since = time
            peakCount = max(peakCount, count)
            scrollLocked = false
            zoomBase = nil
            if count == 2 && peakCount == 2 { quietUntil = 0 }
            return nil
        }
        guard !consumed, count == peakCount else { return nil }
        let movement = zip(fingers, anchor).map { (($0.x - $1.x) * 1.5, $0.y - $1.y) }
        let dx = movement.reduce(0) { $0 + $1.0 } / Double(count)
        let dy = movement.reduce(0) { $0 + $1.1 } / Double(count)

        if count == 2 && zoomEnabled && !scrollLocked {
            let initial = Self.distance(anchor)
            let distance = Self.distance(fingers)
            let drift = hypot(dx, dy)
            if zoomBase == nil {
                if initial >= 0.035 && abs(distance - initial) >= max(0.011, initial * 0.075)
                    && abs(distance - initial) > 1.15 * drift {
                    zoomBase = initial
                } else if drift >= 0.04 {
                    scrollLocked = true
                }
            }
            if let base = zoomBase {
                let step = log(1.08)
                let ratio = log(max(0.015, distance) / base) / step
                let ticks = max(-3, min(3, Int(ratio + (ratio > 0 ? 0.00001 : -0.00001))))
                if ticks != 0 {
                    zoomBase = base * pow(1.08, Double(ticks))
                    return .zoom(ticks)
                }
            }
            return nil
        }

        guard (count == 3 || count == 4), time - since >= 0.055, time - since <= 0.8 else { return nil }
        let horizontal = abs(dx) >= abs(dy)
        let primary = horizontal ? dx : dy
        let secondary = horizontal ? dy : dx
        guard abs(primary) >= 0.085, abs(primary) >= abs(secondary) * 1.35 else { return nil }
        let direction = primary > 0 ? 1.0 : -1.0
        guard movement.allSatisfy({ (horizontal ? $0.0 : $0.1) * direction >= 0.035 }) else { return nil }
        guard count == 3 || horizontal else { return nil }
        consumed = true
        if count == 4 { return dx > 0 ? .nextDesktop : .previousDesktop }
        if horizontal { return dx > 0 ? .nextWindow : .previousWindow }
        return dy > 0 ? .taskView : .showDesktop
    }

    private static func distance(_ fingers: [Finger]) -> Double {
        hypot((fingers[0].x - fingers[1].x) * 1.5, fingers[0].y - fingers[1].y)
    }
}
