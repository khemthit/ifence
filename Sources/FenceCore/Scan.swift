import Foundation

/// The rule that decided about an item.
public struct Match: Hashable, Sendable {
    /// Path of the rule file.
    public let file: String
    public let line: Int
    public let text: String
}

public struct Item: Hashable, Sendable, Identifiable {
    public let path: String
    /// The path below the folder that was scanned.
    public let name: String
    public let isFolder: Bool
    /// nil when no rule matches. That happens to items fenced earlier, after a rename or a change of the rules.
    public let rule: Match?
    /// Bytes in all files together.
    public let size: Int64
    /// nil when it is not fenced, or when nobody wrote down the time.
    public let fencedAt: Date?

    public var id: String { path }
}

extension [Item] {
    /// Counts an item that lies in another one twice.
    public var size: Int64 { reduce(0) { $0 + $1.size } }
}

/// An item that was left alone, and why.
public struct Skipped: Hashable, Sendable, Identifiable {
    public let path: String
    public let name: String
    public let reason: Reason

    public var id: String { path }

    init(_ path: String, in root: String, _ error: Error) {
        self.path = path
        name = relativePath(path, in: root)
        reason = error as? Reason ?? .system(EIO)
    }
}

/// A folder that is out of iCloud and got another name from iCloud, because iCloud put a folder with the old name beside it.
public struct Renamed: Hashable, Sendable, Identifiable {
    public let path: String
    /// The path below the folder that was scanned.
    public let name: String
    /// Where it was before. Now a folder lies there that iCloud has made.
    public let formerPath: String

    public var id: String { path }
}

/// What the rules below a folder do, as they are written now. Looking changes nothing.
public struct Scan: Sendable {
    public let root: String
    public internal(set) var ruleFiles: [RuleFile] = []
    /// The rule file of the folder itself as it is on disk, also when `ruleFiles` has a draft for it.
    public private(set) var original: RuleFile?
    /// Would be fenced.
    public internal(set) var matched: [Item] = []
    /// Fenced already.
    public internal(set) var fenced: [Item] = []
    /// A rule matches it, but there is an exception for exactly this one.
    public internal(set) var excepted: [Item] = []
    /// The paths of what is fenced although the last word about it is an exception.
    public internal(set) var outDespiteException: Set<String> = []
    /// Matched, but cannot be fenced.
    public internal(set) var skipped: [Skipped] = []
    /// Fenced, and under another name than before. Its files are not where the user and the tools look for them.
    public private(set) var renamed: [Renamed] = []
    /// Folders nobody could look into.
    public internal(set) var unread: [Skipped] = []

    /// `draft` stands in for the rule file of the folder if it has none yet. `changes` count as if they were in it already.
    /// `root` has to be a real path.
    public init(of root: String, draft: String = "", changes: RuleChanges = RuleChanges()) throws {
        let file = RuleFile.load(from: root)
        let walker = try Walker(root: root, measures: true, draft: .draft(of: file, in: root, text: draft, changes: changes))
        walker.search(walker.top)
        if let failure = walker.scan.unread.first(where: { $0.path == root }) { throw failure.reason }
        self = walker.scan
        original = ruleFiles.contains(where: \.isDraft) ? file : ruleFiles.first { $0.folder == root }
        ruleFiles.sort { $0.path < $1.path }
        matched.sort { $0.path < $1.path }
        fenced.sort { $0.path < $1.path }
        excepted.sort { $0.path < $1.path }
        skipped.sort { $0.path < $1.path }
        unread.sort { $0.path < $1.path }
        renamed = Self.renamed(of: fenced)
    }

    /// While iCloud removes what was fenced, its server can send the folder once more. macOS then gives the one here a number, `node_modules 2`,
    /// and puts the other one in its place. That one was made in the same second, but has no mark or one from another time: a copy that
    /// somebody makes takes the mark along. iCloud can do it several times, and only one of them has the files.
    private static func renamed(of fenced: [Item]) -> [Renamed] {
        var found: [String: Item] = [:]
        for item in fenced where item.isFolder {
            guard let space = item.path.utf8.lastIndex(of: UInt8(ascii: " ")), let number = Int(item.path[item.path.index(after: space)...]), number > 1 else { continue }
            let former = String(item.path[..<space])
            guard item.size > found[former]?.size ?? 0, let other = try? Disk.info(former), other.kind == .folder, other.born == (try? Disk.info(item.path))?.born,
                  (try? Disk.attribute(Attribute.fenced, of: former)) != (try? Disk.attribute(Attribute.fenced, of: item.path)),
                  item.size > (try? Disk.size(of: former, complete: false)) ?? 0 else { continue }
            found[former] = item
        }
        return found.map { Renamed(path: $1.path, name: $1.name, formerPath: $0) }.sorted { $0.path < $1.path }
    }

