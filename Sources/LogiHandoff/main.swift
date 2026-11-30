// Logi Handoff: a menu bar app that moves a Logitech keyboard + mouse to another
// Easy-Switch slot at once, using HID++ 2.0 over Bluetooth.
import Cocoa
import IOKit.hid
import Carbon.HIToolbox
import ServiceManagement

// MARK: - One Logitech device

struct DeviceState {
    var name: String
    var hostCount: Int
    var currentHost: Int
    var hostNames: [Int: String]
    var kind: DeviceKind
}

final class LogiDevice {
    let device: IOHIDDevice
    let name: String
    let kind: DeviceKind
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private let lock = NSLock()
    private var waiting: (feature: UInt8, function: UInt8, semaphore: DispatchSemaphore)?
    private var reply: HIDPP.Reply?
    private var featureIndexes: [UInt16: UInt8] = [:]
    var state: DeviceState?

    init(device: IOHIDDevice) {
        self.device = device
        name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Logitech device"
        let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]] ?? []
        kind = DeviceKind(usages: pairs.compactMap { pair in
            guard let page = pair[kIOHIDDeviceUsagePageKey], let usage = pair[kIOHIDDeviceUsageKey] else { return nil }
            return HIDUsage(page: page, usage: usage)
        })
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, { context, _, _, _, _, report, length in
            guard let context else { return }
            let me = Unmanaged<LogiDevice>.fromOpaque(context).takeUnretainedValue()
            me.received(Array(UnsafeBufferPointer(start: report, count: length)))
        }, context)
    }

    deinit { reportBuffer.deallocate() }

    private func received(_ report: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        guard let waiting, let parsed = HIDPP.parse(report, feature: waiting.feature, function: waiting.function) else { return }
        reply = parsed
        self.waiting = nil
        waiting.semaphore.signal()
    }

    private func send(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBufferPointer {
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(bytes[0]), $0.baseAddress!, bytes.count) == kIOReturnSuccess
        }
    }

    /// Sends a request and waits for its reply. Must not run on the HID thread.
    func request(feature: UInt8, function: UInt8, params: [UInt8] = []) -> [UInt8]? {
        let semaphore = DispatchSemaphore(value: 0)
        lock.lock()
        waiting = (feature, function, semaphore)
        reply = nil
        lock.unlock()
        guard send(HIDPP.message(feature: feature, function: function, params: params)) else { return nil }
        let timedOut = semaphore.wait(timeout: .now() + 1.5) == .timedOut
        lock.lock()
        defer { lock.unlock() }
        waiting = nil
        if timedOut { return nil }
        if case .success(let bytes) = reply { return bytes }
        return nil
    }

    func featureIndex(_ id: UInt16) -> UInt8? {
        if let known = featureIndexes[id] { return known }
        guard let r = request(feature: 0, function: 0, params: [UInt8(id >> 8), UInt8(id & 0xFF)]), r[0] != 0 else { return nil }
        featureIndexes[id] = r[0]
        return r[0]
    }

    func readState() -> DeviceState? {
        guard let change = featureIndex(HIDPP.changeHost),
              let info = request(feature: change, function: 0) else { return nil }
        var names: [Int: String] = [:]
        if let hosts = featureIndex(HIDPP.hostsInfo) {
            for host in 0..<Int(info[0]) {
                names[host] = readHostName(feature: hosts, host: UInt8(host))
            }
        }
        let result = DeviceState(name: name, hostCount: Int(info[0]), currentHost: Int(info[1]), hostNames: names, kind: kind)
        state = result
        return result
    }

    private func readHostName(feature: UInt8, host: UInt8) -> String? {
        guard let info = request(feature: feature, function: 1, params: [host]) else { return nil }
        let length = Int(info[4])
        var bytes: [UInt8] = []
        while bytes.count < length {
            guard let chunk = request(feature: feature, function: 3, params: [host, UInt8(bytes.count)]) else { break }
            let text = Array(chunk[2...])
            if text.allSatisfy({ $0 == 0 }) { break }
            bytes += text
        }
        let name = String(decoding: bytes.prefix(length), as: UTF8.self).trimmingCharacters(in: .controlCharacters)
        return name.isEmpty ? nil : name
    }

    /// The device drops its connection straight away, so no reply is expected.
    func switchTo(host: Int) {
        guard let change = featureIndex(HIDPP.changeHost) else { return }
        _ = send(HIDPP.message(feature: change, function: 1, params: [UInt8(host)]))
    }
}

