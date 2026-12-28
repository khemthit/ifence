import FenceCore
import SwiftUI

/// Where the menu and the notifications lead to.
enum Screen: Hashable {
    case main, settings
    /// These show the main window as well: with the page of a folder, or with the panel to choose a new one.
    case folder(String), addFolder
}

extension Notification.Name { static let folderFromFinder = Self("folderFromFinder") }

/// The windows of the app. They are AppKit windows because SwiftUI opens its first window at every launch, and cannot open one
/// after a click on a notification.
@MainActor final class Windows: NSObject, NSWindowDelegate {
    private let model: Model
    let login = LoginItem()
    private(set) var main: NSWindow?
    private(set) var settings: NSWindow?
    /// What the main window is showing. As long as it is open.
    private(set) var desk: Desk?
    /// Where the user has left it.
    private var frame: NSRect?
    var bringToFront: (NSWindow) -> Void = { window in
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)   // the last step, because macOS refuses it to an app that shows no window yet
    }
    /// Asks for a folder to add, or for something in this one.
    lazy var choose: (String?) async -> [String] = { [weak self] in await self?.ask(for: $0) ?? [] }

    init(model: Model) { self.model = model }

    func show(_ screen: Screen) {
        let window = screen == .settings ? settings ?? makeSettings() : main ?? makeMain()
        bringToFront(window)
        // Again when the menu is gone, which may take the focus along.
        DispatchQueue.main.async { self.bringToFront(window) }
        switch screen {
        case .main, .settings: break
        case .folder(let path):
            desk?.selection = path   // at once, or another page would flash up
            Task { [desk] in await desk?.show(path) }
        case .addFolder:
            guard window.attachedSheet == nil else { break }
            Task { [desk] in await desk?.open(await choose(nil)) }
        }
    }

    /// From the entry in Finder, which says "Keep Out of iCloud…".
    func open(_ paths: [String]) async {
        show(.main)
        await desk?.open(paths, as: .keepOut)
    }

    /// Shows an alert, and returns whether the user has chosen its first button.
    var isAgreed: (NSAlert) -> Bool = { $0.runModal() == .alertFirstButtonReturn }

    /// Command-Q in a window. Most people only want to get rid of that, and would not notice that new items go to iCloud from then on.
    func quit(from window: NSWindow?) {
        if !model.folders.isEmpty, !model.isPaused {
            let alert = NSAlert()
            alert.messageText = "Quit iFence?"
            alert.informativeText = "New items then go to iCloud until you open it again."
            alert.addButton(withTitle: window == nil ? "Keep iFence Open" : "Close Window Only")   // nothing on the screen may tell that the keys go to iFence
            alert.addButton(withTitle: "Quit iFence")
            if isAgreed(alert) { (window?.sheetParent ?? window)?.close(); return }
        }
        NSApp.terminate(nil)
    }

    private func makeMain() -> NSWindow {
        let desk = Desk(model: model)
        self.desk = desk
        let window = window("iFence", MainView(model: model, desk: desk, login: login, close: { [weak self] in self?.main?.close() }, choose: { [weak self] in await self?.choose($0) ?? [] }))
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true   // no line below it
        if let frame { window.setFrame(frame, display: false) }
        main = window
        return window
    }

    private func makeSettings() -> NSWindow {
        let window = window("iFence Settings", SettingsView(login: login, terminal: TerminalTool()))
        settings = window
        return window
    }

    private func window(_ title: String, _ view: some View) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        let content = NSHostingController(rootView: view)
        window.contentViewController = content
        window.setContentSize(content.view.fittingSize)
        window.title = title
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.delegate = self
        window.center()
        return window
    }

    /// With a second folder the window grows to the right, and the settings grow downwards. That is where their buttons are.
    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, !window.inLiveResize, !window.styleMask.contains(.fullScreen),
              let screen = window.screen?.visibleFrame else { return }
        let frame = window.frame
        let place = NSPoint(x: frame.maxX > screen.maxX ? max(screen.minX, screen.maxX - frame.width) : frame.minX,
                            y: max(frame.minY, min(screen.minY, screen.maxY - frame.height)))
        if place != frame.origin { window.setFrameOrigin(place) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === main { (frame, main, desk) = (window.frame, nil, nil) } else { settings = nil }
    }

    /// The panel of macOS.
    private func ask(for folder: String?) async -> [String] {
        guard let main else { return [] }
        // Not `NSOpenPanel()`, which hides that there can be none: while macOS is too busy with iCloud Drive, it waits for a minute and gives nothing, to every app.
        guard let panel = NSOpenPanel.perform(NSSelectorFromString("openPanel"))?.takeUnretainedValue() as? NSOpenPanel else {
            model.outcome = ("macOS cannot show your folders right now",
                             "This can happen for a while after many files have left iCloud. Try again in a few minutes, or drag the folder from Finder onto this window.")
            return []
        }
        panel.canChooseDirectories = true
        panel.canChooseFiles = folder != nil
        panel.allowsMultipleSelection = folder != nil
        panel.canDownloadUbiquitousContents = false   // or choosing a folder would download it
        panel.showsHiddenFiles = folder != nil   // what tools make often has a name with a dot in front
        panel.message = folder == nil ? "Choose the folder with your projects, or all of iCloud Drive. Nothing changes yet."
            : "Choose what should stay on this Mac only. Nothing changes yet."
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: folder ?? iCloudDrive)
        return await panel.beginSheetModal(for: main) == .OK ? panel.urls.map(\.path) : []
    }
}
