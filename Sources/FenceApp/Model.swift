import FenceCore
import Foundation

/// A notification. Only for things the user has to do something about.
struct Notice: Equatable {
    let folder: String
    let title: String
    let body: String
}

/// Looking at the disk can take long, and macOS may ask for permission in the middle. Never on the main thread.
func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try work() }) }
    }
}

/// What the app knows. The truth is on disk; only the list of folders and the pause are stored.
@MainActor final class Model: ObservableObject {
    enum Problem: Equatable {
        /// Moved or deleted.
        case gone
        case access(Reason)
        /// Its rules went missing: the file in the folder itself, or every one in it.
        case noRules
    }

    enum State: Equatable { case normal, paused, attention }

    struct Folder: Identifiable, Equatable {
        let path: String
        /// Fenced, as found by the last look.
        var items: [Item] = []
        /// Matched but not fenced, and folders that nobody could look into.
        var skipped: [Skipped] = []
        /// Rule files that wait for the user.
        var review: [RuleFile] = []
        var problem: Problem?
        /// What iCloud has given another name.
        var renamed: [Renamed] = []
        /// Where it is now, when it was moved.
        var newPlace: String?
        /// Looked at since the launch.
        var isKnown = false

        var needsAttention: Bool { problem != nil || !review.isEmpty || !renamed.isEmpty }
        /// What is wrong with it, in very few words.
        var trouble: String {
            switch problem {
            case .gone: return newPlace == nil ? "Moved or deleted" : "Moved or renamed"
            case .access: return "Cannot be read"
            case .noRules: return "Its list is gone"
            case nil:
                if review.isEmpty { return "iCloud renamed \(renamed.count == 1 ? "a folder" : count(renamed.count, "folder"))" }
                return canReview ? "Its list was changed" : "Its list cannot be read"
            }
        }
        /// Whether approving would help. Rules that are only in iCloud cannot be shown, let alone approved.
        var canReview: Bool { review.contains { $0.state == .notApproved } }

        var id: String { path }
        var name: String { folderName(path) }
    }

    /// Changed only where there is news: at each change, macOS 26 is said to draw an open menu anew.
    @Published private(set) var folders: [Folder]
    @Published private(set) var isPaused: Bool
    /// What becomes of the items of a folder that was removed. Its page is gone, and the window may be closed before all is done.
    @Published var outcome: (title: String, words: String)?

    /// What each rule file said when it was approved, by its path. The mark on the file only tells that it was.
    private(set) var approvedRules: [String: [String]] {
        didSet { if approvedRules != oldValue { defaults.set(approvedRules, forKey: "approved") } }
    }

    /// What tells each folder from all others on its disk, whatever its name or place.
    private var numbers: [String: Int] { didSet { if numbers != oldValue { defaults.set(numbers, forKey: "numbers") } } }

    /// Starts a watch. May wait for the user, because macOS asks for permission at the first look at a folder.
    var open: @Sendable (String, @escaping @Sendable (FolderWatch.Event) -> Void) throws -> FolderWatch = { try FolderWatch(root: $0, handler: $1) }

    private let defaults: UserDefaults
    private let isInICloud: @Sendable (String) -> Bool
    /// Whether other people have it too.
    let isShared: @Sendable (String) -> Bool
    private let notify: (Notice) -> Void
    /// The id tells late messages of an ended watch from those of the current one. The watch is nil while it starts.
    private var watches: [String: (id: UUID, watch: FolderWatch?)] = [:]
    /// What the user was told about each folder: the rule files that wait, and whether they could be read. The folder
    /// itself stands for missing rules, and whether the user is fine without them.
    private var announced: [String: [String: Bool]] = [:]
    /// What the watches could not fence, by path. A look only finds that a rule matches.
    private var refused: [String: Skipped] = [:]
    /// Folders being looked at, and whether something happened meanwhile.
    private var looking: [String: Bool] = [:]

