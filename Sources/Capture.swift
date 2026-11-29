import AppKit
import ApplicationServices

struct MotionAccumulator {
    private var remainderX = 0.0
    private var remainderY = 0.0

    mutating func add(_ dx: Double, _ dy: Double, scale: Double) -> (Int, Int) {
        remainderX += dx * scale
        remainderY += dy * scale
        let result = (Int(remainderX), Int(remainderY))
        remainderX -= Double(result.0)
        remainderY -= Double(result.1)
        return result
    }
}

final class Capture {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var modifiers = Set<UInt8>()
    private var heldKeys = Set<UInt8>()
    private var heldButtons = Set<UInt8>()
    private var motion = MotionAccumulator()
    private var wheel = MotionAccumulator()
    private let trackpad = Trackpad()
    private var gestures = GestureRecognizer()
    private var pinch = PinchInput()
    private var magnifyMonitor: Any?
    private static let magnifyEventType = NSEvent.EventType.magnify.rawValue
    private(set) var gesturesActive = false
    var speed = 1.0
    var send: ((InputEvent) -> Void)?
    var gesture: ((TrackpadAction) -> Void)?
    var onPinch: ((PinchInput.Source, Int) -> Void)?
    var onStop: (() -> Void)?

    private static let callback: CGEventTapCallBack = { _, kind, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        return Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue().handle(kind, event)
    }

    func start(gesturesEnabled: Bool, zoomEnabled: Bool) -> Bool {
        let events: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp, .scrollWheel
        ]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        func createTap(mask: CGEventMask) -> CFMachPort? {
            CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                              options: .defaultTap, eventsOfInterest: mask,
                              callback: Self.callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        }
        let magnifyTap = zoomEnabled ? createTap(mask: mask | (1 << Self.magnifyEventType)) : nil
        guard let tap = magnifyTap ?? createTap(mask: mask),
              let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        self.tap = tap
        self.source = source
        modifiers.removeAll()
        heldKeys.removeAll()
        heldButtons.removeAll()
        motion = MotionAccumulator()
        wheel = MotionAccumulator()
        gestures = GestureRecognizer()
        pinch = PinchInput()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        CGAssociateMouseAndMouseCursorPosition(0)
        if zoomEnabled {
            magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
                guard let self, self.tap != nil else { return event }
                self.handleMagnify(event)
                return nil
            }
        }
        if gesturesEnabled {
            trackpad.receive = { [weak self] fingers, time in
                guard let self, let action = self.gestures.update(fingers, at: time, zoomEnabled: zoomEnabled && self.canSendGesture) else { return }
                if case let .zoom(ticks) = action {
                    self.sendPinch(self.pinch.raw(ticks: ticks, at: time), source: .rawTouches)
                } else {
                    self.sendGesture(action)
                }
            }
            gesturesActive = trackpad.start()
        }
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        CGAssociateMouseAndMouseCursorPosition(1)
        if let magnifyMonitor { NSEvent.removeMonitor(magnifyMonitor) }
        magnifyMonitor = nil
        trackpad.receive = nil
        trackpad.stop()
        gesturesActive = false
        self.tap = nil
        source = nil
        send?(.reset)
        onStop?()
    }

    private var canSendGesture: Bool {
        tap != nil && heldKeys.isEmpty && modifiers.isEmpty && heldButtons.isEmpty
    }

    private func sendGesture(_ action: TrackpadAction) {
        guard canSendGesture else { return }
        gesture?(action)
    }

    private func sendPinch(_ ticks: Int, source: PinchInput.Source) {
        guard ticks != 0, canSendGesture else { return }
        wheel = MotionAccumulator()
        gesture?(.zoom(ticks))
        onPinch?(source, ticks)
    }

    private func handleMagnify(_ event: NSEvent) {
        guard canSendGesture else { return }
        if event.phase.contains(.began) { pinch.systemEnded() }
        let ticks = pinch.system(delta: Double(event.magnification), at: ProcessInfo.processInfo.systemUptime)
        sendPinch(ticks, source: .system)
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { pinch.systemEnded() }
    }

    private func button(_ index: UInt8, down: Bool) {
        if down { heldButtons.insert(index) } else { heldButtons.remove(index) }
        send?(.button(index, down))
    }

    private func handle(_ kind: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard tap != nil else { return Unmanaged.passUnretained(event) }
        if kind.rawValue == Self.magnifyEventType, let magnify = NSEvent(cgEvent: event), magnify.type == .magnify {
            handleMagnify(magnify)
            return nil
        }
        let code = UInt8(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        switch kind {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            stop()
            return Unmanaged.passUnretained(event)
        case .keyDown where code == 53 && event.flags.contains([.maskControl, .maskAlternate]):
            stop()
        case .keyDown where event.getIntegerValueField(.keyboardEventAutorepeat) != 0:
            break
        case .keyDown, .keyUp:
            let down = kind == .keyDown
            if down { heldKeys.insert(code) } else { heldKeys.remove(code) }
            send?(.key(code, down))
        case .flagsChanged:
            switch code {
            case 57:
                send?(.key(code, true))
                send?(.key(code, false))
            case 54...56, 58...62:
                let aggregate: CGEventFlags
                switch code {
                case 54, 55: aggregate = .maskCommand
                case 56, 60: aggregate = .maskShift
                case 58, 61: aggregate = .maskAlternate
                default: aggregate = .maskControl
                }
                let down = event.flags.contains(aggregate) && !modifiers.contains(code)
                if down { modifiers.insert(code) } else { modifiers.remove(code) }
                send?(.key(code, down))
            default: break
            }
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if kind == .mouseMoved, gesturesActive, gestures.suppressesPointer(at: ProcessInfo.processInfo.systemUptime) { return nil }
            let (dx, dy) = motion.add(event.getDoubleValueField(.mouseEventDeltaX),
                                      event.getDoubleValueField(.mouseEventDeltaY), scale: speed)
            if dx != 0 || dy != 0 { send?(.move(dx, dy)) }
        case .leftMouseDown, .leftMouseUp:
            button(0, down: kind == .leftMouseDown)
        case .rightMouseDown, .rightMouseUp:
            button(1, down: kind == .rightMouseDown)
        case .otherMouseDown, .otherMouseUp:
            if event.getIntegerValueField(.mouseEventButtonNumber) == 2 {
                button(2, down: kind == .otherMouseDown)
            }
        case .scrollWheel:
            let vertical: Int
            let horizontal: Int
            if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
                let now = ProcessInfo.processInfo.systemUptime
                if pinch.suppressesScroll(at: now) || (gesturesActive && gestures.suppressesScroll(at: now)) { return nil }
                (vertical, horizontal) = wheel.add(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),
                                                   -event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2), scale: 0.025)
            } else {
                vertical = Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
                horizontal = -Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            }
            if vertical != 0 || horizontal != 0 { send?(.scroll(vertical, horizontal)) }
        default: return Unmanaged.passUnretained(event)
        }
        return nil
    }
}
