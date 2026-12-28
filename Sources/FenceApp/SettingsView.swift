import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var login: LoginItem
    @ObservedObject var terminal: TerminalTool
    var openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var copy: (String) -> Void = { NSPasteboard.general.clearContents(); NSPasteboard.general.setString($0, forType: .string) }
    /// The screen has no more for the page below the title bar.
    var room = NSScreen.main.map { $0.visibleFrame.height - 32 }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { login.isOn }, set: login.set)) { Text("Open at login"); Text(login.text) }
                if login.needsSystemSettings { Button("Open Login Items", action: login.openSettings) }
            }
            Section("Finder") {
                Text("Right-click a folder and choose Quick Actions > Keep Out of iCloud. macOS shows this only after you turn it on, here or with Quick Actions > Customize.")
                    .foregroundStyle(.secondary)
                // The page that Finder itself opens with Quick Actions > Customize.
                Button("Open Finder Extensions") {
                    openSettings(URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.finder-quick-actions")!)
                }
            }
            if terminal.isThere {
                Section("Terminal") {
                    Toggle(isOn: Binding(get: { terminal.tool == .on }, set: terminal.setTool)) { Text("Command line tool"); Text(terminal.toolText) }
                        .disabled(terminal.tool == .foreign)
                    Toggle(isOn: Binding(get: { terminal.completion == .on }, set: terminal.setCompletion)) { Text("Configure shell completions"); Text(terminal.completionText) }
                        .disabled(!terminal.canComplete)
                    if let failure = terminal.failure { Text("macOS refused: \(failure)") }
                    if let hint = terminal.hint {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(hint)
                            Text(verbatim: terminal.command).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            Button("Copy") { copy(terminal.command) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        // As high as what is in it, also when more comes while the window is open: that would lie below its edge. On a small screen it scrolls.
        .frame(minWidth: 460, idealWidth: 500, minHeight: min(480, room ?? 480), maxHeight: room).fixedSize(horizontal: false, vertical: true)
        // The user may come back from System Settings or from the Terminal.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login.refresh(); terminal.refresh() }
        .onChange(of: login.text) { announce($0) }
        .onChange(of: terminal.failure) { if let failure = $0 { announce(failure) } }
        .onChange(of: terminal.hint) { if let hint = $0 { announce(hint) } }
    }
}