    init(defaults: UserDefaults, isInICloud: @escaping @Sendable (String) -> Bool = { FenceCore.isInICloud($0) },
         isShared: @escaping @Sendable (String) -> Bool = { (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.ubiquitousItemIsSharedKey]))?.ubiquitousItemIsShared == true },
         notify: @escaping (Notice) -> Void) {
        self.defaults = defaults
        self.isInICloud = isInICloud
        self.isShared = isShared
        self.notify = notify
        folders = (defaults.stringArray(forKey: "folders") ?? []).map { Folder(path: $0) }
        isPaused = defaults.bool(forKey: "paused")
        approvedRules = defaults.dictionary(forKey: "approved") as? [String: [String]] ?? [:]
        numbers = defaults.dictionary(forKey: "numbers") as? [String: Int] ?? [:]
    }

    var state: State {
        if isPaused { return .paused }
        return folders.contains(where: \.needsAttention) ? .attention : .normal
    }

    private func name(of path: String) -> String { folderName(path, among: folders.map(\.path)) }

    var itemCount: Int { folders.reduce(0) { $0 + $1.items.count } }
    var size: Int64 { folders.flatMap(\.items).size }
    /// What to say while there is no item.
    var nothing: String {
        let unknown = folders.filter { !$0.isKnown }
        if unknown.isEmpty { return "Nothing is out of iCloud yet" }
        return unknown.contains { $0.problem == nil } ? "Looking through your folders…" : "Not known right now"
    }
    var recent: [Item] {
        Array(folders.flatMap(\.items).filter { $0.fencedAt != nil }.sorted { $0.fencedAt! > $1.fencedAt! }.prefix(5))
    }

    // MARK: Watching

    /// For the launch, after the Mac slept, and to try again after a failure.
    func rescan() {
        for folder in folders where folder.problem != .gone { watch(folder.path) }
        refresh()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        defaults.set(paused, forKey: "paused")
        if paused {
            for path in Array(watches.keys) { endWatch(path) }
        } else {
            rescan()
        }
    }

    /// The rules of the folder have been approved already.
    func add(_ path: String) {
        // Another window may have added one meanwhile. The folder around the other one covers both.
        guard !folders.contains(where: { $0.problem != .gone && overlap($0.path, path) && $0.path.utf8.count <= path.utf8.count }) else { return }
        // It came back, or is covered now. One that was moved somewhere else is not.
        for folder in folders where folder.path == path || overlap(folder.newPlace ?? folder.path, path) { stopWatching(folder.path) }
        folders.append(Folder(path: path))
        numbers[path] = fileNumber(of: path)
        defaults.set(folders.map(\.path), forKey: "folders")
        rescan()
    }

    /// Whether a folder is the one that was at `former`, and not a copy of it.
    func isSame(_ path: String, as former: String) -> Bool { numbers[former] != nil && numbers[former] == fileNumber(of: path) }

    /// Fenced items stay fenced.
    func stopWatching(_ path: String) {
        endWatch(path)
        folders.removeAll { $0.path == path }
        store()
    }

    /// The list, and what belongs to the folders on it.
    private func store() {
        defaults.set(folders.map(\.path), forKey: "folders")
        approvedRules = approvedRules.filter { file, _ in folders.contains { overlap($0.path, file) } }
        numbers = numbers.filter { path, _ in folders.contains { $0.path == path } }
    }

    static let trouble = "Not everything went back"

    /// Takes a folder off the list, and what is out of iCloud goes back there.
    func putBack(_ path: String) async {
        let number = folders.first { $0.path == path }?.items.count ?? 0
        endWatch(path)   // or it would ask for a yes to the lists again: that goes first
        folders.removeAll { $0.path == path }
        outcome = ("\(count(number, "item")) \(number == 1 ? "goes" : "go") back to iCloud", "This can take a while.")
        changes += 1
        // Not before it is done. When the user logs out, macOS may end the app halfway, and the next start has to know the folder then.
        defer { store(); changes -= 1 }
        do {
            let left = try await offMain { try Undo(of: path).perform() }
            if left.isEmpty { return }
            outcome = (Self.trouble, "\(count(left.count, "item")) could not be put back: "
                + left.prefix(3).map { "\($0.name) (\($0.reason.text))" }.joined(separator: ", ") + (left.count > 3 ? ", …" : "."))
        } catch {
            outcome = (Self.trouble, "Nothing could be put back: \((error as? Reason)?.text ?? error.localizedDescription).")
        }
    }

    /// Why a folder cannot be added, or nil if it can. `path` has to be a real path. `others`: folders in it that would leave the list first.
    func rejection(of path: String, without others: [String] = []) async -> String? {
        let name = Folder(path: path).name, around = Folder(path: (path as NSString).deletingLastPathComponent), isInICloud = isInICloud
        func remove(_ folder: Folder) -> String { " Remove “\(folder.name)” from iFence first, then try again. What is out of iCloud can stay out." }
        let watched = folders.first { $0.problem != .gone && overlap($0.path, path) && !others.contains($0.path) }.map { folder in
            path == folder.path ? "“\(name)” is in iFence already."
                : path.utf8.count < folder.path.utf8.count ? "“\(name)” contains “\(folder.name)”, which iFence looks after already." + remove(folder)
                : "“\(name)” lies in “\(folder.name)”, which is in iFence already."
        }
        let beside = folders.first { $0.problem != .gone && overlap($0.path, around.path) }.map { "iFence can keep “\(name)” out only if it looks after “\(around.name)”, and it already looks after “\($0.name)” in there." + remove($0) }
        return try? await offMain {
            if let item = ignoredItem(around: path) {
                return "“\((item as NSString).lastPathComponent)” is out of iCloud already, with everything in it."
            }
            if let watched { return watched }
            if isInTrash(path) { return "“\(name)” is in the Trash." }
            if !isInICloud(path) { return "“\(name)” is not in iCloud Drive, so there is nothing to keep out." }
            let isFile = isFile(path)
            guard isFile || RuleSet.isMade(path) else { return nil }
            return beside ?? (isFile ? "“\(name)” is a file. To keep it" : "A folder that you add keeps syncing itself. To keep “\(name)”") + " out of iCloud, add the folder around it."
        }
    }

    /// Whether it is on this Mac only in any case.
    func isOutside(_ path: String) async -> Bool {
        let isInICloud = isInICloud
        return (try? await offMain { !isInICloud(path) || ignoredItem(around: path) != nil }) == true
    }

    /// Whether it has to stay: nothing around it could keep it out, as with iCloud Drive itself or a Desktop that syncs, or it belongs to an
    /// app such as Pages, or to the other Macs that sync their Desktop.
    func isTop(_ path: String) async -> Bool {
        let around = (path as NSString).deletingLastPathComponent, isInICloud = isInICloud
        if isOfApp(path) || around.hasSuffix("/com~apple~CloudDocs") && ["Desktop", "Documents"].contains((path as NSString).lastPathComponent) { return true }
        return (try? await offMain { !isInICloud(around) }) == true
    }

    /// The folder around another one. It cannot be added when another one in it is watched.
    struct Place: Equatable { let path: String, isFree: Bool }

    /// nil where nothing could keep all of this one out of iCloud: when it is iCloud Drive itself, for example.
    func place(around path: String) async -> Place? {
        if isOfApp(path) { return nil }   // nobody sees what lies around it
        let around = (path as NSString).deletingLastPathComponent
        let others = folders.filter { $0.problem != .gone && overlap($0.path, around) && $0.path.utf8.count > around.utf8.count }.map(\.path)
        return await rejection(of: around, without: others) == nil ? Place(path: around, isFree: others.isEmpty) : nil
    }

    /// Starts watching a folder. If it is watched already, everything in it is looked at again.
    private func watch(_ path: String) {
        if isPaused { return }
        if let known = watches[path] {
            known.watch?.rescan()
            return
        }
        let id = UUID(), open = open
        let handler: @Sendable (FolderWatch.Event) -> Void = { [weak self] event in
            // The main queue keeps the order. Separate tasks would not.
            DispatchQueue.main.async { self?.handle(event, from: path, id: id) }
        }
        watches[path] = (id, nil)
        Task {
            do {
                let watch = try await offMain { try open(path, handler) }
                // The user may have paused or removed the folder in the meantime.
                guard watches[path]?.id == id else { return watch.stop() }
                watches[path]?.watch = watch
                watch.remember(approvedRules.filter { file, rules in overlap(path, file) && (file == path + "/" + RuleFile.name || rules.contains(where: \.isException)) }
                    .map { ($0.key as NSString).deletingLastPathComponent })
                watch.rescan()
            } catch {
                guard watches[path]?.id == id else { return }
                watches[path] = nil
                report(error, for: path)
            }
        }
    }

    private func endWatch(_ path: String) { watches.removeValue(forKey: path)?.watch?.stop() }

    private func handle(_ event: FolderWatch.Event, from path: String, id: UUID) {
        guard watches[path]?.id == id, let index = folders.firstIndex(where: { $0.path == path }) else { return }
        switch event {
        case .fenced(let item):
            folders[index].items = folders[index].items.filter { $0.path != item.path } + [item]
        case .rules(let seen, let lost):
            // The user may have said yes since the watch looked.
            let waiting = seen.filter { RuleFile.load(from: $0.folder)?.state != .approved }, missing = RuleFile.load(from: path) == nil ? lost : nil
            if folders[index].review != waiting { folders[index].review = waiting }
            let known = announced[path] ?? [:], name = name(of: path)
            announced[path] = Dictionary(waiting.map { ($0.path, $0.isReadable) }) { _, last in last }
            if let missing {
                // Whoever is fine with the rules further down is not fine without any.
                let isFine = missing == .main && known[path] == true
                announced[path]?[path] = isFine
                if !isFine, folders[index].problem != .noRules { folders[index].problem = .noRules }   // a click on the notification may come before the next look
                if !isFine, known[path] != false {
                    notify(Notice(folder: path, title: "The list of “\(name)” is gone",
                                  body: (missing == .main ? "Only the lists further down still count." : "New items in it go to iCloud.") + " Open iFence to choose again what stays out."))
                }
            }
            let news = waiting.filter { known[$0.path] != $0.isReadable }
            if !news.isEmpty {
                let isOwn = news.contains { $0.folder == path }, list = (isOwn ? "The list of" : "A list in") + " “\(name)”", isSame = news.allSatisfy { approvedRules[$0.path] == $0.ruleTexts }
                notify(folders[index].canReview
                    ? Notice(folder: path, title: isSame ? "Please check \(isOwn ? "the list of" : "a list in") “\(name)” again" : list + " was changed", body: "New items there go to iCloud until you decide in iFence.")
                    : Notice(folder: path, title: list + " cannot be read", body: "New items there go to iCloud. Open iFence to see why."))
            }
        case .access(let reason?): report(reason, for: path)
        case .gone: report(Reason.vanished, for: path)
        case .skipped(let item): refused[item.path] = item
        case .access(nil): break
        }
        refresh(path)
    }

    private func report(_ error: Error, for path: String) {
        guard let index = folders.firstIndex(where: { $0.path == path }) else { return }
        let reason = error as? Reason ?? .system(EIO), name = name(of: path)
        let problem: Problem = [.vanished, .notAFolder, .link].contains(reason) ? .gone : .access(reason)
        guard folders[index].problem != problem else { return }
        folders[index].problem = problem
        if problem == .gone {
            endWatch(path)
            folders[index] = Folder(path: path, problem: .gone)
            search(for: path)
            notify(Notice(folder: path, title: "“\(name)” was moved or deleted",
                          body: "New items in it go to iCloud. If you moved it, show iFence where it is now."))
        } else {
            notify(Notice(folder: path, title: "“\(name)” cannot be read",
                          body: "New items in it go to iCloud. Open iFence to see what helps."))
        }
    }

    /// It may only have another name or another place now, or be back where it was.
    private func search(for path: String) {
        guard let number = numbers[path] else { return }
        let isInICloud = isInICloud
        Task {
            let place = try? await offMain {
                // Another spelling of the name is a new one: events would come with that.
                if fileNumber(of: path) == number, realPath(path)?.utf8.elementsEqual(path.utf8) == true { return path }
                return newPlace(of: number, from: path).flatMap { isInICloud($0) ? $0 : nil }
            }
            guard let index = folders.firstIndex(where: { $0.path == path && $0.problem == .gone }) else { return }
            if place == path {
                // The folder around it was added meanwhile, and looks after it.
                if folders.contains(where: { $0.path != path && $0.problem != .gone && overlap($0.path, path) && $0.path.utf8.count < path.utf8.count }) { return stopWatching(path) }
                folders[index] = Folder(path: path)
                watch(path)
                refresh(path)
            } else if folders[index].newPlace != place {
                folders[index].newPlace = place
            }
        }
    }

    // MARK: Looking

    /// Finds out again what is fenced and how big it is. `again`: something has changed, so a look that is under way does not count.
    func refresh(again: Bool = true) {
        for folder in folders {
            if folder.problem == .gone { search(for: folder.path) } else if again || looking[folder.path] == nil { refresh(folder.path) }
        }
    }

    /// What would stop halfway if the app ended now. Quitting waits for it.
    var changes = 0 { didSet { if changes == 0 { whenDone?(); whenDone = nil } } }
    var whenDone: (() -> Void)?

    private func refresh(_ path: String) {
        guard looking[path] == nil else { looking[path] = true; return }
        looking[path] = false
        Task {
            let result: Result<(Scan, Int?), Error>
            do { result = .success(try await offMain { (try Scan(of: path), fileNumber(of: path)) }) } catch { result = .failure(error) }
            // Something happened while looking, so what was found may be old already.
            if looking.removeValue(forKey: path) == true { return refresh(path) }
            guard let index = folders.firstIndex(where: { $0.path == path }), folders[index].problem != .gone else { return }
            switch result {
            case .success(let (scan, number)):
                if let number, numbers[path] == nil || !folders[index].isKnown { numbers[path] = number }   // later, another one may lie there
                for file in scan.ruleFiles where file.state == .approved { approvedRules[file.path] = file.ruleTexts }
                let lacksOwnRules = announced[path]?[path] == false && !scan.ruleFiles.contains { $0.folder == path }
                var folder = Folder(path: path, items: scan.fenced,
                                    skipped: scan.skipped + scan.unreadable + scan.matched.compactMap { refused[$0.path] },
                                    review: scan.ruleFiles.filter { $0.state != .approved },
                                    problem: scan.ruleFiles.isEmpty || lacksOwnRules ? .noRules : nil, renamed: scan.renamed, isKnown: true)
                let known = Set(folders[index].renamed.map(\.formerPath)), news = scan.renamed.filter { !known.contains($0.formerPath) }
                if case .access = folders[index].problem {
                    watch(path)   // it gave up, and no event tells that the folder can be read again
                    if !isPaused, watches[path]?.watch == nil { folder.problem = folders[index].problem }   // it has not even started
                }
                if folders[index] != folder { folders[index] = folder }
                if let one = news.first {
                    notify(news.count == 1
                        ? Notice(folder: path, title: "iCloud has renamed “\(shortName(one.formerPath))”", body: "Its files are now in “\(folderName(one.path))”. Open iFence to see what helps.")
                        : Notice(folder: path, title: "iCloud has renamed \(news.count) folders in “\(name(of: path))”", body: "Their files are now in folders with a number at the end. Open iFence to see what helps."))
                }
            case .failure(let error):
                report(error, for: path)
            }
        }
    }

    /// The user approved these rules in the app. The next change is news again. `isFineWithoutMain`: the window has said
    /// that there are none in the folder itself. `gone`: the same for lists further down. `out`, `back`: what has left iCloud with that,
    /// and what goes there again.
    func approved(_ scan: Scan, isFineWithoutMain: Bool, without gone: [String] = [], out: [Item] = [], back: [String] = [], failures: [Skipped] = []) {
        for file in gone + (isFineWithoutMain ? [scan.root + "/" + RuleFile.name] : []) { approvedRules[file] = nil }
        for file in scan.ruleFiles where file.isReadable {
            announced[scan.root]?[file.path] = nil
            approvedRules[file.path] = file.ruleTexts
        }
        if isFineWithoutMain, announced[scan.root]?[scan.root] != nil { announced[scan.root]?[scan.root] = true }
        // At once: the look takes seconds in a big folder, and until then the page would ask again for what the user has just agreed to.
        if let index = folders.firstIndex(where: { $0.path == scan.root }) {
            var folder = folders[index]
            let yes = Set(scan.ruleFiles.filter(\.isReadable).map(\.path)).subtracting(failures.map(\.path)), moved = Set(back + out.map(\.path))
            folder.review.removeAll { yes.contains($0.path) }
            if folder.problem == .noRules, !yes.isEmpty { folder.problem = nil }
            folder.items = folder.items.filter { !moved.contains($0.path) } + out
            folders[index] = folder
        }
        refresh()
    }
}
