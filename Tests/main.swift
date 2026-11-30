import Foundation
// Run with ./build.sh test
func check(_ condition: Bool, _ label: String) {
    if condition { print("ok   \(label)") } else { print("FAIL \(label)"); failures += 1 }
}
var failures = 0

let switchMsg = HIDPP.message(feature: 0x0A, function: 1, params: [2])
check(switchMsg.count == 20, "message is padded to 20 bytes")
check(Array(switchMsg.prefix(5)) == [0x11, 0xFF, 0x0A, 0x1A, 0x02], "setCurrentHost header and host byte")

var reply = [UInt8](repeating: 0, count: 20)
reply[0...5] = [0x11, 0xFF, 0x0A, 0x0A, 3, 1]
check(HIDPP.parse(reply, feature: 0x0A, function: 0) == .success(Array(reply[4...])), "matching reply is accepted")
check(HIDPP.parse(reply, feature: 0x0B, function: 0) == nil, "reply for another feature is ignored")
check(HIDPP.parse(reply, feature: 0x0A, function: 1) == nil, "reply for another function is ignored")

var error = [UInt8](repeating: 0, count: 20)
error[0...5] = [0x11, 0xFF, 0xFF, 0x0A, 0x0A, 0x05]
check(HIDPP.parse(error, feature: 0x0A, function: 0) == .failure(code: 5), "error reply is reported")

let plain = SlotConfig()
check(plain.label(for: 0, deviceName: "office-mac") == "office-mac", "falls back to the name the device stores")
check(plain.label(for: 1, deviceName: nil) == "Slot 2", "without any name the slot is numbered")
check(plain.isShown(2), "slots are shown by default")
let custom = SlotConfig(names: [2: "Gaming", 0: "  "], hidden: [2])
check(custom.label(for: 2, deviceName: "game-pc") == "Gaming", "custom name wins")
check(custom.label(for: 0, deviceName: "office-mac") == "office-mac", "blank custom name falls back to the device name")
check(!custom.isShown(2), "a hidden slot is not shown")

let suite = UserDefaults(suiteName: "logi-handoff-tests")!
suite.removePersistentDomain(forName: "logi-handoff-tests")
SlotConfig(names: [0: "Office", 1: "Home"], hidden: [2]).save(to: suite)
SlotConfig(names: [1: ""], hidden: [1, 2]).save(to: suite)
let loaded = SlotConfig.load(from: suite)
check(loaded == SlotConfig(names: [0: "Office"], hidden: [1, 2]), "settings round-trip and a cleared name is removed")
suite.removePersistentDomain(forName: "logi-handoff-tests")

let mouseUsages = [HIDUsage(page: 1, usage: 6), HIDUsage(page: 1, usage: 2), HIDUsage(page: 0xFF43, usage: 0x202)]
check(DeviceKind(usages: mouseUsages) == .mouse, "a mouse with a keyboard collection is a mouse")
check(DeviceKind(usages: [HIDUsage(page: 1, usage: 6), HIDUsage(page: 0xC, usage: 1)]) == .keyboard, "keyboard is detected")
check(DeviceKind(usages: [HIDUsage(page: 0xFF43, usage: 0x202)]) == .other, "vendor-only device is other")

if failures > 0 { fatalError("\(failures) test(s) failed") }
print("all tests passed")
