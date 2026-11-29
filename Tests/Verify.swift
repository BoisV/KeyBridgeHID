import Foundation

@main
struct Verify {
    static func main() {
        if CommandLine.arguments.contains("--probe-trackpad") {
            let trackpad = Trackpad()
            guard trackpad.start() else {
                print("UNAVAILABLE: this process could not start the built-in trackpad listener.")
                exit(1)
            }
            trackpad.stop()
            precondition(trackpad.start())
            trackpad.stop()
            print("PASS: built-in trackpad listener started, stopped, and restarted.")
            return
        }
        verifyMap()
        verifyQueue()
        verifyMotion()
        verifyGestures()
        print("PASS: HID encoding and queue, pointer precision, gesture recognition and shortcut ordering.")
    }

    static func verifyMap() {
        let descriptor = Array(HIDReports.map)
        var index = 0
        var reportID = 0
        var reportSize = 0
        var reportCount = 0
        var depth = 0
        var inputBits: [Int: Int] = [:]
        var outputBits: [Int: Int] = [:]
        while index < descriptor.count {
            let tag = descriptor[index]
            let size = tag & 3 == 3 ? 4 : Int(tag & 3)
            precondition(index + size < descriptor.count)
            var value = 0
            for byte in 0..<size { value |= Int(descriptor[index + 1 + byte]) << (8 * byte) }
            switch tag & 0xFC {
            case 0x74: reportSize = value
            case 0x84: reportID = value
            case 0x94: reportCount = value
            case 0x80: inputBits[reportID, default: 0] += reportSize * reportCount
            case 0x90: outputBits[reportID, default: 0] += reportSize * reportCount
            case 0xA0: depth += 1
            case 0xC0: depth -= 1
            default: break
            }
            precondition(depth >= 0)
            index += 1 + size
        }
        precondition(depth == 0)
        precondition(inputBits == [1: 64, 2: 56] && outputBits == [1: 8])
        precondition(HIDReports.mouse(1, -1, 300, -2, 1, boot: false) == Data([1, 255, 255, 44, 1, 254, 1]))
        precondition(HIDReports.mouse(2, -10, 32, 5, 9, boot: true) == Data([2, 246, 32]))
    }

    static func verifyQueue() {
        var queue = HIDQueue()
        var sent: [(HIDQueue.Kind, Data)] = []
        func record(_ kind: HIDQueue.Kind, _ data: Data) -> Bool { sent.append((kind, data)); return true }
        queue.enqueue(.key(56, true))
        queue.enqueue(.key(0, true))
        queue.enqueue(.key(0, false))
        queue.enqueue(.key(56, false))
        precondition(!queue.drain(boot: false) { _, _ in false } && queue.keyboard == HIDReports.keyboardNeutral)
        precondition(queue.drain(boot: false, send: record))
        precondition(sent.map(\.0) == Array(repeating: .keyboard, count: 4))
        precondition(sent.map(\.1) == [[2, 0, 0, 0, 0, 0, 0, 0], [2, 0, 4, 0, 0, 0, 0, 0],
                                     [2, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 0]].map { Data($0) })
        sent.removeAll()
        queue.enqueue(.move(1, 0))
        queue.enqueue(.move(2, 1))
        queue.enqueue(.button(0, true))
        queue.enqueue(.move(-1, 0))
        queue.enqueue(.button(0, false))
        queue.enqueue(.scroll(1, -1))
        precondition(queue.drain(boot: false, send: record))
        precondition(sent.map(\.1) == [[0, 3, 0, 1, 0, 0, 0], [1, 0, 0, 0, 0, 0, 0], [1, 255, 255, 0, 0, 0, 0],
                                     [0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 1, 255]].map { Data($0) })
        sent.removeAll()
        queue.enqueue(.move(129, -128))
        precondition(queue.drain(boot: true, send: record))
        precondition(sent.map(\.1) == [Data([0, 127, 129]), Data([0, 2, 255])])
        sent.removeAll()
        queue.enqueue(.button(2, true))
        queue.enqueue(.key(0, true))
        precondition(queue.drain(boot: false, send: record))
        queue.enqueue(.move(100, 0))
        queue.enqueue(.reset)
        precondition(!queue.drain(boot: false) { kind, data in kind == .keyboard && record(kind, data) })
        precondition(queue.keyboard == HIDReports.keyboardNeutral && queue.count == 1)
        precondition(queue.drain(boot: false, send: record) && queue.count == 0)
        precondition(Array(sent.suffix(2).map(\.1)) == [HIDReports.keyboardNeutral, HIDReports.mouseNeutral])
    }

    static func verifyMotion() {
        var motion = MotionAccumulator()
        for _ in 0..<3 {
            let (x, y) = motion.add(1, -1, scale: 0.25)
            precondition(x == 0 && y == 0)
        }
        let (x, y) = motion.add(1, -1, scale: 0.25)
        precondition(x == 1 && y == -1)
    }

