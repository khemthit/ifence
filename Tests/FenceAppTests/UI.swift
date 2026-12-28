import AppKit
import SwiftUI
import Testing
@testable import FenceApp

/// A window that never appears on the screen, used as a person would: by reading and pressing.
/// Reads what macOS tells a screen reader, so a control without a name cannot be found either.
@MainActor final class UI {
    let window: NSWindow

    private static let isPrepared: Void = {
        NSApplication.shared.setActivationPolicy(.prohibited)   // never takes the focus. A window that is ordered to the front would still be seen
        // What a screen reader sets. SwiftUI describes its views only then.
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
    }()

    init(_ window: NSWindow) {
        _ = Self.isPrepared
        for left in NSApp.windows where Self.isAlert(left) { left.close() }   // of a test that failed, or this one would read it
        self.window = window
        window.appearance = NSAppearance(named: .aqua)
    }

    convenience init(_ view: some View) {
        _ = Self.isPrepared
        let window = QuietWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view.environment(\.controlActiveState, .key))
        window.setContentSize(window.contentViewController!.view.fittingSize)
        self.init(window)
    }

    /// Everything there is to read, in the alert or the sheet if one is open.
    var texts: [String] { Self.texts(in: front) }

    /// What can still be seen on the page below a question.
    var behind: [String] { Self.texts(in: window) }

    private static func texts(in window: NSWindow) -> [String] {
        nodes(in: window).flatMap { [$0.text($0.accessibilityLabel), $0.text($0.accessibilityTitle), $0.text($0.accessibilityValue)] }.filter { !$0.isEmpty }
    }

    func shows(_ text: String) -> Bool { texts.contains { $0.contains(text) } }

    func isEnabled(_ control: String) -> Bool { find(control)?.isAccessibilityEnabled?() == true }

    /// A tick or a switch.
    func isOn(_ control: String) -> Bool { find(control).map { $0.text($0.accessibilityValue) } == "1" }

    /// False if there is no such control or it cannot be used now.
    @discardableResult func press(_ control: String) -> Bool {
        // The menu of one would come to the screen.
        guard isEnabled(control), let node = find(control), node.text(node.accessibilityRole) != "AXMenuButton" else { return false }
        // Controls of AppKit itself: the buttons of an alert and the switch in a form.
        if let control = node as? NSControl ?? (node as? NSButtonCell)?.controlView as? NSControl {
            control.performClick(nil)
            return true
        }
        return node.accessibilityPerformPress?() == true
    }

    /// Presses a key. Returns whether a button stood for it.
    func type(_ key: KeyEquivalent) -> Bool {
        let key = String(key.character), window = front
        return window.performKeyEquivalent(with: .keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
    }

    /// Types into the only text field, as from the keyboard.
    func enter(_ text: String) {
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        guard let field = window.contentView.map(fields)?.first(where: \.isEditable), window.makeFirstResponder(field) else { return }
        (field.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
    }

    /// Goes to whatever has the focus. A key that is pressed with `type` goes to the buttons only.
    func pressReturn() { pressKey("\r", code: 36) }
    func pressEscape() { pressKey("\u{1B}", code: 53) }

    private func pressKey(_ character: String, code: UInt16) {
        window.sendEvent(.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                   characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!)
        settle()
    }

    func wait(until isDone: () -> Bool) async -> Bool {
        await FenceAppTests.wait {
            settle()
            return isDone()
        }
    }

    func place(of control: String) -> NSRect { find(control)?.accessibilityFrame?() ?? .zero }

    /// Whether nothing of it is cut off or scrolled away.
    func isInView(_ control: String) -> Bool {
        guard let node = find(control), let frame = node.accessibilityFrame?() else { return false }
        var around: [NSRect] = [], parent = node.accessibilityParent?() ?? nil
        while let next = parent {
            let node = unsafeBitCast(next as AnyObject, to: Node.self)
            if ["AXScrollArea", "AXWindow"].contains(node.text(node.accessibilityRole)) { around.append(node.accessibilityFrame?() ?? .zero) }
            parent = node.accessibilityParent?() ?? nil
        }
        return !around.isEmpty && around.allSatisfy { $0.contains(frame) }
    }

    /// Less than all lines need when a text is cut off. What macOS tells a screen reader is the whole text in any case.
    func count(of control: String) -> Int { nodes.filter { [$0.text($0.accessibilityLabel), $0.text($0.accessibilityTitle)].contains(control) }.count }

    func height(of text: String) -> CGFloat { nodes.first { $0.text($0.accessibilityValue) == text }?.accessibilityFrame?().height ?? 0 }

    /// Whether whoever types writes into the text field.
    var isInField: Bool { (window.firstResponder as? NSTextView)?.isFieldEditor == true }

    /// So that nothing has to be scrolled into view. What is not there cannot be read either.
    func grow() {
        window.setContentSize(NSSize(width: window.contentLayoutRect.width, height: 1500))
        settle()
    }

    /// As small as somebody can make it.
    func shrink() {
        window.setContentSize(.zero)
        settle()
    }

    /// For a person to look at, when the environment names a folder for it. `sheet` is drawn over the page.
    func picture(_ name: String, sheet: UI? = nil) {
        guard let folder = ProcessInfo.processInfo.environment["FENCE_PICTURES"], let view = window.contentView?.superview else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for (suffix, look) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            window.appearance = NSAppearance(named: look)
            sheet?.window.appearance = window.appearance
            settle()
            sheet?.settle()
            let page = Self.draw(view, in: window)
            if let sheet, let view = sheet.window.contentView {
                let small = Self.draw(view, in: sheet.window), size = view.bounds.size, whole = page.size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: page)
                NSColor.black.withAlphaComponent(0.3).setFill()
                NSRect(origin: .zero, size: whole).fill(using: .sourceOver)
                let place = NSRect(x: (whole.width - size.width) / 2, y: max((whole.height - size.height) / 2, 0), width: size.width, height: size.height)
                let edge = NSBezierPath(roundedRect: place, xRadius: 14, yRadius: 14)
                NSGraphicsContext.saveGraphicsState()
                edge.addClip()
                small.draw(in: place)
                NSGraphicsContext.restoreGraphicsState()
                NSColor.gray.withAlphaComponent(0.4).setStroke()
                edge.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
            #expect(throws: Never.self) { try page.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)\(suffix).png")) }
        }
        window.appearance = NSAppearance(named: .aqua)
    }

    private static func draw(_ view: NSView, in window: NSWindow) -> NSBitmapImageRep {
        let size = view.bounds.size
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = size
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
            NSGraphicsContext.restoreGraphicsState()
            view.cacheDisplay(in: view.bounds, to: image)
        }
        return image
    }

    /// Lets SwiftUI draw what has changed.
    private func settle() {
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date() + 0.02)
    }

    private static func isAlert(_ window: NSWindow) -> Bool { window.className.contains("Alert") && window.isVisible }

    private var alert: NSWindow? { NSApp.windows.first(where: Self.isAlert) }

    /// Nothing else can be used while it is open.
    private var front: NSWindow { alert ?? window.attachedSheet ?? window }

    /// Whether a question has come down over the page.
    var hasSheet: Bool { window.attachedSheet != nil }

    private func find(_ control: String) -> Node? {
        nodes.first {
            ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuButton"].contains($0.text($0.accessibilityRole))
                && [$0.text($0.accessibilityLabel), $0.text($0.accessibilityTitle), $0.name].contains(control)
        }
    }

    private var nodes: [Node] { Self.nodes(in: front) }

    private static func nodes(in window: NSWindow) -> [Node] {
        guard let start = window.contentView else { return [] }
        var found: [Node] = []
        func add(_ thing: Any) {
            let node = unsafeBitCast(thing as AnyObject, to: Node.self)
            found.append(node)
            if let table = thing as? NSTableView {   // its rows say nothing, but the views in them do
                for row in 0..<table.numberOfRows { for column in 0..<table.numberOfColumns {
                    if let view = table.view(atColumn: column, row: row, makeIfNecessary: true) { add(view) }
                } }
                return
            }
            for child in node.accessibilityChildren?() ?? [] { add(child) }
        }
        add(start)
        return found
    }
}

