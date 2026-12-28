import FenceCore
import SwiftUI

extension Model.State {
    var spoken: String {
        switch self {
        case .normal: return "iFence: on"
        case .paused: return "iFence: paused"
        case .attention: return "iFence: needs attention"
        }
    }
}

/// The app icon in one color, a cloud above a wall. Paused, it has a pause sign in the cloud and a faded wall. When something
/// needs attention, it has an exclamation mark in the cloud and a brick is missing.
struct MenuBarIcon: View {
    @ObservedObject var model: Model

    var body: some View { Image(nsImage: Self.image(model.state)) }

    /// The shapes of Icon/AppIcon.icon, fitted to whole pixels. The point left free at the bottom puts the wall on one line
    /// with the icons of other apps.
    static func image(_ state: Model.State) -> NSImage {
        let image = NSImage(size: NSSize(width: 17, height: 18), flipped: true) { _ in
            func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat = 0.8, in path: NSBezierPath) {
                path.appendRoundedRect(NSRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius)
            }
            let wall = NSBezierPath(), cloud = NSBezierPath()
            box(0, 10, 11, 3, in: wall); if state != .attention { box(12, 10, 5, 3, in: wall) }
            box(0, 14, 11, 3, in: wall); box(12, 14, 5, 3, in: wall)
            cloud.appendArc(withCenter: NSPoint(x: 2.5, y: 6.5), radius: 2.5, startAngle: 90, endAngle: 180)
            cloud.appendArc(withCenter: NSPoint(x: 3.5, y: 6.5), radius: 3.5, startAngle: 180, endAngle: 296)
            cloud.appendArc(withCenter: NSPoint(x: 9.75, y: 5), radius: 5, startAngle: 199, endAngle: 348.5)
            cloud.appendArc(withCenter: NSPoint(x: 14.5, y: 6.5), radius: 2.5, startAngle: 273.5, endAngle: 450)
            switch state {
            case .normal: break
            case .paused: box(7, 2.5, 2, 5, in: cloud); box(10.5, 2.5, 2, 5, in: cloud)
            case .attention: box(8.5, 1.5, 2.5, 3.5, in: cloud); box(8.5, 6, 2.5, 1.5, radius: 0.4, in: cloud)
            }
            cloud.windingRule = .evenOdd   // cuts the sign out of the cloud
            NSColor.black.setFill()
            cloud.fill()
            NSColor.black.withAlphaComponent(state == .paused ? 0.55 : 1).setFill()
            wall.fill()
            return true
        }
        image.isTemplate = true   // macOS gives it the color that suits the menu bar
        image.accessibilityDescription = state.spoken   // a label set in SwiftUI does not reach the menu bar
        return image
    }
}

/// The menu below the icon. macOS draws it like every other menu, and so with Liquid Glass where it has that.
struct PanelView: View {
    @ObservedObject var model: Model
    @ObservedObject var login: LoginItem
    let show: (Screen) -> Void
    var reveal: (String) -> Void = showInFinder

    var body: some View {
        let problems = model.folders.filter(\.needsAttention), recent = model.recent, isNew = model.folders.isEmpty
        below(isNew ? "Choose the folder with your projects" : model.itemCount == 0 ? model.nothing : count(model.itemCount, "item") + " · " + sizeText(model.size) + " out of iCloud") { words in
            Button { show(.main) } label: { Text(isNew ? "Set Up iFence…" : "Open iFence"); words }
        }
        Divider()
        // Not at the very top: they can come up just after the menu has opened, when somebody is about to click the first item.
        ForEach(problems.prefix(5)) { attention($0) }
        // Many of them would push the items at the bottom off the screen.
        if problems.count > 5 { Menu(count(problems.count - 5, "More Folder")) { ForEach(problems.dropFirst(5)) { attention($0) } } }
        if !problems.isEmpty { Divider() }
        if let newest = recent.first {
            below(shortened(shortName(newest.path)) + " · " + when(newest)) { words in
                Menu { Section("Click to show in Finder") { ForEach(recent) { line($0) } } } label: { Text("Recent"); words }
            }
        }
        if !isNew { Button("Add Folder…") { show(.addFolder) } }
        if model.isPaused {
            below("New items go to iCloud") { words in Button { model.setPaused(false) } label: { Text("Resume iFence"); words } }
        } else if !isNew {
            Button("Pause iFence") { model.setPaused(true) }
        }
        if model.isPaused || !isNew { Divider() }
        if login.needsSystemSettings {
            below("Waits for you in System Settings") { words in Button(action: login.openSettings) { Text("Open at Login…"); words } }
        } else {
            Toggle("Open at Login", isOn: Binding(get: { login.isOn }, set: login.set))
        }
        Button("Settings…") { show(.settings) }
        if isNew || model.isPaused {
            Button("Quit iFence") { NSApp.terminate(nil) }
        } else {
            below("New items then go to iCloud") { words in Button { NSApp.terminate(nil) } label: { Text("Quit iFence"); words } }
        }
    }

    private func attention(_ folder: Model.Folder) -> some View {
        // The sign is a character, because an icon would move these titles out of line with all others. U+FE0E keeps it from being a yellow emoji.
        below("\u{26A0}\u{FE0E} " + folder.trouble) { words in
            Button { show(.folder(folder.path)) } label: { Text("Check “\(shortened(folderName(folder.path, among: model.folders.map(\.path))))”…"); words }.help(shownPath(folder.path))
        }
    }

    private func line(_ item: Item) -> some View {
        below(when(item)) { words in
            Button { reveal(item.path) } label: { Text(shortened(shortName(item.path))); words }.help(shownPath(item.path))
        }
    }

    private func when(_ item: Item) -> String {
        guard let date = item.fencedAt else { return "" }
        return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.day().month())
    }

    /// A menu item with small words below its title. Before macOS 14.4 there is no such thing, so they get an item of their own.
    @ViewBuilder private func below(_ words: String, _ item: (Text?) -> some View) -> some View {
        if #available(macOS 14.4, *) { item(Text(words)) } else { item(nil); Text(words) }
    }
}
