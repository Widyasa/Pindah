import AppKit
import ApplicationServices
import Carbon
import ServiceManagement

private struct CutClipboard {
    private(set) var awaitingCopyFrom: Int?
    private(set) var readyAt: Int?

    mutating func beginCopy(at generation: Int) {
        awaitingCopyFrom = generation
        readyAt = nil
    }

    mutating func observeCopy(at generation: Int, containsFiles: Bool) {
        guard let previous = awaitingCopyFrom, generation != previous else { return }
        awaitingCopyFrom = nil
        if containsFiles { readyAt = generation }
    }

    mutating func consumeMove(at generation: Int) -> Bool {
        let shouldMove = readyAt == generation
        self = CutClipboard()
        return shouldMove
    }
}

private struct Remap {
    let keyCode: Int64
    var addOption = false

    func apply(to event: CGEvent) {
        event.setIntegerValueField(.keyboardEventKeycode, value: keyCode)
        // An explicit Unicode payload would override the remapped virtual key.
        var empty: UniChar = 0
        event.keyboardSetUnicodeString(stringLength: 0, unicodeString: &empty)
        if addOption { event.flags.insert(.maskAlternate) }
    }
}

private final class Pindah: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let status = NSMenuItem()
    private let access = NSMenuItem(
        title: "Izinkan akses pintasan…", action: #selector(requestAccess), keyEquivalent: ""
    )
    private let login = NSMenuItem(
        title: "Buka saat login", action: #selector(toggleLogin), keyEquivalent: ""
    )
    private var tap: CFMachPort?
    private var permissionTimer: Timer?
    private var copyTimer: Timer?
    private var appearanceTimer: Timer?
    private var appearance: CutAppearance?
    private var clipboard = CutClipboard()
    private var remappedKeys: [Int64: Remap] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(status)
        access.target = self
        menu.addItem(access)
        menu.addItem(.separator())
        login.target = self
        menu.addItem(login)
        menu.addItem(withTitle: "Keluar dari Pindah", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        refreshAccess()
        if !AXIsProcessTrusted() { requestAccess() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshAccess()
        updateLoginItem()
    }

    private func updateLoginItem() {
        let state = SMAppService.mainApp.status
        login.title = state == .requiresApproval ? "Izinkan buka saat login…" : "Buka saat login"
        login.state = state == .enabled ? .on : .off
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Pengaturan buka saat login gagal diubah"
            alert.runModal()
        }
        updateLoginItem()
    }

    @objc private func requestAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            refreshAccess()
            return
        }

        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            self?.refreshAccess()
        }
    }

    private func refreshAccess() {
        if AXIsProcessTrusted() {
            if tap == nil { startTap() }
            if let tap, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
        } else if let tap {
            CFMachPortInvalidate(tap)
            self.tap = nil
            resetCut()
            remappedKeys.removeAll()
        }

        let active = tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
        status.title = active ? "Finder  ⌘X lalu ⌘V" : "Pintasan belum aktif"
        access.isHidden = active
        statusItem.button?.image = NSImage(
            systemSymbolName: active ? "scissors" : "scissors.badge.ellipsis",
            accessibilityDescription: "Pindah"
        ) ?? NSImage(systemSymbolName: "scissors", accessibilityDescription: "Pindah")
        statusItem.button?.toolTip = "Pindah"
    }

    private func startTap() {
        let events: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        tap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                return Unmanaged<Pindah>.fromOpaque(context).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let tap else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let unchanged = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetCut()
            remappedKeys.removeAll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return unchanged
        }
        if type == .leftMouseDown || type == .rightMouseDown {
            if clipboard.awaitingCopyFrom != nil {
                observeCopy()
                if clipboard.readyAt == nil { resetCut() }
            }
            return unchanged
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            remappedKeys.removeValue(forKey: keyCode)?.apply(to: event)
            return unchanged
        }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return remappedKeys[keyCode] == nil ? unchanged : nil
        }
        remappedKeys.removeValue(forKey: keyCode)

        let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn]
        if keyCode == kVK_Escape, event.flags.intersection(modifiers).isEmpty,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
            resetCut()
        }
        guard event.flags.intersection(modifiers) == .maskCommand,
              let key = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased(),
              ["c", "x", "v"].contains(key)
        else { return unchanged }

        if key == "c" || key == "x" { resetCut() }
        guard key != "c",
              key == "x" || clipboard.readyAt != nil || clipboard.awaitingCopyFrom != nil,
              let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == "com.apple.finder"
        else { return unchanged }

        let target = event.getIntegerValueField(.eventTargetUnixProcessID)
        guard (target == 0 || target == front.processIdentifier), finderFileContext(pid: front.processIdentifier)
        else { return unchanged }

        let remap: Remap
        if key == "x" {
            guard let copyKey = copyKeyCode() else { return unchanged }
            beginCopy()
            remap = Remap(keyCode: copyKey)
        } else {
            observeCopy()
            let shouldMove = clipboard.consumeMove(at: NSPasteboard.general.changeCount)
            resetCut()
            guard shouldMove else { return unchanged }
            remap = Remap(keyCode: keyCode, addOption: true)
        }

        remappedKeys[keyCode] = remap
        remap.apply(to: event)
        return unchanged
    }

    private func beginCopy() {
        clipboard.beginCopy(at: NSPasteboard.general.changeCount)
        // shortcut: Finder copy has a short confirmation window; use an explicit acknowledgement if Finder exposes one.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if ProcessInfo.processInfo.systemUptime >= deadline ||
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.finder" {
                self.resetCut()
                return
            }
            self.observeCopy()
            if self.clipboard.awaitingCopyFrom == nil { timer.invalidate() }
        }
        copyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func observeCopy() {
        guard let previous = clipboard.awaitingCopyFrom else { return }
        let pasteboard = NSPasteboard.general
        let generation = pasteboard.changeCount
        guard generation != previous else { return }
        let containsFiles = pasteboard.types?.contains(.fileURL) == true
        guard pasteboard.changeCount == generation else { resetCut(); return }
        clipboard.observeCopy(at: generation, containsFiles: containsFiles)
        if clipboard.readyAt == generation, let finder = NSWorkspace.shared.frontmostApplication,
           finder.bundleIdentifier == "com.apple.finder" {
            showCutAppearance(in: finder, generation: generation)
        }
    }

    private func showCutAppearance(in finder: NSRunningApplication, generation: Int) {
        guard let appearance = CutAppearance(finder: finder) else { return }
        self.appearance = appearance
        appearance.refresh()
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard NSPasteboard.general.changeCount == generation else { self.resetCut(); return }
            self.appearance?.refresh()
        }
        timer.tolerance = 0.03
        appearanceTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func resetCut() {
        copyTimer?.invalidate()
        appearanceTimer?.invalidate()
        appearance?.hide()
        appearance = nil
        clipboard = CutClipboard()
    }
}