/// What a test says when it fails: all that can be read there. Without this it would look into everything that the window consists of, and crash.
extension UI: CustomTestStringConvertible, CustomReflectable {
    nonisolated var testDescription: String { MainActor.assumeIsolated { texts.joined(separator: " | ") } }
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}

@available(macOS 14.4, *) extension MenuUI: CustomTestStringConvertible, CustomReflectable {
    nonisolated var testDescription: String { MainActor.assumeIsolated { lines.joined(separator: "; ") } }
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Holds the sheets of SwiftUI instead of showing them. SwiftUI gives them only to a window that says it is visible.
private final class QuietWindow: NSWindow {
    private var held: (window: NSWindow, end: ((NSApplication.ModalResponse) -> Void)?)?
    private var hasAlert = false   // those are left to macOS, which keeps them to itself as well when the window is not visible
    override var isVisible: Bool { hasAlert ? super.isVisible : true }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }   // macOS would cut it to the size of the screen
    override var attachedSheet: NSWindow? { held?.window ?? super.attachedSheet }
    override func beginSheet(_ window: NSWindow, completionHandler end: ((NSApplication.ModalResponse) -> Void)? = nil) {
        if window.className.contains("Alert") {
            hasAlert = true
            super.beginSheet(window) { self.hasAlert = false; end?($0) }
        } else if held?.window !== window { held = (window, end) }
    }
    override func endSheet(_ window: NSWindow, returnCode: NSApplication.ModalResponse) {
        guard let known = held, known.window === window else { return super.endSheet(window, returnCode: returnCode) }
        held = nil
        known.end?(returnCode)
    }
    override func endSheet(_ window: NSWindow) { endSheet(window, returnCode: .stop) }
}

