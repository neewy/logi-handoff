// Which Easy-Switch slots appear in the menu, and what they are called.
import Foundation

struct SlotConfig: Equatable {
    var names: [Int: String] = [:]
    var hidden: Set<Int> = []

    /// What the user typed, else the name the device stores for that host, else "Slot N".
    func label(for host: Int, deviceName: String?) -> String {
        if let name = names[host]?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        return deviceName ?? "Slot \(host + 1)"
    }

    func isShown(_ host: Int) -> Bool { !hidden.contains(host) }
}

extension SlotConfig {
    private static func nameKey(_ host: Int) -> String { "slotName.\(host)" }
    private static let hiddenKey = "hiddenSlots"

    static func load(from store: UserDefaults = .standard, slots: Int = 3) -> SlotConfig {
        var config = SlotConfig()
        for host in 0..<slots {
            if let name = store.string(forKey: nameKey(host)) { config.names[host] = name }
        }
        config.hidden = Set(store.array(forKey: hiddenKey) as? [Int] ?? [])
        return config
    }

    func save(to store: UserDefaults = .standard) {
        for (host, name) in names {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { store.removeObject(forKey: Self.nameKey(host)) } else { store.set(trimmed, forKey: Self.nameKey(host)) }
        }
        store.set(hidden.sorted(), forKey: Self.hiddenKey)
    }
}
