import Foundation

/// Everything we fenced in a folder, also inside fenced folders, and the approvals that would fence it again.
public struct Undo: Sendable {
    /// Will sync again.
    public private(set) var items: [Item] = []
    /// Bytes that iCloud will upload again. Items inside other items do not count twice.
    public private(set) var size: Int64 = 0
    /// Paths of the rule files that will count as not approved.
    public private(set) var approvals: [String] = []
    /// What nobody could look at. It may still be fenced or approved.
    public private(set) var unread: [Skipped] = []
    /// The items, and those where fencing stopped halfway.
    fileprivate var marked: [String] = []
    private let root: String

    /// Looks only. The folder itself counts too. `root` has to be a real path.
    public init(of root: String) throws {
        self.root = root
        guard let top = try Disk.info(root) else { throw Reason.vanished }
        guard top.kind != .link else { throw Reason.link }
        var waiting = [(path: root, info: top, isInside: false)]
        while let (path, info, isPart) = waiting.popLast() {
            guard info.kind == .folder || info.kind == .file else { continue }
            var isInside = isPart
            // iCloud has the content of a file that is missing here, so nobody fenced it. Its rules may still be approved.
            if info.kind == .file, info.isDataless, !RuleFile.isName(info.name) { continue }
            do {
                if let mark = try Disk.attribute(Attribute.fenced, of: path) {
                    marked.append(path)
                    if try Disk.attribute(Attribute.ignore, of: path) != nil {
                        let item = Item(path: path, name: relativePath(path, in: root), isFolder: info.kind == .folder, rule: nil,
                                        size: try Disk.size(of: path, complete: false), fencedAt: try? Date(mark, strategy: .iso8601))
                        items.append(item)
                        if !isInside { size += item.size }
                        isInside = true
                    }
                }
                if RuleFile.isName(info.name), try Disk.attribute(Attribute.approved, of: path) != nil { approvals.append(path) }
                if info.kind == .folder { waiting += try Disk.list(path).map { (path + "/" + $0.name, $0, isInside) } }
            } catch { skip(path, error, in: &unread) }
        }
        if let failure = unread.first(where: { $0.path == root }) { throw failure.reason }
        items.sort { $0.path < $1.path }
        approvals.sort()
        unread.sort { $0.path < $1.path }
    }

    public var isEmpty: Bool { marked.isEmpty && approvals.isEmpty }

    /// Returns what could not be changed.
    public func perform() -> [Skipped] {
        // The approvals come first, or a watcher fences everything again. A lot can have happened while the user was
        // thinking, so this looks once more, and only what is left then counts as a failure.
        _ = remove([Attribute.approved], from: approvals)
        do {
            let now = try Undo(of: root)
            return now.remove([Attribute.approved], from: now.approvals) + now.letGo() + now.unread.filter { !unread.contains($0) }
        } catch {
            return [Skipped(root, in: root, error)]
        }
    }

    /// The ignore attribute goes first: whatever still has our mark can be undone again. A folder comes before what lies in it.
    fileprivate func letGo(unless isWanted: (String) -> Bool = { _ in false }) -> [Skipped] {
        marked.flatMap { isWanted($0) ? [] : remove([Attribute.ignore, Attribute.fenced], from: [$0]) }
    }

    private func remove(_ attributes: [String], from paths: [String]) -> [Skipped] {
        var failures: [Skipped] = []
        for path in paths {
            do { for attribute in attributes { try Disk.remove(attribute, from: path) } } catch { skip(path, error, in: &failures) }
        }
        return failures
    }

    private func skip(_ path: String, _ error: Error, in list: inout [Skipped]) {
        let skipped = Skipped(path, in: root, error)
        if skipped.reason != .vanished { list.append(skipped) }
    }
}

/// Lets one fenced item sync again, in a way that no watcher takes back: with an exception at the end of the rule file
/// that decided about it. If there are rules further down on the way to the item, the exception goes there, because
/// they win and could fence parts of it.
public struct SyncAgain: Sendable {
    public let item: Item
    /// Will be added to the rule file. Empty when no rule matches the item any more, or when they are there and count.
    public let lines: [String]
    private let file: RuleFile?
    private let root: String
    /// The item, with everything in it that was fenced on its own before.
    private let undo: Undo

    public var ruleFile: String? { file?.path }

