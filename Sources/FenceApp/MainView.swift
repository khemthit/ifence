import FenceCore
import SwiftUI

/// The window "iFence": the page of a folder, and from the second folder on a column with all of them. Without any, it says what it is about.
struct MainView: View {
    @ObservedObject var model: Model
    @ObservedObject var desk: Desk
    @ObservedObject var login: LoginItem
    let close: () -> Void
    /// Shows the panel of macOS, for a folder to add, or for something in the folder that is given. Empty when the user chose nothing.
    let choose: (String?) async -> [String]
    var reveal: (String) -> Void = showInFinder
    var openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ViewState private var isDropping = false

    var body: some View {
        let hasColumn = desk.paths.count > 1
        HStack(spacing: 0) {
            if hasColumn {
                column.frame(width: 210)
                Divider().ignoresSafeArea()
            }
            Group {
                if let path = desk.selection {
                    let plan = desk.page(of: path)
                    FolderPage(plan: plan, login: login, desk: desk, close: close, choose: choose, reveal: reveal, openSettings: openSettings).id(ObjectIdentifier(plan))
                } else {
                    Welcome(add: add)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: hasColumn ? 771 : 560, idealWidth: hasColumn ? 771 : 560, minHeight: 520, idealHeight: 660)
        .overlay { if isDropping { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { urls, _ in desk.drop(urls) } isTargeted: { isDropping = $0 }
        .background {
            // Each one has a view of its own, because an alert that is open does not change its words.
            if let (title, words) = model.outcome {
                Color.clear.alert(title, isPresented: Binding(get: { true }, set: { _ in if model.outcome?.title == title { model.outcome = nil } })) {} message: { Text(words) }.id(title)
            }
        }
    }

    private func add() { Task { await desk.open(await choose(nil)) } }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: Binding(get: { desk.selection }, set: { if let path = $0 { desk.selection = path } })) {
                ForEach(desk.paths, id: \.self) { path in SideRow(plan: desk.page(of: path), name: folderName(path, among: desk.paths)).listRowSeparator(.hidden) }
            }
            .listStyle(.inset).scrollContentBackground(.hidden)
            PlainButton(title: "Add Folder…", sign: "folder.badge.plus", action: add).padding(.horizontal, 16).padding(.vertical, 12)
        }
        .background(Color.primary.opacity(0.04).ignoresSafeArea())
    }
}

/// A folder in the column.
private struct SideRow: View {
    @ObservedObject var plan: Plan
    let name: String

    var body: some View {
        let (sign, words) = state
        HStack(spacing: 8) {
            FolderIcon(size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    if let sign { StatusSign(sign: sign).imageScale(.small) }
                    Text(words).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.subheadline)
            }
        }
        .padding(.vertical, 3).accessibilityElement(children: .combine).help(shownPath(plan.folder ?? ""))
    }

    private var state: (Plan.Status.Sign?, String) {
        guard plan.isReview || plan.done != nil, let folder = plan.watched else { return (nil, "Not added yet") }
        if folder.needsAttention { return (.warns, folder.trouble) }
        if plan.isAsking { return (nil, "Waits for your answer") }
        return (plan.isPaused ? .paused : nil, !folder.isKnown ? "Looking…" : folder.items.isEmpty ? "Nothing yet" : sizeText(folder.items.size) + " out of iCloud")
    }
}

