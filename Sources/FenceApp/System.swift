import AppKit
import ServiceManagement
import UserNotifications

/// Shows notices as notifications of macOS. A click opens the window where the user can act.
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var open: (String) -> Void = { _ in }

    /// Started without its bundle, as `swift run` does, the app would crash on the first use.
    private lazy var center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()

    /// macOS asks the user only the first time. Without permission, the icon and the menu still tell everything.
    func ask() { center?.requestAuthorization(options: [.alert]) { _, _ in } }

    func send(_ notice: Notice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.userInfo = ["folder": notice.folder]
        center?.add(UNNotificationRequest(identifier: notice.title + notice.folder, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let folder = response.notification.request.content.userInfo["folder"] as? String else { return }
        await MainActor.run { open(folder) }
    }
}

/// Opening at login, as macOS sees it. Nothing about it is stored here, because the user can change it in System Settings.
@MainActor final class LoginItem: ObservableObject {
    struct Service {
        var status: () -> SMAppService.Status = { SMAppService.mainApp.status }
        var register: () throws -> Void = { try SMAppService.mainApp.register() }
        var unregister: () throws -> Void = { try SMAppService.mainApp.unregister() }
        /// The page of System Settings where macOS waits for the user.
        var openSettings: () -> Void = { SMAppService.openSystemSettingsLoginItems() }
    }

    @Published private(set) var status: SMAppService.Status
    @Published private(set) var failure: String?
    private let service: Service

    init(_ service: Service = Service()) {
        self.service = service
        status = service.status()
    }

    /// The user asked for it. macOS may still wait for an approval.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    var needsSystemSettings: Bool { status == .requiresApproval || failure != nil }

    var text: String {
        if let failure { return "macOS refused: \(failure)\nYou can change this yourself in System Settings > General > Login Items." }
        switch status {
        case .enabled: return "On. iFence opens when you log in."
        case .requiresApproval: return "macOS waits for your approval. Turn on iFence in System Settings > General > Login Items, or it does not open when you log in."
        default: return "Off. After a restart, new items go to iCloud until you open iFence."
        }
    }

    func openSettings() { service.openSettings() }

    func refresh() {
        let now = service.status()
        if now != status { (status, failure) = (now, nil) }   // the user has done something about it by hand
    }

    func set(_ isOn: Bool) {
        var refusal: String?
        do {
            // Registering twice, or removing what is not there, counts as an error.
            if isOn, status != .enabled { try service.register() }
            if !isOn, self.isOn { try service.unregister() }
        } catch {
            refusal = error.localizedDescription
        }
        status = service.status()
        failure = self.isOn == isOn ? nil : refusal   // macOS reports waiting for approval as an error too
    }
}

/// The disk on which something lies.
func disk(of path: String) -> statfs? {
    var disk = statfs()
    return statfs(path, &disk) == 0 ? disk : nil
}

/// Where an app really lies. macOS can start a downloaded app through a hidden disk, even from Applications. That disk names its source.
func source(of app: String, disk: (String) -> statfs? = disk(of:)) -> String {
    func text(_ field: some Any) -> String { withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    guard let found = disk(app), text(found.f_fstypename) == "nullfs" else { return app }
    return text(found.f_mntfromname)
}

/// Whether the app can run where it lies. Nobody can write to a disk image, and after a restart the app would be gone from it.
func canStay(at app: String, disk: (String) -> statfs? = disk(of:)) -> Bool {
    (disk(source(of: app, disk: disk))?.f_flags ?? 0) & UInt32(MNT_RDONLY) == 0
}

/// All that the app says from a place where it cannot stay. nil when it can.
@MainActor func dragFirst(from app: String = Bundle.main.bundlePath) -> NSAlert? {
    if canStay(at: app) { return nil }
    let alert = NSAlert()
    alert.messageText = "Drag iFence to Applications first"
    alert.informativeText = "Then open it there. Opened here, it would be gone after a restart."
    alert.addButton(withTitle: "Quit")
    return alert
}
