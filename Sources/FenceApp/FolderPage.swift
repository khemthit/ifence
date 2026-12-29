import FenceCore
import SwiftUI

/// The page of a folder, on its first day and on every other one: how it stands, what stays out of iCloud, and what can be done
/// about it. A tick means the same everywhere: out of iCloud, on this Mac only.
struct FolderPage: View {
    @ObservedObject var plan: Plan
    @ObservedObject var login: LoginItem
    let desk: Desk
    let close: () -> Void
    /// See `MainView`.
    let choose: (String?) async -> [String]
    let reveal: (String) -> Void
    let openSettings: (URL) -> Void
    /// Above 0 while the buttons wait: nobody can have read yet what has just come up, and a click may be on its way.
    @ViewState private var waits = 0
    /// The question about a changed tick is open.
    @ViewState private var isAsked = false
    /// Lines that show all of their items.
    @ViewState private var opened: Set<[String]> = []
    /// Other lines have just come up below the pointer, and it may be a double click.
    @ViewState private var isUnfolding = false
    /// The line below the pointer.
    @ViewState private var near: [String]?
    @ViewState private var isTyping = false
    @ViewState private var typed = ""
    @FocusState private var isInField: Bool
    @ViewState private var isRemoving = false

    var body: some View {
        Group {
            if plan.done != nil {
                DonePage(plan: plan, login: login, next: desk.waiting.map { path in (folderName(path, among: desk.paths), { desk.selection = path }) }, close: close) { desk.close(path) }
            } else {
                VStack(spacing: 0) {
                    header.padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 14)
                    VStack(spacing: 0) { content }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)   // also when there is nothing in it
                    if plan.canChange, !plan.foundNothing { something }
                    if hasDecision { bar } else if plan.scan != nil || desk.paths.count == 1 { footer }
                }
            }
        }
        .sheet(isPresented: Binding(get: { isAsked }, set: { if !$0 { cancel() } })) {
            Question(plan: plan, isReady: waits == 0, cancel: cancel) { Task { await desk.confirm(plan) } }
        }
        .task {
            pause()
            if let words = plan.message ?? plan.result { announce(words) }   // they were there before the page was
            if plan.seen != nil { await plan.follow() } else { await plan.catchUp() }
            ask(isAnswerable)   // Finder has brought something for this folder
        }
        // New items come in bursts. One look after the last of them is enough, and none below an open question, whose button would wait for it.
        .task(id: plan.watched?.items.map(\.path)) {
            guard (try? await Task.sleep(nanoseconds: 500_000_000)) != nil, plan.seen != nil, !plan.isAsking else { return }
            await plan.follow()
        }
        .onChange(of: isAnswerable, perform: ask)
        .onChange(of: plan.isAsking) { if !$0 { isAsked = false } }
        .onChange(of: plan.ticks) { _ in Task { await plan.catchUp() } }
        .onChange(of: plan.leaving.map(\.path)) { _ in pause() }
        .onChange(of: plan.standing) { _ in follow() }
        // The user was somewhere else, for example in System Settings or at an editor.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in follow() }
        .onReceive(NotificationCenter.default.publisher(for: .folderFromFinder)) { _ in pause() }
        // A screen reader says nothing by itself about what changes elsewhere on the page.
        .onChange(of: plan.status.title) { if !plan.isCalm || plan.status.sign == .warns { announce($0) } }   // else it is only the name
        .onChange(of: plan.message) { if let message = $0 { announce(message) } }
        .onChange(of: plan.result) { if let result = $0 { announce(result) } }
        .onChange(of: login.text) { announce($0) }
    }

    /// Not before it is known what the tick would do. Until then, the question would change while somebody reads it.
    private var isAnswerable: Bool { plan.isAsking && plan.isUpToDate }

    private func ask(_ isAnswerable: Bool) {
        guard isAnswerable, !isAsked else { return }
        isAsked = true
        pause()
    }

    private func cancel() {
        isAsked = false
        if plan.isAsking { Task { await plan.reset() } }
    }

    private func follow() { Task { await plan.follow() } }

    private func pause() {
        waits += 1
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            waits -= 1
        }
    }

    /// The plan has none when the folder was not found.
    private var path: String { plan.folder ?? desk.selection ?? "" }

    /// The page has a button of its own, and the ticks wait for it.
    private var hasDecision: Bool { !plan.isReview || plan.scan != nil && !plan.isCalm }

    /// The button of the page can be used.
    private var isReady: Bool { plan.canConfirm && waits == 0 && !hasTyped }

    // MARK: Header

    private var header: some View {
        let status = plan.status
        return HStack(alignment: .top, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                FolderIcon(size: 46).overlay(alignment: .bottomTrailing) { if let sign = status.sign { StatusSign(sign: sign).font(.system(size: 17, weight: .semibold)).offset(x: 4, y: 1) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.title).font(.title2.bold()).lineLimit(2).truncationMode(.middle).help(shownPath(path)).accessibilityAddTraits(.isHeader)
                    (Text(status.number) + Text(status.words).foregroundColor(.secondary)).fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 46)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if plan.isReview, plan.watched?.problem != .gone {   // what can be done then stands below
                if plan.isPaused { Button("Resume") { plan.model.setPaused(false) } }
                Menu {
                    Button("Show in Finder") { reveal(path) }
                    Divider()
                    Button("Remove from iFence…") { isRemoving = true }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(height: 24).accessibilityLabel("More")
                .modifier(Removal(plan: plan, isAsked: $isRemoving))
            }
        }
    }

    // MARK: Middle

    @ViewBuilder private var content: some View {
        if plan.standing?.problem == .gone {
            moved
        } else if let reason = plan.failure {
            AccessSteps(name: plan.name, isOnlyInICloud: reason == .notDownloaded, tryAgain: {
                plan.model.rescan()
                Task { await plan.look() }
            }, openSettings: openSettings).padding(.horizontal, 20)
        } else if plan.foundNothing {
            nothing
            unseen.padding(.horizontal, 20).padding(.top, 14)
        } else if plan.scan != nil {
            ScrollView { lists.padding(.horizontal, 20).padding(.bottom, 16) }.disabled(plan.isApplying).allowsHitTesting(!isUnfolding)
        } else if plan.isBusy {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Looking")
        }
    }

    private var moved: some View {
        VStack(spacing: 0) {
            if let place = plan.watched?.newPlace {
                Way(sign: "arrow.right.circle", title: plan.newName.map { "Go on with “\($0)”" } ?? "Go on in its new place", words: shownPath(place)) { Task { await desk.open([place], insteadOf: path) } }
                Divider().padding(.horizontal, 12)
            }
            Way(sign: "folder", title: plan.watched?.newPlace == nil ? "Show iFence where it is" : "Choose another place", words: "Then everything goes on as before.") {
                Task { await desk.open(await choose(nil), insteadOf: path) }
            }
            Divider().padding(.horizontal, 12)
            Way(sign: "minus.circle", title: "Remove it from iFence", words: "No file changes. What is out of iCloud stays out.", isLast: true) { plan.model.stopWatching(path) }
        }
        .padding(.vertical, 5).background(Ground()).padding(.horizontal, 20)
    }

    /// All answers stand together, and none is recommended.
    private var nothing: some View {
        VStack(spacing: 0) {
            Way(sign: "folder", title: "Something in it should stay out of iCloud", words: "Show iFence which folder or file it is.") { chooseInside() }
            Divider().padding(.horizontal, 12)
            if let around = plan.around {
                Way(sign: "laptopcomputer", title: "All of it should stay out of iCloud", words: "This Mac then has the only copy." + (around.isFree ? " The rest of “\(folderName(around.path))” stays as it is." : "")) {
                    Task { await desk.open([path], as: .keepOut) }
                }
                Divider().padding(.horizontal, 12)
            }
            Way(sign: "clock", title: "Add it for later", words: plan.model.isPaused ? Plan.paused : "When node_modules or the like turns up, it stays on this Mac only, as long as iFence is open.", isLast: true) {
                Task { await desk.confirm(plan) }
            }
            .disabled(!isReady)
        }
        .padding(.vertical, 5).background(Ground()).padding(.horizontal, 20)
    }

    private func chooseInside() {
        Task {
            let chosen = await choose(path)
            if !chosen.isEmpty { plan.keepOut(chosen) }
        }
    }

    // MARK: List

    private var lists: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Whoever has not changed the list has to see at once what is new in it, and all that the button is about. None of this
            // depends on a tick, because lines that move would be hit by the second click of a double click.
            let news = (plan.rows + plan.exceptions).filter { $0.news != nil }, urgent = hasDecision ? plan.lists.filter(isUrgent) : []
            let old = plan.rows.filter { $0.news == nil && !$0.isOffer }, here = old.filter { !$0.entry.items.isEmpty }, later = old.filter(\.entry.items.isEmpty)
            // Whoever has chosen something is asked about that, and about nothing else.
            let exceptions = plan.exceptions.filter { $0.news == nil }, offers = plan.whole != nil ? [] : plan.rows.filter { $0.news == nil && $0.isOffer }
            if !news.isEmpty { part("What has changed") { lines(news) } }
            if let renamed = plan.isReview ? plan.watched?.renamed : nil, !renamed.isEmpty {
                part("Renamed by iCloud", "Wait until iCloud has finished syncing, or it can happen again. Then look in Finder at the folders with this name, with and without a number. Keep the one with your files, delete the others, and give it its old name.") {
                    ForEach(renamed) { one in
                        HStack(spacing: 8) {
                            Line(path: one.path, name: one.name, words: "before: " + folderName(one.formerPath))
                            FinderButton(name: one.name, isNear: true) { reveal(one.path) }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 4)
                    }
                }
            }
            ForEach(plan.gone) { list in
                part("From the list in “\(list.name)”") {
                    ForEach(list.entries) { entry($0, badge: "Taken off") }
                    refusal("put the file .icloudignore in “\(list.name)” back.", at: path + "/" + list.name)
                }
            }
            ForEach(urgent, content: further)
            if hasDecision { above }
            if !here.isEmpty {
                let isAlone = urgent.isEmpty && plan.above.isEmpty
                part(!plan.isReview ? isAlone ? nil : "From the list in “\(plan.name)”" : plan.isCalm ? "Only on this Mac" : news.isEmpty ? "Keep out of iCloud" : "The rest of the list") { lines(here) }
            }
            let left = plan.leftAlone.filter { $0.reason != .ignoredByOther }, others = plan.leftAlone.filter { $0.reason == .ignoredByOther }
            if !left.isEmpty {
                part("Still in iCloud", left.contains { $0.reason == .notDownloaded } ? "What is not completely on this Mac cannot leave iCloud. Choose Download Now in Finder first." : nil) { alone(left, of: ["left"]) }
            }
            Alternative(plan: plan)
            if !later.isEmpty { part("When it turns up later") { lines(later) } }
            unseen
            if !exceptions.isEmpty { part("Exceptions") { lines(exceptions) } }
            ForEach(plan.lists.filter { file in !urgent.contains { $0.id == file.id } }, content: further)
            if !plan.unlisted.isEmpty {
                part(plan.scan?.readsAllRules == true ? "Not on the list any more" : "Out of iCloud", plan.canChange ? "Still out of iCloud. Take a tick away to put something back." : nil) {
                    items(plan.unlisted, of: ["unlisted"], isOn: true)
                }
            }
            if !hasDecision { above }
            if !others.isEmpty { part("Left alone") { alone(others, of: ["others"]) } }
            if !offers.isEmpty { part("Could stay out too") { lines(offers) } }
        }
    }

    @ViewBuilder private var unseen: some View {
        if let words = plan.unseenWords { Text(words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 12) }
    }

    /// With the way to Finder, because only there the user can do something about them.
    @ViewBuilder private func alone(_ all: [Skipped], of id: [String]) -> some View {
        let isOpen = all.count <= 6 || opened.contains(id)
        ForEach(isOpen ? all : Array(all.prefix(5))) { left in
            HStack(spacing: 8) {
                Line(path: left.path, name: left.name, words: left.reason.text)
                FinderButton(name: left.name, isNear: true) { reveal(left.path) }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
        }
        if !isOpen { more(all.count, of: id) }
    }

    /// The button of the page is about something on this list, and nobody would look for it at the end of the page.
    private func isUrgent(_ file: RuleFile) -> Bool { plan.news(in: file) != Plan.News() || !plan.entries(of: file).flatMap(\.items).allSatisfy(plan.isOut) }

    @ViewBuilder private var above: some View {
        if !plan.above.isEmpty {
            part("On a list further up", (plan.above.count == 1 ? "It leaves" : "They leave") + " iCloud as well if somebody watches that folder.") { items(plan.above, of: ["above"], isOn: true) }
        }
    }

    private func part<Content: View>(_ title: String?, _ words: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    if let words { Text(words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(.leading, 12)
            }
            Card(content: content)
        }
    }

    @ViewBuilder private func lines(_ rows: [Plan.Row]) -> some View {
        ForEach(rows) { row in
            line(row, isFirst: row.id == rows.first?.id)
            if !isItself(row) { items(row.entry.items, of: row.id, isOn: row.isOn) }
        }
    }

    /// A line for one thing only needs no second one for that thing.
    private func isItself(_ row: Plan.Row) -> Bool { row.entry.isException || row.entry.items.count == 1 && row.entry.items[0].name == row.entry.title && plan.isOn(row.entry.items[0]) }

    private func line(_ row: Plan.Row, isFirst: Bool) -> some View {
        let isException = row.entry.isException, all = row.entry.items, only = isItself(row) && !isException ? all[0] : nil
        return VStack(alignment: .leading, spacing: 0) {
            if !isFirst { Divider().padding(.horizontal, 12).padding(.vertical, 4) }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // An exception on the list means: in iCloud. So its tick is the other way round.
                Toggle(isOn: Binding(get: { row.isOn != isException }, set: { plan.set(row, isOn: $0 != isException) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: row.entry.title).fixedSize(horizontal: false, vertical: true)   // all of it, however long: the user says yes to it
                            if let news = row.news { Badge(words: news == .added ? "New" : "Taken off") }
                        }
                        Text(verbatim: plan.words(for: row)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .toggleStyle(.checkbox).disabled(!plan.canChange).help(row.entry.rules.map(RuleFile.visible).joined(separator: "  "))
                if let only {
                    FinderButton(name: only.name, isNear: near == row.id) { reveal(only.path) }
                    fate(of: only, isOn: row.isOn)
                }
                if !isException { Text(plan.amount(of: row)).monospacedDigit().foregroundStyle(all.isEmpty || !row.isOn ? .secondary : .primary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(ground(isWaiting: only.map { isWaiting($0, isOn: row.isOn) } ?? false))
            .contentShape(Rectangle()).onHover { near = $0 ? row.id : near == row.id ? nil : near }
        }
        .contextMenu { if let only { Button("Show in Finder") { reveal(only.path) } } }
    }

    /// The items below a line. Many are folded.
    @ViewBuilder private func items(_ items: [Item], of id: [String], isOn: Bool) -> some View {
        let isOpen = items.count <= 6 || opened.contains(id)
        ForEach(isOpen ? items : Array(items.prefix(5)), id: \.path) { item in
            let stays = isOn && plan.isOn(item)
            ItemLine(name: item.name, size: sizeText(item.size), reveal: { reveal(item.path) }, fate: fate(of: item, isOn: stays),
                     isOn: Binding(get: { stays }, set: { plan.set(item, isOn: $0) }), canSet: isOn && plan.canChange && plan.canSet(item))
                .background(ground(isWaiting: isWaiting(item, isOn: stays))).help(plan.help(for: item))
        }
        if !isOpen { more(items.count, of: id) }
    }

    private func more(_ number: Int, of id: [String]) -> some View {
        Button("Show All " + String(number)) {
            opened.insert(id)
            isUnfolding = true
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                isUnfolding = false
            }
        }
        .buttonStyle(.link).padding(.leading, 32).padding(.vertical, 4)
    }

    /// The button would change something about it.
    private func isWaiting(_ item: Item, isOn: Bool) -> Bool { plan.isReview && plan.isOut(item) != isOn }

    @ViewBuilder private func fate(of item: Item, isOn: Bool) -> some View {
        if isWaiting(item, isOn: isOn) { Text(isOn ? "leaves iCloud" : "goes back to iCloud") } else if !isOn { Text("stays in iCloud").foregroundStyle(.secondary) }
    }

    private func ground(isWaiting: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(isWaiting ? 0.13 : 0)).padding(.horizontal, 6)
    }

    /// Of a list further down. It is changed where it is, or in an editor.
    private func further(_ file: RuleFile) -> some View {
        part("From the list in “\(relativePath(file.folder, in: path))”", "It is part of that folder, and wins over the list of “\(plan.name)”.") { entries(of: file) }
    }

    @ViewBuilder private func entries(of file: RuleFile) -> some View {
        if case .unreadable(let reason) = file.state {
            Text("It cannot be read: \(reason.text). Until it can, nothing new stays out of iCloud there.").padding(.horizontal, 12).padding(.vertical, 5)
        } else {
            let news = plan.news(in: file)
            ForEach(plan.entries(of: file)) { one in
                entry(one, badge: one.rules.contains(where: news.added.contains) ? "New" : nil, amount: one.items.isEmpty ? "" : sizeText(one.items.size))
                items(one.items, of: [file.path] + one.id, isOn: true)
            }
            if !news.gone.isEmpty { Text("Taken off: " + news.gone.map(RuleFile.visible).joined(separator: ", ")).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 5) }
            if news != Plan.News() { refusal("change its file .icloudignore. Press Command-Shift-Period in Finder to see it.", at: file.path) }
        }
    }

    /// A line of a list further down. It has no tick.
    private func entry(_ entry: Entry, badge: String?, amount: String = "") -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.title).fixedSize(horizontal: false, vertical: true)
                    if let badge { Badge(words: badge) }
                }
                Text(verbatim: entry.words).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Text(amount).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 5).help(entry.rules.map(RuleFile.visible).joined(separator: "  "))
    }

    /// How to say no to what somebody else has done further down.
    private func refusal(_ words: String, at path: String) -> some View {
        HStack(spacing: 12) {
            Text("If you do not want this, " + words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Show in Finder") { reveal(path) }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
    }

    /// Always in sight, however long the list is. For whoever knows the name, it turns into a field in the same place.
    private var something: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 18) {
                PlainButton(title: "Keep Something Else Out…", sign: "plus") { chooseInside() }
                if isTyping {
                    HStack(spacing: 8) {
                        TextField("Name, such as build or *.log", text: $typed).textFieldStyle(.roundedBorder).focused($isInField).onSubmit(add)
                            .autocorrectionDisabled()   // macOS would make "diet" of "dist"
                            .onExitCommand(perform: stopTyping).onAppear { DispatchQueue.main.async { isInField = true } }
                        Button("Add", action: add).disabled(plan.rules(in: typed).isEmpty)
                    }
                } else {
                    PlainButton(title: "Type a Name…", sign: "character.cursor.ibeam") { isTyping = true }.help("For everything with a certain name, also when there is none yet")
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 24).padding(.horizontal, 20).padding(.vertical, 8).disabled(plan.isApplying)
        }
    }

    private func stopTyping() { (isTyping, typed) = (false, "") }

    private func add() {
        let rules = plan.rules(in: typed)
        guard !rules.isEmpty else { return }
        plan.add(rules)
        stopTyping()
    }

    // MARK: Below the list

    private var hasTyped: Bool { isTyping && !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Messages stand here, so that no line above moves.
    @ViewBuilder private var note: some View {
        if let message = plan.message, plan.scan != nil, !isAsked {
            Label { Text(message).fixedSize(horizontal: false, vertical: true) } icon: { StatusSign(sign: .warns) }
        } else if let result = plan.result {
            Label { Text(result).fixedSize(horizontal: false, vertical: true) } icon: { StatusSign(sign: .good) }
        }
    }

    /// Says what the button of the page does.
    private var bar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                note
                if hasTyped { Text("Add “\(typed.trimmingCharacters(in: .whitespacesAndNewlines))” first, or clear the field.") } else if plan.scan != nil { Consequence(plan: plan) }
                buttons
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 16)
        }
    }

    private var buttons: some View {
        // Where this folder cannot be added at all, another one is the only way to go on.
        let isRefused = plan.isRefused, other = Button("Choose Another Folder…") { Task {
            let chosen = await choose(nil)
            if !chosen.isEmpty { await desk.replace(path, with: chosen) }
        } }
        return HStack(spacing: 10) {
            if !plan.isReview, !isRefused, plan.whole == nil { other }
            Spacer(minLength: 0)
            if plan.isBusy { ProgressView().controlSize(.small).accessibilityLabel("Working") }
            if isRefused, plan.whole != nil {   // there is nothing to cancel, and nobody wanted to add a folder
                Button("OK") { desk.close(path) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            } else if !plan.isReview || plan.hasChanges {
                Button("Cancel") { if plan.isReview { Task { await plan.reset() } } else { desk.close(path) } }.keyboardShortcut(.cancelAction)
            }
            if isRefused, plan.whole == nil {
                other.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            } else if plan.scan?.original?.isReadable == false || plan.isOnlyInformation, let list = plan.scan?.ruleFiles.first(where: { !$0.isReadable }) {
                Button("Show in Finder") { reveal(list.path) }
            } else if plan.scan != nil, !plan.foundNothing, !plan.isOnlyInformation {
                if plan.canUndoNews {
                    Button("Undo the Changes") { Task { await desk.undo(plan) } }.disabled(plan.isBusy || waits > 0 || hasTyped).help("The lines marked New go, and those marked Taken off come back.")
                }
                // Not the default button: Return should not remove anything by accident. What the user has not asked for is not even recommended,
                // and neither is one of two answers.
                let button = Button(plan.action) { Task { await desk.confirm(plan) } }.disabled(!isReady)
                if plan.isReview && !plan.lacksList || plan.isUnclear { button } else { button.buttonStyle(.borderedProminent) }
            }
        }
        .controlSize(.large).disabled(plan.isApplying)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                note
                if plan.scan != nil, !plan.isPaused, plan.hasToRun, !login.isOn || login.needsSystemSettings {
                    HStack(spacing: 12) {
                        Text(login.needsSystemSettings ? login.text : "After a restart, new items go to iCloud until you open iFence.").fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        LoginButton(login: login)
                    }
                }
                HStack {
                    if desk.paths.count == 1 { PlainButton(title: "Add Folder…", sign: "folder.badge.plus") { Task { await desk.open(await choose(nil)) } } }
                    Spacer(minLength: 0)
                    if plan.scan != nil { Text("Take a tick away to put something back in iCloud.").font(.callout).foregroundStyle(.secondary) }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
    }
}

/// Without the color, because only what can be clicked has it here.
struct Badge: View {
    let words: String

    var body: some View { Text(words).font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Color.primary.opacity(0.1))) }
}