/// The first thing that anybody sees of the app.
private struct Welcome: View {
    let add: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            AppSign()
            Text("Not everything needs iCloud").font(.largeTitle.bold()).padding(.top, 10).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                row("doc.on.doc", "Your own files", "Code, documents, pictures", "keep syncing", "icloud")
                Divider().padding(.horizontal, 14)
                row("shippingbox", "Files made by tools", "node_modules, .venv and the like", "stay on this Mac", "laptopcomputer")
            }
            .background(Ground()).frame(width: 430).padding(.top, 22)
            Text("They take a lot of space, and tools can make them again at any time.\nNothing changes before you have seen what iFence finds.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 16)
            Button(action: add) { Text("Choose Folder…").frame(width: 180) }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).padding(.top, 26)
            Text("The folder with your projects, or all of iCloud Drive").font(.callout).foregroundStyle(.secondary).padding(.top, 8)
            Spacer(minLength: 0)
        }
        .padding(.bottom, 28)
    }

    private func row(_ sign: String, _ what: String, _ words: String, _ fate: String, _ place: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: sign).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(what)
                Text(words).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Text(fate).foregroundStyle(.secondary)
            Image(systemName: place).foregroundStyle(Color.accentColor).frame(width: 26)
        }
        .font(.system(size: 14)).padding(.horizontal, 14).padding(.vertical, 9).accessibilityElement(children: .combine)
    }
}

/// Right after the button, for a new folder, and whenever something could not be changed.
struct DonePage: View {
    @ObservedObject var plan: Plan
    @ObservedObject var login: LoginItem
    /// Leads to another new folder that still waits for its button, by its name.
    let next: (name: String, show: () -> Void)?
    let close: () -> Void
    let goOn: () -> Void

    var body: some View {
        let done = plan.done ?? [], failures = plan.failures, title = plan.outcome
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            AppSign(sign: failures.isEmpty && (!done.isEmpty || plan.stuck.isEmpty) ? .good : .warns)
            Text(title).font(.largeTitle.bold()).multilineTextAlignment(.center).padding(.top, 10).accessibilityAddTraits(.isHeader)
            if failures.isEmpty {
                Text(plan.whereabouts).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                if !done.isEmpty, let left = plan.stuckWords { Text(left).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 10) }
                MenuBarPiece(state: plan.model.state).padding(.top, 24)
                if !plan.isPaused || !done.isEmpty {   // the summary says it already
                    Text(plan.isPaused ? Plan.paused : "iFence keeps working in the menu bar, also without this window.\nIt sends a notification only when it needs you.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                }
                if !plan.isPaused, plan.hasToRun, next == nil { opening.padding(.top, 24) }
                if !done.isEmpty, plan.hasToRun, next == nil {
                    Text("Do you use another Mac too? Install iFence there as well,\nor that Mac puts such files into iCloud again.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
                }
            } else {
                Text(plan.summary).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                ScrollView { Card { ForEach(failures) { Line(path: $0.path, name: $0.name, words: $0.reason.text).padding(.horizontal, 12).padding(.vertical, 4) } } }.padding(.top, 18)
            }
            if let next { Text("“\(next.name)” comes next. Nothing in it has changed yet.").padding(.top, 20) }
            HStack(spacing: 10) {
                Button { plan.isReview ? { Task { await plan.goOn() } }() : goOn() } label: { Text("Show List").frame(width: 110) }
                let done = Button { goOn(); (next?.show ?? close)() } label: { Text(next == nil ? "Done" : "Next Folder").frame(width: 110) }
                // There is one blue button at most, and it is the next step.
                if asksForLogin { done } else { done.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            }
            .controlSize(.large).padding(.top, 26)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24).padding(.bottom, 24)
        .onAppear { announce(failures.isEmpty ? title : title + ". " + plan.summary) }
    }

    /// Not while another folder waits: that one comes first.
    private var asksForLogin: Bool { next == nil && plan.failures.isEmpty && !plan.isPaused && plan.hasToRun && (!login.isOn || login.needsSystemSettings) }

    /// Nobody agrees to this without reading it, so it is a question of its own.
    private var opening: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(login.isOn ? "iFence opens when you log in" : "Open iFence when you log in?")
                Text(login.needsSystemSettings ? login.text : login.isOn ? "New items stay out of iCloud after a restart too." : "Otherwise, new items go to iCloud after a restart.").font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if asksForLogin { LoginButton(login: login).buttonStyle(.borderedProminent) } else { StatusSign(sign: .good) }
        }
        .padding(12).background(Ground()).frame(width: 430)
    }
}