    /// Looks only. Throws `RulesChanged` if the rule file is not approved: adding to it would approve the rest as well. `scan` is what
    /// will have been done by then: it approves every list as it is in there.
    public init(_ item: Item, in root: String, after scan: Scan? = nil) throws {
        let walker = try Walker(root: root, draft: scan?.ruleFiles.first(where: \.isDraft))
        walker.follow(item.path)
        guard let now = walker.scan.fenced.first(where: { $0.path == item.path }) else { throw Reason.vanished }
        // Nobody knows whether they match the item as well. A watcher would find out later, and fence it again.
        guard walker.scan.readsAllRules else { throw Reason.rulesNotReadable }
        undo = try Undo(of: item.path)
        for path in undo.marked where access(path, W_OK) != 0 { throw Reason(errno: errno) }   // or only a part would sync
        self.item = item
        self.root = root
        // An exception for a folder is not one for what lies in it, so the lines are needed as well. But not when it only covers
        // the folder by chance, such as `!*/`: then no rule matches the folder without it either.
        let path = item.path as NSString
        let isException = item.isFolder && walker.follow(path.deletingLastPathComponent).flatMap { place in
            lastMatch(place.names + [foldedName(path.lastPathComponent)], isFolder: true, rules: place.rules.map { $0.filter { !$0.isException } })
        } != nil
        guard now.rule != nil || isException, let file = walker.scan.ruleFiles.last(where: { $0.path == now.rule?.file || !$0.rules.isEmpty }),
              let below = names(of: item.path, below: file.folder) else {
            file = nil
            lines = []
            return
        }
        guard file.state == .approved || scan != nil else { throw RulesChanged(path: file.path) }
        var lines = RuleChanges.exceptions(for: below, isFolder: item.isFolder, to: now.rule)
        // The other lines go on counting in the folder. When one of them is about everything as well, nothing in there would come back.
        if item.isFolder, lines.count == 1, lastMatch((below + ["\u{1}"]).map(foldedName), isFolder: false, rules: [file.rules + Rule.parse(Data(lines[0].utf8))])?.rule.isException == false {
            lines = RuleChanges.exceptions(for: below, isFolder: true)
        }
        var changes = RuleChanges()
        lines.forEach { changes.add($0) }
        guard !changes.isInForce(in: file) else { (self.file, self.lines) = (nil, []); return }
        try file.checkIsNoOtherFile()
        (self.file, self.lines) = (file, lines)

        // Whatever is odd about a name, the exception has to work before anybody relies on it.
        let rules = Rule.parse(file.content + RuleFile.addition(lines, to: file.content)), folded = below.map(foldedName)
        for names in lines.count > 1 ? [folded, folded + [foldedName("x")]] : [folded] {
            guard lastMatch(names, isFolder: item.isFolder, rules: [rules])?.rule.isException == true else { throw Reason.oddName }
        }
    }

    /// Several at once. `lines` has what the user agreed to add for an item, by its path. None is needed when no rule matches it any more.
    /// Returns what could not be changed.
    public static func letGo(of items: [Item], in root: String, adding lines: [String: [String]] = [:]) -> [Skipped] {
        items.compactMap { item in
            do {
                let action = try SyncAgain(item, in: root)
                guard action.lines == lines[item.path] ?? [] else { throw Reason.rulesNotApproved }
                try action.perform()
                return nil
            } catch {
                return Skipped(item.path, in: root, error is RulesChanged ? Reason.rulesNotApproved : error)
            }
        }.filter { $0.reason != .vanished }
    }

    public func perform() throws {
        let now = try SyncAgain(item, in: root)
        guard now.file == file, now.lines == lines else { throw RulesChanged(path: (now.file ?? file)?.path ?? root) }
        if let file {
            let addition = RuleFile.addition(lines, to: file.content)
            try file.append(addition)
            try RuleFile(folder: file.folder, content: file.content + addition).approve()
        }
        // What the lists keep out in there in any case stays out, or iCloud would begin to upload it.
        let failures = now.undo.letGo { path in
            // A new one each time: it can look into a folder only when that has no mark any more.
            guard path != item.path, let lists = try? Walker(root: root) else { return false }
            lists.follow(path)
            return lists.scan.fenced.last { names(of: path, below: $0.path) != nil }?.rule != nil
        }
        if let failure = failures.first { throw failure.reason }
    }
}
