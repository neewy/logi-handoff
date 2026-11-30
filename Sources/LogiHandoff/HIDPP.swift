// HID++ 2.0 message encoding, kept free of IOKit so it can be tested on its own.
import Foundation
// MARK: - HID++ messages

enum HIDPP {
    static let longReport: UInt8 = 0x11
    static let deviceIndex: UInt8 = 0xFF
    static let softwareID: UInt8 = 0x0A
    static let changeHost: UInt16 = 0x1814
    static let hostsInfo: UInt16 = 0x1815

    static func message(feature: UInt8, function: UInt8, params: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [longReport, deviceIndex, feature, (function << 4) | softwareID] + params
        bytes += [UInt8](repeating: 0, count: max(0, 20 - bytes.count))
        return Array(bytes.prefix(20))
    }

    enum Reply: Equatable {
        case success([UInt8])
        case failure(code: UInt8)
    }

    /// Matches an incoming report against the request that is waiting for it.
    static func parse(_ report: [UInt8], feature: UInt8, function: UInt8) -> Reply? {
        guard report.count >= 6, report[0] == longReport || report[0] == 0x10 else { return nil }
        if report[2] == 0xFF, report[3] == feature { return .failure(code: report[5]) }
        guard report[0] == longReport, report[2] == feature, report[3] == (function << 4) | softwareID else { return nil }
        return .success(Array(report[4...]))
    }
}

/// Prints to stderr when LOGI_DEBUG is set.
func debugLog(_ message: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["LOGI_DEBUG"] != nil else { return }
    FileHandle.standardError.write(Data("[logi] \(message())\n".utf8))
}

struct HIDUsage: Equatable {
    let page: Int
    let usage: Int
}

/// What a device is, from its HID collections. A mouse often also exposes a keyboard
/// collection (for button shortcuts), so a pointer collection decides first.
enum DeviceKind: Equatable {
    case keyboard, mouse, other

    init(usages: [HIDUsage]) {
        let genericDesktop = 0x01
        if usages.contains(HIDUsage(page: genericDesktop, usage: 0x02)) {
            self = .mouse
        } else if usages.contains(HIDUsage(page: genericDesktop, usage: 0x06)) {
            self = .keyboard
        } else {
            self = .other
        }
    }
}