    fileprivate init(empty root: String) { self.root = root }

    /// The same for whoever wants to save the rule file of the folder itself, and leave the others as they are.
    public var withoutListsFurtherDown: Scan {
        var scan = self
        scan.ruleFiles.removeAll { $0.folder != root }
        return scan
    }

    /// What an unreadable rule file says might change everything below it.
    public var readsAllRules: Bool { ruleFiles.allSatisfy(\.isReadable) }

    /// What each rule of a file matches, also where an exception for the item wins.
    public func items(of file: RuleFile) -> [String: [Item]] {
        let found = Dictionary(grouping: (matched + fenced + excepted).filter { $0.rule?.file == file.path }.sorted { $0.path < $1.path }) { $0.rule!.text }
        return found.merging(file.rules.map { ($0.text, []) }) { items, _ in items }
    }

    /// Whether one of these lines fits something that is fenced already, whichever file decides about that.
    public func isOutAlready(_ lines: [String]) -> Bool { Self.fits(lines, fenced.map { ($0.name, $0.isFolder) }) }

    /// Whether nothing here fits any of these lines of the list. Not when that is not sure: an exception can keep something in iCloud
    /// that no list here has, and nobody knows what lies in a folder that could not be read.
    public func hasNothing(for lines: [String]) -> Bool {
        unread.isEmpty && !ruleFiles.contains { $0.rules.contains(where: \.isException) }
            && !Self.fits(lines, (matched + fenced).map { ($0.name, $0.isFolder) } + skipped.map { ($0.name, true) })
    }

    private static func fits(_ lines: [String], _ things: [(name: String, isFolder: Bool)]) -> Bool {
        let rules = lines.compactMap { Rule.parse(Data($0.utf8)).first }
        return things.contains { lastMatch(pieces(of: $0.name).map(foldedName), isFolder: $0.isFolder, rules: [rules]) != nil }
    }

    /// Whether anything can be fenced here once the rules are approved. Below a rule file that cannot be read, no other
    /// one counts.
    public var hasUsableRules: Bool {
        ruleFiles.contains { file in
            file.rules.contains { !$0.isException } && !ruleFiles.contains { !$0.isReadable && names(of: file.folder, below: $0.folder) != nil }
        }
    }

    /// False if something that matches may go on syncing because of a failure.
    public var isComplete: Bool { readsAllRules && (skipped + unread).allSatisfy(\.reason.isIntended) }
}

/// Judges items from the top folder down, as git does: once a folder matches, nothing below it is looked at.
final class Walker {
    /// A folder whose content is worth judging.
    struct Place {
        let path: String
        let names: [Name]
        /// The rule files from the top folder down to this one, and their rules.
        let files: [RuleFile?]
        let rules: [[Rule]]
        /// Set when a rule file on the way cannot be used. Its exceptions might protect what the others match, so
        /// nothing here is fenced.
        let blocked: Reason?
    }

    /// git never looks into the first one, and what lies in the second one is on its way out.
    private static let closedFolders: Set<String> = [".git", ".Trash"]

    let root: String
    private(set) var top: Place!
    private(set) var scan: Scan
    private(set) var searched: Set<String> = []
    private let approvedOnly: Bool
    private let measures: Bool
    private let draft: RuleFile?
    private let exceptions: [String: ino_t]
    /// The inodes of the folders with a rule file. They find a folder again when it gets another name.
    private(set) var inodes: [String: ino_t] = [:]
    /// What came out for a folder. nil inside: nothing to look for in there.
    private var places: [String: Place?] = [:]

    /// `approvedOnly` keeps rules out that the user has not approved. `measures` finds out how big the items are and
    /// whether they are complete, which takes a look at every file in them. `draft` stands in for the rule file of its
    /// folder. `exceptions` are folders whose rule file may have had exceptions, with their inodes: without it, such a
    /// folder is closed to the rules above, whatever it is called now.
    init(root: String, approvedOnly: Bool = false, measures: Bool = false, draft: RuleFile? = nil, exceptions: [String: ino_t] = [:]) throws {
        guard let info = try Disk.info(root) else { throw Reason.vanished }
        guard info.kind == .folder else { throw info.kind == .link ? Reason.link : Reason.notAFolder }
        guard !info.isDataless else { throw Reason.notDownloaded }
        self.root = root
        self.approvedOnly = approvedOnly
        self.measures = measures
        self.draft = draft
        self.exceptions = exceptions
        scan = Scan(empty: root)
        top = enter(root, info.inode, names: [], from: nil)
    }

    /// Judges everything below a folder.
    func search(_ start: Place, unless isStopped: () -> Bool = { false }) {
        var waiting = [start]
        while !isStopped(), let place = waiting.popLast() {
            guard searched.insert(place.path).inserted else { continue }
            do {
                for entry in try Disk.list(place.path) {
                    if let next = judge(entry, in: place) { waiting.append(next) }
                }
            } catch {
                skip(place.path, error, matched: false)
            }
        }
    }