/// The menu below the icon, used in the same way without ever being opened.
@available(macOS 14.4, *) @MainActor final class MenuUI {
    private let menu: NSMenu

    init(_ view: some View) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        menu = NSHostingMenu(rootView: view)
    }

    /// From top to bottom. What stands below an item in small letters follows after a bar, and a dash is a separator.
    var lines: [String] { menu.items.map(Self.words) }

    /// Those of a submenu, without the separators that macOS leaves out at its ends.
    func lines(in title: String) -> [String] { (find(title)?.submenu?.items ?? []).filter { !$0.isSeparatorItem }.map(Self.words) }

    /// Also in the submenus.
    func shows(_ text: String) -> Bool { items.contains { Self.words($0).contains(text) } }

    /// Shown when the pointer rests on something.
    func explains(_ text: String) -> Bool { items.contains { $0.toolTip?.contains(text) == true } }

    /// Whether it has a tick.
    func isOn(_ title: String) -> Bool { find(title)?.state == .on }

    /// False if there is no such item or it cannot be chosen now.
    @discardableResult func choose(_ title: String) -> Bool {
        guard let item = find(title), item.isEnabled, item.action != nil, let menu = item.menu else { return false }
        menu.performActionForItem(at: menu.index(of: item))
        return true
    }

    func wait(until isDone: () -> Bool) async -> Bool {
        await FenceAppTests.wait {
            RunLoop.current.run(until: Date() + 0.02)
            return isDone()
        }
    }

    private static func words(_ item: NSMenuItem) -> String { item.isSeparatorItem ? "-" : item.title + (item.subtitle.map { " | " + $0 } ?? "") }

    private var items: [NSMenuItem] {
        func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        return all(menu)
    }

    private func find(_ title: String) -> NSMenuItem? { items.first { $0.title == title } }
}

/// The part of the screen reader interface that SwiftUI implements without saying so.
@MainActor @objc private protocol Node {
    @objc optional func accessibilityRole() -> Any?    // SwiftUI can answer each of these with formatted text
    @objc optional func accessibilityLabel() -> Any?
    @objc optional func accessibilityTitle() -> Any?
    @objc optional func accessibilityValue() -> Any?
    @objc optional func accessibilityFrame() -> NSRect
    @objc optional func accessibilityParent() -> Any?
    @objc optional func accessibilityChildren() -> [Any]?
    @objc optional func accessibilityTitleUIElement() -> Any?
    @objc optional func isAccessibilityEnabled() -> Bool
    @objc optional func accessibilityPerformPress() -> Bool
}

private extension Node {
    /// What another element says about this one, as with a switch in a form.
    @MainActor var name: String {
        guard let title = accessibilityTitleUIElement?() ?? nil else { return "" }
        let node = unsafeBitCast(title as AnyObject, to: Node.self)
        return [node.text(node.accessibilityLabel), node.text(node.accessibilityValue)].first { !$0.isEmpty } ?? ""
    }
    @MainActor func text(_ ask: (() -> Any?)?) -> String { (ask?() ?? nil).map { ($0 as? NSAttributedString)?.string ?? "\($0)" } ?? "" }
}