// MARK: - Device discovery

final class DeviceMonitor {
    var onChange: (() -> Void)?
    private let lock = NSLock()
    private var devices: [LogiDevice] = []
    /// macOS refused to open a device: Input Monitoring is off for this app.
    private(set) var needsPermission = false
    private let work = DispatchQueue(label: "logi-handoff.work")
    /// A switch that a device which was asleep at the time should still follow.
    private var pendingSwitch: (host: Int, until: Date, alreadySent: Set<String>)?

    var states: [DeviceState] {
        lock.lock()
        defer { lock.unlock() }
        return devices.compactMap(\.state).sorted { $0.name < $1.name }
    }

    func start() {
        let thread = Thread { [self] in
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatching(manager, [
                kIOHIDVendorIDKey: 0x046D,
                kIOHIDDeviceUsagePageKey: 0xFF43,
            ] as CFDictionary)
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
                Unmanaged<DeviceMonitor>.fromOpaque(context!).takeUnretainedValue().added(device)
            }, context)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
                Unmanaged<DeviceMonitor>.fromOpaque(context!).takeUnretainedValue().removed(device)
            }, context)
            IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            CFRunLoopRun()
        }
        thread.name = "logi-handoff.hid"
        thread.start()
    }

    private func added(_ device: IOHIDDevice) {
        let opened = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        debugLog("matched \((IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? "?"), open result \(String(opened, radix: 16))")
        if opened == kIOReturnNotPermitted {
            needsPermission = true
            onChange?()
        }
        guard opened == kIOReturnSuccess else { return }
        let logi = LogiDevice(device: device)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        lock.lock()
        devices.append(logi)
        lock.unlock()
        work.async { [self] in
            let state = logi.readState()
            debugLog("\(logi.name) state: \(state.map { "slot \($0.currentHost + 1) of \($0.hostCount)" } ?? "no reply")")
            if let pending = pendingSwitch, pending.until > Date(), !pending.alreadySent.contains(logi.name),
               let state, state.currentHost != pending.host {
                pendingSwitch?.alreadySent.insert(logi.name)
                logi.switchTo(host: pending.host)
            }
            onChange?()
        }
    }

    private func removed(_ device: IOHIDDevice) {
        lock.lock()
        devices.removeAll { $0.device === device }
        lock.unlock()
        onChange?()
    }

    func refresh(completion: (() -> Void)? = nil) {
        work.async { [self] in
            lock.lock()
            let all = devices
            lock.unlock()
            all.forEach { _ = $0.readState() }
            onChange?()
            completion?()
        }
    }

    /// Moves every connected device to `host`; a device that wakes up within 15 s follows.
    func switchAll(to host: Int) {
        work.async { [self] in
            lock.lock()
            let all = devices
            lock.unlock()
            all.forEach { $0.switchTo(host: host) }
            pendingSwitch = (host, Date().addingTimeInterval(15), Set(all.map(\.name)))
        }
    }
}