    /// Judges the items on the way to a path. Returns the folder there if none of them ended the way.
    @discardableResult
    func follow(_ path: String) -> Place? {
        guard var place = top, let names = names(of: path, below: root) else { return nil }
        for name in names {
            let path = place.path + "/" + name
            if let known = places[path] {
                guard let known else { return nil }
                place = known
            } else {
                guard let entry = try? Disk.info(path), let next = judge(entry, in: place) else { return nil }
                place = next
            }
        }
        return place
    }

    /// Sorts an item into the scan. Returns a place if it is an ordinary folder that may contain more.
    private func judge(_ entry: Disk.Info, in place: Place) -> Place? {
        let itemName = entry.missingName ?? entry.name, path = place.path + "/" + itemName
        guard !RuleFile.isName(itemName), entry.kind != .other else { return nil }
        if entry.kind == .folder { places[path] = .some(nil) }

        // Nobody knows what a link or a placeholder leads to. Taken as a folder, because they are only reported.
        let names = place.names + [foldedName(itemName)]
        let isFolder = entry.kind != .file || entry.missingName != nil
        func decision(_ found: (level: Int, rule: Rule)) -> Match { Match(file: place.files[found.level]!.path, line: found.rule.line, text: found.rule.text) }
        let last = lastMatch(names, isFolder: isFolder, rules: place.rules), match = last.flatMap { $0.rule.isException ? nil : decision($0) }

        func item(size: Int64, fencedAt: Date? = nil, rule: Match? = match) -> Item {
            Item(path: path, name: relativePath(path, in: root), isFolder: isFolder, rule: rule, size: size, fencedAt: fencedAt)
        }
        do {
            if entry.kind == .link { throw Reason.link }
            if entry.isDataless || entry.missingName != nil { throw Reason.notDownloaded }
            if try Disk.attribute(Attribute.ignore, of: path) != nil {
                guard let mark = try Disk.attribute(Attribute.fenced, of: path) else { throw Reason.ignoredByOther }
                let size = measures ? try Disk.size(of: path, complete: false) : 0
                scan.fenced.append(item(size: size, fencedAt: try? Date(mark, strategy: .iso8601)))
                if last?.rule.isException == true { scan.outDespiteException.insert(path) }
                return nil
            }
            if match != nil {
                if let reason = place.blocked { throw reason }
                if entry.hasSecondName { throw Reason.secondName }
                if measures, access(path, W_OK) != 0 { throw Reason(errno: errno) }   // promise nothing that will fail
                scan.matched.append(item(size: measures ? try Disk.size(of: path, complete: true) : 0))
                return nil
            }
        } catch {
            if match != nil || (entry.kind == .folder && error as? Reason != .ignoredByOther) {
                skip(path, error, matched: match != nil)
            }
            return nil
        }
        if measures, let last, last.rule.isException, let below = FenceCore.names(of: path, below: place.files[last.level]!.folder),
           RuleChanges.exceptions(for: below, isFolder: isFolder).last == last.rule.text,
           let other = lastMatch(names, isFolder: isFolder, rules: place.rules.map { $0.filter { !$0.isException } }) {
            scan.excepted.append(item(size: (try? Disk.size(of: path, complete: false)) ?? 0, rule: decision(other)))
        }
        guard entry.kind == .folder, !Self.closedFolders.contains(entry.name) else { return nil }
        let next = enter(path, entry.inode, names: names, from: place)
        places[path] = next
        return next
    }

    private func enter(_ path: String, _ inode: ino_t, names: [Name], from parent: Place?) -> Place {
        let file = path == draft?.folder ? draft : RuleFile.load(from: path)
        var blocked = parent?.blocked
        if let file {
            scan.ruleFiles.append(file)
            inodes[path] = inode
            switch file.state {
            case .unreadable: blocked = blocked ?? .rulesNotReadable
            case .notApproved: if approvedOnly { blocked = blocked ?? .rulesNotApproved }
            case .approved: break
            }
        } else if exceptions[path] != nil || exceptions.values.contains(inode) {
            blocked = blocked ?? .exceptionsGone
        }
        return Place(path: path, names: names, files: (parent?.files ?? []) + [file],
                     rules: (parent?.rules ?? []) + [file?.rules ?? []], blocked: blocked)
    }

    private func skip(_ path: String, _ error: Error, matched: Bool) {
        let skipped = Skipped(path, in: root, error)
        guard skipped.reason != .vanished || path == root else { return }   // normal while npm is at work
        if matched { scan.skipped.append(skipped) } else { scan.unread.append(skipped) }
    }
}
