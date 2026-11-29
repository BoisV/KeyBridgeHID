import Foundation

enum InputEvent {
    case key(UInt8, Bool), button(UInt8, Bool), move(Int, Int), scroll(Int, Int), reset, releaseButtons
}

enum HIDReports {
    static let keyboardID: UInt8 = 1
    static let mouseID: UInt8 = 2
    static let keyboardNeutral = Data(repeating: 0, count: 8)
    static let bootMouseNeutral = Data(repeating: 0, count: 3)
    static let mouseNeutral = Data(repeating: 0, count: 7)
    static let map = Data([
        0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, keyboardID,
        0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x01,
        0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x75, 0x01, 0x95, 0x05, 0x91, 0x02,
        0x75, 0x03, 0x95, 0x01, 0x91, 0x01,
        0x05, 0x07, 0x19, 0x00, 0x29, 0x73, 0x15, 0x00, 0x25, 0x73, 0x75, 0x08, 0x95, 0x06, 0x81, 0x00, 0xC0,
        0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, mouseID, 0x09, 0x01, 0xA1, 0x00,
        0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x03, 0x81, 0x02,
        0x75, 0x05, 0x95, 0x01, 0x81, 0x01,
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x16, 0x01, 0x80, 0x26, 0xFF, 0x7F, 0x75, 0x10, 0x95, 0x02, 0x81, 0x06,
        0x09, 0x38, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x81, 0x06,
        0x05, 0x0C, 0x0A, 0x38, 0x02, 0x81, 0x06, 0xC0, 0xC0
    ])

    static func mouse(_ buttons: UInt8, _ dx: Int, _ dy: Int, _ vertical: Int, _ horizontal: Int, boot: Bool) -> Data {
        func short(_ value: Int) -> [UInt8] {
            let bits = UInt16(bitPattern: Int16(max(-32767, min(32767, value))))
            return [UInt8(truncatingIfNeeded: bits), UInt8(bits >> 8)]
        }
        func byte(_ value: Int) -> UInt8 {
            UInt8(bitPattern: Int8(max(-127, min(127, value))))
        }
        if boot { return Data([buttons, byte(dx), byte(dy)]) }
        return Data([buttons] + short(dx) + short(dy) + [byte(vertical), byte(horizontal)])
    }

    static let usage: [UInt8: UInt8] = [
        0:4, 1:22, 2:7, 3:9, 4:11, 5:10, 6:29, 7:27, 8:6, 9:25, 10:100, 11:5, 12:20, 13:26, 14:8, 15:21,
        16:28, 17:23, 18:30, 19:31, 20:32, 21:33, 22:35, 23:34, 24:46, 25:38, 26:36, 27:45, 28:37, 29:39,
        30:48, 31:18, 32:24, 33:47, 34:12, 35:19, 36:40, 37:15, 38:13, 39:52, 40:14, 41:51, 42:49, 43:54,
        44:56, 45:17, 46:16, 47:55, 48:43, 49:44, 50:53, 51:42, 53:41, 54:231, 55:227, 56:225, 57:57,
        58:226, 59:224, 60:229, 61:230, 62:228, 65:99, 67:85, 69:87, 71:83, 75:84, 76:88, 78:86, 81:103,
        82:98, 83:89, 84:90, 85:91, 86:92, 87:93, 88:94, 89:95, 91:96, 92:97, 96:62, 97:63, 98:64,
        99:60, 100:65, 101:66, 103:68, 109:67, 111:69, 115:74, 116:75, 117:76, 118:61, 119:77, 120:59,
        121:78, 122:58, 123:80, 124:79, 125:81, 126:82
    ]
}

struct HIDQueue {
    enum Kind: Hashable { case keyboard, mouse }
    private var events: ArraySlice<InputEvent> = []
    private var modifiers: UInt8 = 0
    private var keys: [UInt8] = []
    private var buttons: UInt8 = 0
    private(set) var keyboard = HIDReports.keyboardNeutral

    var count: Int { events.count }

    mutating func enqueue(_ event: InputEvent) {
        switch (event, events.last) {
        case (.reset, _):
            events = [.reset]
        case let (.move(dx, dy), .move(previousX, previousY)?):
            events[events.index(before: events.endIndex)] = .move(previousX + dx, previousY + dy)
        case let (.scroll(vertical, horizontal), .scroll(previousVertical, previousHorizontal)?):
            events[events.index(before: events.endIndex)] = .scroll(previousVertical + vertical, previousHorizontal + horizontal)
        default:
            events.append(event)
        }
    }

    mutating func drain(boot: Bool, limit: Int = 16, send: (Kind, Data) -> Bool) -> Bool {
        for _ in 0..<limit {
            guard let event = events.first else { return true }
            switch event {
            case let .key(code, down):
                guard let usage = HIDReports.usage[code] else { events.removeFirst(); continue }
                var newModifiers = modifiers
                var newKeys = keys
                if usage >= 224 {
                    let flag: UInt8 = 1 << (usage - 224)
                    if down { newModifiers |= flag } else { newModifiers &= ~flag }
                } else if down, !newKeys.contains(usage) {
                    newKeys.append(usage)
                } else if !down {
                    newKeys.removeAll { $0 == usage }
                }
                let codes = newKeys.count > 6 ? Array(repeating: UInt8(1), count: 6)
                    : newKeys + Array(repeating: UInt8(0), count: 6 - newKeys.count)
                let report = Data([newModifiers, 0] + codes)
                if report != keyboard {
                    guard send(.keyboard, report) else { return false }
                    keyboard = report
                    modifiers = newModifiers
                    keys = newKeys
                } else {
                    modifiers = newModifiers
                    keys = newKeys
                }
            case let .button(index, down):
                guard index < 3 else { events.removeFirst(); continue }
                let flag: UInt8 = 1 << index
                let state = down ? buttons | flag : buttons & ~flag
                guard send(.mouse, HIDReports.mouse(state, 0, 0, 0, 0, boot: boot)) else { return false }
                buttons = state
            case let .move(dx, dy):
                let limit = boot ? 127 : 32767
                let stepX = min(limit, max(-limit, dx))
                let stepY = min(limit, max(-limit, dy))
                if stepX != 0 || stepY != 0 {
                    guard send(.mouse, HIDReports.mouse(buttons, stepX, stepY, 0, 0, boot: boot)) else { return false }
                }
                if stepX != dx || stepY != dy {
                    events[events.startIndex] = .move(dx - stepX, dy - stepY)
                    continue
                }
            case let .scroll(vertical, horizontal):
                if !boot {
                    let stepV = min(127, max(-127, vertical))
                    let stepH = min(127, max(-127, horizontal))
                    guard send(.mouse, HIDReports.mouse(buttons, 0, 0, stepV, stepH, boot: false)) else { return false }
                    if stepV != vertical || stepH != horizontal {
                        events[events.startIndex] = .scroll(vertical - stepV, horizontal - stepH)
                        continue
                    }
                }
            case .reset:
                guard send(.keyboard, HIDReports.keyboardNeutral) else { return false }
                modifiers = 0
                keys.removeAll()
                keyboard = HIDReports.keyboardNeutral
                events[events.startIndex] = .releaseButtons
                continue
            case .releaseButtons:
                guard send(.mouse, HIDReports.mouse(0, 0, 0, 0, 0, boot: boot)) else { return false }
                buttons = 0
            }
            events.removeFirst()
        }
        return true
    }
}