// MARK: - Menu bar UI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = DeviceMonitor()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var hotKeys: [EventHotKeyRef?] = []
    private var slots = SlotConfig.load()
    private var switching: (host: Int, until: Date)?

    /// The slot the devices were last sent to from this Mac, shown while they are away.
    private var awayHost: Int? {
        get { UserDefaults.standard.object(forKey: "awayHost") as? Int }
        set { UserDefaults.standard.set(newValue, forKey: "awayHost") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.autosaveName = "LogiHandoff"  // keeps a ⌘-dragged position across launches
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        debugLog("Input Monitoring access: \(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted ? "granted" : "not granted")")
        monitor.onChange = { [weak self] in DispatchQueue.main.async { self?.rebuildMenu() } }
        monitor.start()
        registerHotKeys()
        rebuildMenu()
    }

    private func label(_ host: Int, _ states: [DeviceState]) -> String {
        slots.label(for: host, deviceName: states.lazy.compactMap { $0.hostNames[host] }.first)
    }

    private func rebuildMenu() {
        let states = monitor.states
        let here = states.first?.currentHost
        if here != nil { awayHost = nil }
        if let switching, switching.until < Date() || states.isEmpty { self.switching = nil }

        // The dot has the color of the computer the keyboard and mouse are on (or heading to).
        let button = statusItem.button
        button?.image = StatusIcon.image(keyboardHere: states.contains { $0.kind == .keyboard },
                                         mouseHere: states.contains { $0.kind == .mouse })
        button?.imagePosition = .imageLeading
        let title = NSMutableAttributedString()
        if let dotHost = switching?.host ?? here ?? awayHost {
            title.append(NSAttributedString(string: " ●", attributes: [
                .foregroundColor: SlotColor.color(for: dotHost),
                .font: NSFont.systemFont(ofSize: 11),
                .baselineOffset: 1,
            ]))
        }
        if let switching {
            title.append(NSAttributedString(string: " → \(label(switching.host, states))"))
        }
        button?.attributedTitle = title
        button?.toolTip = here.map { "Keyboard & mouse are on this Mac (\(label($0, states)))" }
            ?? awayHost.map { "Keyboard & mouse are on \(label($0, states))" }

        let menu = NSMenu()
        if monitor.needsPermission && states.isEmpty {
            menu.addItem(disabled: "Logi Handoff needs Input Monitoring permission")
            menu.addItem(action: "Open Privacy Settings…", #selector(openPrivacySettings), target: self)
            menu.addItem(action: "Relaunch After Allowing", #selector(relaunch), target: self)
        } else if let here {
            menu.addItem(disabled: "Keyboard & mouse are on this Mac (\(label(here, states)))")
            for state in states where state.currentHost != here {
                menu.addItem(disabled: "\(state.name) is on \(label(state.currentHost, states))")
            }
        } else if let awayHost {
            menu.addItem(disabled: "Keyboard & mouse are on \(label(awayHost, states))")
        } else {
            menu.addItem(disabled: "Keyboard & mouse are not connected to this Mac")
        }
        menu.addItem(.separator())

        let slotCount = states.map(\.hostCount).max() ?? 3
        for host in 0..<slotCount where slots.isShown(host) {
            let suffix = host == here ? "  (this Mac)" : ""
            let item = NSMenuItem(title: "Send to \(label(host, states))\(suffix)", action: #selector(switchSlot(_:)),
                                  keyEquivalent: "\(host + 1)")
            item.keyEquivalentModifierMask = [.control, .option, .command]
            item.tag = host
            item.target = self
            item.state = host == here ? .on : .off
            item.image = SlotColor.dot(for: host)
            item.isEnabled = here != nil && host != here
            menu.addItem(item)
        }
        if here == nil && !monitor.needsPermission {
            menu.addItem(disabled: "Press the Easy-Switch button to bring them back")
        }

        menu.addItem(.separator())
        menu.addItem(action: "Slots…", #selector(editSlots), target: self)
        let login = menu.addItem(action: "Launch at Login", #selector(toggleLogin), target: self)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(action: "Refresh", #selector(refresh), target: self)
        menu.addItem(withTitle: "Quit Logi Handoff", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func switchSlot(_ sender: NSMenuItem) { switchTo(sender.tag) }

    func switchTo(_ host: Int) {
        guard slots.isShown(host), let here = monitor.states.first?.currentHost, host != here else { return }
        awayHost = host
        switching = (host, Date().addingTimeInterval(5))
        monitor.switchAll(to: host)
        rebuildMenu()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) { [weak self] in self?.rebuildMenu() }
    }

    @objc private func refresh() { monitor.refresh() }

    @objc private func openPrivacySettings() {
        let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        NSWorkspace.shared.open(URL(string: url)!)
    }

    /// macOS only applies a new Input Monitoring permission to a freshly started app.
    @objc private func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    /// One row per slot: a checkbox to show it in the menu and a name field.
    @objc private func editSlots() {
        let states = monitor.states
        let count = states.map(\.hostCount).max() ?? 3
        let rows = (0..<count).map { host -> (toggle: NSButton, name: NSTextField) in
            let toggle = NSButton(checkboxWithTitle: "Slot \(host + 1)", target: nil, action: nil)
            toggle.state = slots.isShown(host) ? .on : .off
            let name = NSTextField(string: slots.names[host] ?? "")
            name.placeholderString = states.lazy.compactMap { $0.hostNames[host] }.first ?? "Slot \(host + 1)"
            name.widthAnchor.constraint(equalToConstant: 220).isActive = true
            return (toggle, name)
        }
        let stack = NSStackView(views: rows.map { NSStackView(views: [$0.toggle, $0.name]) })
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.layoutSubtreeIfNeeded()
        stack.frame.size = stack.fittingSize

        let alert = NSAlert()
        alert.messageText = "Slots"
        alert.informativeText = "Tick the slots you use and give them names. An empty name uses the one the device stores."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for (host, row) in rows.enumerated() {
            slots.names[host] = row.name.stringValue
            if row.toggle.state == .on { slots.hidden.remove(host) } else { slots.hidden.insert(host) }
        }
        slots.save()
        rebuildMenu()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
        rebuildMenu()
    }

    // ⌃⌥⌘1 / 2 / 3 work from anywhere.
    private func registerHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let app = Unmanaged<AppDelegate>.fromOpaque(context!).takeUnretainedValue()
            DispatchQueue.main.async { app.switchTo(Int(id.id)) }
            return noErr
        }, 1, &spec, me, nil)

        let keys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3]
        for (host, key) in keys.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x4C4F4749), id: UInt32(host)) // 'LOGI'
            RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &ref)
            hotKeys.append(ref)
        }
    }
}

