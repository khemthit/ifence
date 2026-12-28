import FenceCore
import SwiftUI

/// The rounded ground below a list.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        // Lazy, because there can be thousands of lines.
        LazyVStack(alignment: .leading, spacing: 0) { content }.padding(.vertical, 5).background(Ground())
    }
}

struct Ground: View {
    var body: some View { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)) }
}

/// One of several ways to go on. All of the row can be clicked.
struct Way: View {
    let sign: String
    let title: String
    let words: String
    /// It is done with the click, and leads to nothing else.
    var isLast = false
    let action: () -> Void
    @ViewState private var isNear = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: sign).font(.system(size: 19)).foregroundStyle(Color.accentColor).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(words).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if !isLast { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(isNear ? 0.06 : 0)).padding(.horizontal, 5))
        }
        .buttonStyle(.plain).onHover { isNear = $0 }
    }
}

/// Words that can be clicked. In grey, as macOS draws them, they would look like all other small words here.
struct PlainButton: View {
    let title: String
    let sign: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label { Text(title).foregroundColor(.primary) } icon: { Image(systemName: sign).foregroundColor(.accentColor) }.frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }
}

/// The way to Finder. Beside most lines it shows only when the pointer or the keyboard is there, so that a long list stays calm.
struct FinderButton: View {
    let name: String
    let isNear: Bool
    let reveal: () -> Void
    @FocusState private var hasFocus: Bool

    var body: some View {
        Button(action: reveal) { Image(systemName: "magnifyingglass").frame(width: 24, height: 20, alignment: .trailing).contentShape(Rectangle()) }
            .buttonStyle(.borderless).foregroundStyle(isNear || hasFocus ? Color.secondary : .clear)   // without opacity 0, which hides it from a screen reader too
            .focused($hasFocus).help("Show in Finder").accessibilityLabel("Show \(name) in Finder")
    }
}

struct FolderIcon: View {
    let size: CGFloat

    var body: some View { Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable().frame(width: size, height: size).accessibilityHidden(true) }
}

/// The app icon, and what has become of the matter.
struct AppSign: View {
    var sign: Plan.Status.Sign?

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
            .overlay(alignment: .bottomTrailing) { if let sign { StatusSign(sign: sign).font(.system(size: 27, weight: .semibold)).offset(x: 5, y: 2) } }
            .accessibilityHidden(true)
    }
}

/// The three shapes tell it without their colors.
struct StatusSign: View {
    let sign: Plan.Status.Sign

    var body: some View {
        switch sign {
        case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green).accessibilityLabel("All is well")
        case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.white, .gray).accessibilityLabel("Paused")
        case .warns: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.white, .orange).accessibilityLabel("Needs attention")
        }
    }
}

/// Where to find the app from now on: a piece of the menu bar.
struct MenuBarPiece: View {
    let state: Model.State

    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: MenuBarIcon.image(state)).frame(width: 34, height: 24).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.35)))
            Image(systemName: "battery.100")
            Image(systemName: "wifi")
            Image(systemName: "magnifyingglass")
            Image(systemName: "switch.2")
        }
        .font(.system(size: 13)).padding(.leading, 6).padding(.trailing, 14).frame(height: 32).background(Ground())
        .accessibilityHidden(true)
    }
}

/// Tells a screen reader what has changed without a click on it.
@MainActor var announce: (_ words: String) -> Void = { words in
    guard let window = NSApp.keyWindow else { return }
    NSAccessibility.post(element: window, notification: .announcementRequested,
                         userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}

/// Turns it on, or leads to where macOS waits for the user.
struct LoginButton: View {
    @ObservedObject var login: LoginItem

    var body: some View {
        if login.needsSystemSettings { Button("Open Login Items", action: login.openSettings) } else { Button("Open at Login") { login.set(true) } }
    }
}