private func finderFileContext(pid: pid_t) -> Bool {
    let finder = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(finder, 0.12)
    var focus: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(finder, kAXFocusedUIElementAttribute as CFString, &focus)
    // Finder may have no focused accessibility element when the Desktop is selected.
    if result == .noValue { return true }
    guard result == .success, let focus, CFGetTypeID(focus) == AXUIElementGetTypeID() else { return false }
    let element = unsafeDowncast(focus, to: AXUIElement.self)

    var role: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
          let role = role as? String
    else { return false }
    return ![kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXMenuRole, kAXMenuItemRole].contains(role)
}

private func copyKeyCode() -> Int64? {
    let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
    guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
    guard let bytes = CFDataGetBytePtr(data) else { return nil }
    let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)

    for keyCode in UInt16(0)..<128 {
        var deadKeyState: UInt32 = 0
        var count = 0
        var character: UniChar = 0
        let result = UCKeyTranslate(
            layout, keyCode, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, 1, &count, &character
        )
        if result == noErr, count == 1, character == 99 { return Int64(keyCode) }
    }
    return nil
}

private func selfTest() {
    var clipboard = CutClipboard()
    precondition(!clipboard.consumeMove(at: 10))

    clipboard.beginCopy(at: 10)
    clipboard.observeCopy(at: 10, containsFiles: true)
    precondition(!clipboard.consumeMove(at: 10))

    clipboard.beginCopy(at: 10)
    clipboard.observeCopy(at: 11, containsFiles: false)
    precondition(!clipboard.consumeMove(at: 11))

    clipboard.beginCopy(at: 11)
    clipboard.observeCopy(at: 12, containsFiles: true)
    precondition(!clipboard.consumeMove(at: 13))

    clipboard.beginCopy(at: 13)
    clipboard.observeCopy(at: 14, containsFiles: true)
    precondition(clipboard.consumeMove(at: 14))
    precondition(!clipboard.consumeMove(at: 14))

    let paste = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)!
    paste.flags = .maskCommand
    Remap(keyCode: Int64(kVK_ANSI_V), addOption: true).apply(to: paste)
    precondition(paste.flags == [.maskCommand, .maskAlternate])
    let cut = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_X), keyDown: true)!
    cut.flags = .maskCommand
    var originalCharacter: UniChar = 120
    cut.keyboardSetUnicodeString(stringLength: 1, unicodeString: &originalCharacter)
    Remap(keyCode: Int64(kVK_ANSI_C)).apply(to: cut)
    precondition(cut.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_C))
    var remainingCharacters = 0
    cut.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &remainingCharacters, unicodeString: nil)
    precondition(remainingCharacters == 0)
    print("Pindah self-test passed")
}

if CommandLine.arguments.contains("--self-test") {
    selfTest()
} else {
    let application = NSApplication.shared
    let app = Pindah()
    application.delegate = app
    application.run()
}
