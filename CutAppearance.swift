import AppKit
import ApplicationServices

final class CutAppearance {
    private struct Item {
        let file: AXUIElement
        let url: URL
        let icon: AXUIElement?

        init?(_ selected: AXUIElement) {
            let row = selected.attribute(kAXRoleAttribute) as? String == kAXRowRole
            let children = row ? selected.children.first?.children ?? [] : selected.children
            guard let file = children.first(where: { $0.url != nil }), let url = file.url else { return nil }
            self.file = file
            self.url = url
            icon = children.first { $0.attribute(kAXRoleAttribute) as? String == kAXImageRole }
        }

        var frame: CGRect? {
            guard file.url == url, let frame = file.frame else { return nil }
            return icon?.frame.map { frame.union($0) } ?? frame
        }
    }

    private let finder: AXUIElement
    private let window: AXUIElement
    private let content: AXUIElement
    private let viewport: AXUIElement
    private let items: [Item]
    private let pid: pid_t
    private let tint = CutTintView()
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )

    init?(finder app: NSRunningApplication) {
        pid = app.processIdentifier
        finder = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(finder, 0.08)
        guard let window = finder.element(kAXFocusedWindowAttribute),
              let content = finder.element(kAXFocusedUIElementAttribute)
        else { return nil }
        self.window = window
        self.content = content
        let parent = content.element(kAXParentAttribute)
        let outer = parent?.element(kAXParentAttribute)
        if let outer, outer.attribute(kAXRoleAttribute) as? String == kAXScrollAreaRole {
            viewport = outer
        } else {
            viewport = content
        }

        let selection = content.elements(kAXSelectedRowsAttribute, limit: 64)
            ?? content.elements(kAXSelectedChildrenAttribute, limit: 64) ?? []
        // shortcut: read at most 64 selected items, batch visible-item queries for larger selections.
        items = selection.compactMap(Item.init)
        guard !items.isEmpty else { return nil }

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = tint
    }

    func refresh() {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              finder.element(kAXFocusedWindowAttribute) == window,
              let focus = finder.element(kAXFocusedUIElementAttribute),
              focus == content,
              let windowFrame = window.frame,
              let contentFrame = content.frame,
              let visibleFrame = viewport.frame,
              let screenTop = NSScreen.screens.first?.frame.maxY
        else { hide(); return }

        let clip = windowFrame.intersection(contentFrame).intersection(visibleFrame)
        let frames = items.compactMap(\.frame).map { $0.intersection(clip) }.filter { !$0.isEmpty }
        guard let first = frames.first, let windowNumber = windowNumber(at: windowFrame) else { hide(); return }

        let bounds = frames.dropFirst().reduce(first) { $0.union($1) }
        tint.regions = frames.map {
            CGRect(x: $0.minX - bounds.minX, y: bounds.maxY - $0.maxY, width: $0.width, height: $0.height)
        }
        let frame = CGRect(x: bounds.minX, y: screenTop - bounds.maxY, width: bounds.width, height: bounds.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.order(.above, relativeTo: windowNumber)
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }

    private func windowNumber(at frame: CGRect) -> Int? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.first {
            guard $0[kCGWindowOwnerPID as String] as? pid_t == pid,
                  $0[kCGWindowLayer as String] as? Int == 0,
                  let bounds = $0[kCGWindowBounds as String] as? NSDictionary
            else { return false }
            return CGRect(dictionaryRepresentation: bounds) == frame
        }?[kCGWindowNumber as String] as? Int
    }
}

private final class CutTintView: NSView {
    var regions: [CGRect] = [] {
        didSet { if regions != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        NSColor.windowBackgroundColor.withAlphaComponent(0.65).setFill()
        for region in regions where dirtyRect.intersects(region) {
            NSBezierPath(roundedRect: region, xRadius: 3, yRadius: 3).fill()
        }
    }
}

private extension AXUIElement {
    func attribute(_ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(self, key as CFString, &value)
        return value
    }

    func element(_ key: String) -> AXUIElement? {
        guard let value = attribute(key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    func elements(_ key: String, limit: Int) -> [AXUIElement]? {
        var values: CFArray?
        AXUIElementCopyAttributeValues(self, key as CFString, 0, limit, &values)
        return values as? [AXUIElement]
    }

    var children: [AXUIElement] { elements(kAXChildrenAttribute, limit: 8) ?? [] }
    var url: URL? { attribute(kAXURLAttribute) as? URL }

    var frame: CGRect? {
        guard let value = attribute("AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &rect) ? rect : nil
    }
}
