import Combine
import SwiftUI

/// With the SDK of macOS 27, `@State` is a macro that the Command Line Tools cannot expand. This is what it stands for.
typealias ViewState = SwiftUI.State

@main @MainActor enum Start {
    static func main() {
        guard let alert = dragFirst() else { return FenceApp.main() }
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

struct FenceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: delegate.model, login: delegate.windows.login, show: delegate.windows.show)
        } label: {
            MenuBarIcon(model: delegate.model)
        }
        .menuBarExtraStyle(.menu)
        .commands {
            // The main menu of such an app is never seen, but its shortcuts work. These are missing in it.
            CommandGroup(after: .newItem) { Button("Close") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w") }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { delegate.windows.show(.settings) }.keyboardShortcut(",") }
            CommandGroup(replacing: .appTermination) { Button("Quit iFence") { delegate.windows.quit(from: NSApp.keyWindow) }.keyboardShortcut("q") }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: Model
    let windows: Windows
    private let notifier: Notifier
    private var observers: Set<AnyCancellable> = []
    /// Only while the app starts.
    var isStartedAtLogin = { isLogin(NSAppleEventManager.shared().currentAppleEvent) }
    var quietUntil = Date.distantPast

    /// Whether macOS has opened the app because the user logged in.
    static func isLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEOpenApplication && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    convenience override init() { self.init(model: nil) }

    init(model: Model?) {
        let notifier = Notifier()
        self.notifier = notifier
        self.model = model ?? Model(defaults: .standard, notify: notifier.send)
        windows = Windows(model: self.model)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Every watched folder keeps about a dozen files open, and macOS allows an app 256. Without more, nearly all of them stop when there are too many.
        var files = rlimit()
        getrlimit(RLIMIT_NOFILE, &files)
        files.rlim_cur = min(files.rlim_max, rlim_t(OPEN_MAX))
        setrlimit(RLIMIT_NOFILE, &files)
        notifier.open = { [unowned self] path in windows.show(.folder(path)) }
        // Not before there is a folder to report about.
        model.$folders.map(\.isEmpty).removeDuplicates().filter { !$0 }.sink { [notifier] _ in notifier.ask() }.store(in: &observers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main).sink { [model] _ in model.rescan() }.store(in: &observers)
        // The menu and the window: sizes grow without any event that would tell.
        for opening in [NSMenu.didBeginTrackingNotification, NSWindow.didBecomeKeyNotification] {
            NotificationCenter.default.publisher(for: opening).sink { [model, windows] _ in
                for window in NSApplication.shared.windows { window.preventsApplicationTerminationWhenModal = false }   // or an open question would refuse Quit
                model.refresh(again: false)
                windows.login.refresh()
            }.store(in: &observers)
        }
        // The menu tells the time of what was fenced today, and the date of everything older.
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: DispatchQueue.main).sink { [model] _ in model.objectWillChange.send() }.store(in: &observers)
        model.rescan()
        // At login nobody has asked for a window. macOS may open the app twice then, once more for the windows of the last time.
        if isStartedAtLogin() { quietUntil = Date() + 5 } else if windows.main == nil { windows.show(.main) }
    }

    /// From the Quick Action of Finder, or dropped on the app. The window shows what would happen, and nothing happens yet.
    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        if paths.isEmpty { return }
        Task { await windows.open(paths) }
        NotificationCenter.default.post(name: .folderFromFinder, object: nil)
    }

    /// Opened again while it is running. Without a window, that would look as if it were broken.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Date() >= quietUntil { windows.show(.main) }
        return false
    }

    /// When the user logs out, macOS may not wait: this app has no icon in the Dock. See `Model.putBack`.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.changes == 0 { return .terminateNow }
        model.whenDone = { [self] in
            let isFine = model.outcome?.title != Model.trouble   // that is said only once, and somebody has to read it
            reply(isFine)
            if !isFine { windows.show(.main) }
        }
        return .terminateLater
    }
    var reply: (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