    static func verifyGestures() {
        func fingers(_ count: Int, dx: Double = 0, dy: Double = 0, spread: Double = 0) -> [Finger] {
            (0..<count).map { index in
                let offset = Double(index) - Double(count - 1) / 2
                return Finger(id: Int32(index), x: 0.5 + offset * (0.13 + spread) + dx, y: 0.5 + dy)
            }
        }
        var recognizer = GestureRecognizer()
        precondition(recognizer.update(fingers(3), at: 0) == nil)
        precondition(recognizer.update(fingers(3, dx: 0.015), at: 0.06) == nil)
        precondition(recognizer.update(fingers(3, dx: 0.08), at: 0.12) == .nextWindow)
        precondition(recognizer.update(fingers(3, dx: 0.15), at: 0.18) == nil)
        precondition(recognizer.suppressesPointer(at: 0.18))
        precondition(recognizer.update([], at: 0.2) == nil && !recognizer.suppressesPointer(at: 0.21))

        precondition(recognizer.update(fingers(3), at: 1) == nil)
        precondition(recognizer.update(fingers(4), at: 1.02) == nil)
        precondition(recognizer.update(fingers(4, dx: -0.08), at: 1.12) == .previousDesktop)
        precondition(recognizer.update(fingers(3), at: 1.15) == nil)
        precondition(recognizer.update(fingers(3, dy: 0.15), at: 1.24) == nil)
        precondition(recognizer.update([], at: 1.27) == nil)
        precondition(recognizer.update(fingers(3), at: 2) == nil)
        precondition(recognizer.update(fingers(3, dy: 0.11), at: 2.1) == .taskView)

        recognizer = GestureRecognizer()
        precondition(recognizer.update(fingers(2), at: 0) == nil)
        precondition(recognizer.update(fingers(2, dy: 0.07), at: 0.06) == nil)
        precondition(recognizer.update(fingers(2, dy: 0.15, spread: 0.04), at: 0.1) == nil)
        precondition(!recognizer.suppressesScroll(at: 0.1))
        precondition(recognizer.update([], at: 0.2) == nil)
        precondition(recognizer.update(fingers(2), at: 0.3) == nil)
        precondition(recognizer.update(fingers(2, spread: 0.025), at: 0.4) == .zoom(2))
        precondition(recognizer.suppressesScroll(at: 0.42))
        precondition(recognizer.update([], at: 0.45) == nil && recognizer.suppressesScroll(at: 0.5))
        precondition(!recognizer.suppressesScroll(at: 0.59))

        precondition(recognizer.update(fingers(2), at: 0.65) == nil)
        precondition(recognizer.update(fingers(2, dx: 0.008, spread: -0.014), at: 0.73) == .zoom(-1))

        var pinch = PinchInput()
        precondition(pinch.system(delta: 0.04, at: 0) == 0 && pinch.suppressesScroll(at: 0.02))
        precondition(pinch.raw(ticks: 3, at: 0.03) == 0)
        precondition(pinch.system(delta: 0.04, at: 0.06) == 1)
        precondition(pinch.raw(ticks: -1, at: 0.4) == -1)
        precondition(pinch.system(delta: -0.2, at: 0.41) == 0)
        precondition(pinch.system(delta: -0.09, at: 0.8) == -1)
        precondition(!pinch.suppressesScroll(at: 1))

        var queue = HIDQueue()
        for event in TrackpadAction.nextDesktop.events() { queue.enqueue(event) }
        var keys: [Data] = []
        precondition(queue.drain(boot: false) { kind, value in
            precondition(kind == .keyboard)
            keys.append(value)
            return true
        })
        precondition(keys.map { Array($0.prefix(3)) } == [[8, 0, 0], [9, 0, 0], [9, 0, 79], [9, 0, 0], [8, 0, 0], [0, 0, 0]])

        var zoom: [(HIDQueue.Kind, Data)] = []
        for event in TrackpadAction.zoom(-2).events(zoomMethod: .wheel) { queue.enqueue(event) }
        precondition(queue.drain(boot: false) { kind, value in zoom.append((kind, value)); return true })
        precondition(zoom.map(\.0) == [.keyboard, .mouse, .keyboard])
        precondition(zoom[0].1.first == 1 && zoom[1].1 == Data([0, 0, 0, 0, 0, 254, 0]) && zoom[2].1 == HIDReports.keyboardNeutral)

        for (ticks, usage) in [(2, UInt8(46)), (-2, UInt8(45))] {
            for event in TrackpadAction.zoom(ticks).events() { queue.enqueue(event) }
            var zoomKeys: [Data] = []
            precondition(queue.drain(boot: true) { kind, value in
                precondition(kind == .keyboard)
                zoomKeys.append(value)
                return true
            })
            precondition(zoomKeys.map { Array($0.prefix(3)) } == [[1, 0, 0], [1, 0, usage], [1, 0, 0],
                                                                 [1, 0, usage], [1, 0, 0], [0, 0, 0]])
        }
    }
}