/// One item with its tick.
private struct ItemLine<Fate: View>: View {
    let name: String
    let size: String
    let reveal: () -> Void
    let fate: Fate
    @Binding var isOn: Bool
    let canSet: Bool
    @ViewState private var isNear = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $isOn) { Text(verbatim: name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                .toggleStyle(.checkbox).disabled(!canSet)
            FinderButton(name: name, isNear: isNear, reveal: reveal)
            fate
            Text(size).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.leading, 32).padding(.trailing, 12).padding(.vertical, 4).contentShape(Rectangle())
        .onHover { isNear = $0 }
        .contextMenu { Button("Show in Finder", action: reveal) }
    }
}

/// How to let the app read a folder.
struct AccessSteps: View {
    let name: String
    let isOnlyInICloud: Bool
    let tryAgain: () -> Void
    let openSettings: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card {
                ForEach(Array(steps.enumerated()), id: \.offset) { number, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(number + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 14)
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                }
            }
            if !isOnlyInICloud {
                Text("If that changes nothing, look at the folder itself: in Finder, choose File > Get Info and check Sharing & Permissions.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12)
            }
            HStack(spacing: 10) {
                if !isOnlyInICloud {
                    Button("Open Files & Folders") { open("Privacy_FilesAndFolders") }
                    Button("Open Full Disk Access") { open("Privacy_AllFiles") }
                }
                Spacer()
                Button("Try Again", action: tryAgain)
            }
        }
    }

    private var steps: [String] {
        isOnlyInICloud ? ["In Finder, Control-click “\(name)” and choose Download Now.", "Come back here."]
            : ["Open System Settings > Privacy & Security > Files & Folders.", "Find iFence and turn on the place where the folder is, such as iCloud Drive.",
               "If iFence is not there, add it under Full Disk Access instead.", "Come back here. If macOS wants to quit iFence first, let it, and open it again."]
    }

    private func open(_ page: String) { openSettings(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?" + page)!) }
}