/// Keyboard and mouse symbols, each lit when that device is connected to this Mac and dimmed otherwise.
enum StatusIcon {
    static func image(keyboardHere: Bool, mouseHere: Bool) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let symbols = [("keyboard", keyboardHere), ("computermouse", mouseHere)].compactMap { name, here in
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config).map { ($0, here) }
        }
        let gap: CGFloat = 2
        let width = symbols.reduce(0) { $0 + $1.0.size.width } + gap * CGFloat(symbols.count - 1)
        let height = symbols.map(\.0.size.height).max() ?? 16
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for (symbol, here) in symbols {
                let rect = NSRect(x: x, y: (height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height)
                symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: here ? 1 : 0.3)
                x += symbol.size.width + gap
            }
            return true
        }
        image.isTemplate = true  // follows the light/dark menu bar
        image.accessibilityDescription = "Logi Handoff: keyboard \(keyboardHere ? "on" : "off") this Mac, mouse \(mouseHere ? "on" : "off") this Mac"
        return image
    }
}

/// One color per Easy-Switch slot, used for the menu bar dot and the menu items.
enum SlotColor {
    static let palette: [NSColor] = [.systemBlue, .systemGreen, .systemOrange]

    static func color(for host: Int) -> NSColor { palette[host % palette.count] }

    static func dot(for host: Int) -> NSImage {
        let size = NSSize(width: 10, height: 10)
        return NSImage(size: size, flipped: false) { rect in
            color(for: host).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}

extension NSMenu {
    func addItem(disabled title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
    }

    @discardableResult
    func addItem(action title: String, _ selector: Selector, target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = target
        addItem(item)
        return item
    }
}

// MARK: - Entry point

if CommandLine.arguments.contains("--status") {
    // Prints what each device reports, then exits. Handy for checking without the UI.
    let monitor = DeviceMonitor()
    monitor.start()
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
        monitor.refresh {
            for state in monitor.states {
                print("\(state.name) (\(state.kind)): slot \(state.currentHost + 1) of \(state.hostCount)")
                for host in 0..<state.hostCount {
                    print("   \(host + 1): \(state.hostNames[host] ?? "(no name stored)")\(host == state.currentHost ? "  <- active" : "")")
                }
            }
            if monitor.states.isEmpty { print("No Logitech devices found") }
            exit(0)
        }
    }
    RunLoop.main.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
