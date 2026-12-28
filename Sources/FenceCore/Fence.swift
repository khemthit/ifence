import Foundation

/// The rules on disk are not the ones the user saw.
public struct RulesChanged: Error, Hashable, Sendable {
    /// Path of the rule file.
    public let path: String
}

extension Scan {
    /// Does what this scan shows: approves the rules as they were read, then fences the matched items. Tells what it
    /// could not change. Throws without changing anything if a rule file is not the same any more. `items`: only these.
    public func apply(to items: [Item]? = nil) throws -> (fenced: [Item], skipped: [Skipped]) {
        let readable = ruleFiles.filter(\.isReadable)
        for file in readable where RuleFile.load(from: file.folder)?.fingerprint != (file.isDraft ? original : file)?.fingerprint {
            throw RulesChanged(path: file.path)
        }
        for file in readable where file.isDraft { try file.save(over: original) }
        var fenced: [Item] = [], skipped: [Skipped] = []
        for file in readable {
            do { try file.approve() } catch { skipped.append(Skipped(file.path, in: root, error)) }
        }
        for item in items ?? matched {
            do { if let done = try fence(item.path, in: root) { fenced.append(done) } } catch { skipped.append(Skipped(item.path, in: root, error)) }
        }
        return (fenced, skipped)
    }
}

/// The only place that takes an item out of iCloud. Relies on nothing that was found earlier: looks at the whole item
/// first, then reads the approved rules again and sets the attributes right after.
///
/// Returns nil if there is nothing to do: the item is gone, fenced already or no longer matched. For `exceptions`, see
/// `Walker`.
func fence(_ path: String, in root: String, exceptions: [String: ino_t] = [:], unless isStopped: () -> Bool = { false }) throws -> Item? {
    let size: Int64
    do { size = try Disk.size(of: path, complete: true) } catch Reason.vanished { return nil }

    let walker = try Walker(root: root, approvedOnly: true, exceptions: exceptions)
    walker.follow(path)
    if let skipped = (walker.scan.skipped + walker.scan.unread).first { throw skipped.reason }   // it, or a folder above
    guard let item = walker.scan.matched.first, item.path == path, !isStopped() else { return nil }

    // Our mark goes first, so that a failure in between can still be undone. It stays after one: a watcher hears of
    // every change, and would try an item that macOS refuses again and again.
    let now = Date()
    if try Disk.attribute(Attribute.fenced, of: path) == nil { try Disk.set(Attribute.fenced, to: now.formatted(.iso8601), on: path) }
    do {
        try Disk.set(Attribute.ignore, to: "1", on: path, onlyIfMissing: true)
    } catch Reason.system(EEXIST) {
        return nil   // another window or terminal was faster
    }
    return Item(path: path, name: item.name, isFolder: item.isFolder, rule: item.rule, size: size, fencedAt: now)
}
