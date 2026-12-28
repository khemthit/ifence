import CoreServices
import Foundation

/// Fences new items in a folder as they appear, by approved rules only. Works from the first `rescan` until `stop`, on
/// its own queue.
public final class FolderWatch: @unchecked Sendable {
    public enum Event: Sendable {
        case fenced(Item)
        /// Matched, but could not be fenced. Sent once; the item is tried again whenever something changes in it.
        case skipped(Skipped)
        /// The rule files that wait for the user, and which ones went missing from this Mac. Sent once after the start,
        /// and again a second after the last change of a rule file, even if nothing is different. Rules that are not
        /// approved fence nothing from the first moment.
        case rules(waiting: [RuleFile], missing: Missing?)
        /// Why the folder cannot be read, or nil once it can be again. After a failure, `rescan` tries once more.
        case access(Reason?)
        /// The folder was moved or deleted. Nothing is watched any more.
        case gone
    }

    public enum Missing: Sendable {
        /// The rules of the folder itself, which had been approved. What lies further down does not make up for them.
        case main
        /// No rule file is left.
        case all
    }

    private let root: String
    private let device: dev_t
    private let inode: ino_t
    private let handler: @Sendable (Event) -> Void
    /// Not a background priority: new folders appear while an install keeps every core busy, and iCloud does not wait.
    /// Tests stop the watch with it for a moment.
    let queue = DispatchQueue(label: "ifence.watch", qos: .userInitiated)
    private var events: EventStream?
    private var isStopped: Bool { events?.isRunning != true }

    // Used on the queue only.
    private var isStarted = false
    /// Paths to look at, and whether to search what lies below them.
    private var pending: [String: Bool] = [:]
    /// Tests wait with it until nothing is planned any more.
    var nextPass: DispatchTime?
    /// Folders with a rule file. Every pass looks at all of them: when such a folder moves away, no event names the file.
    private var ruleFolders: Set<String> = []
    /// Those whose rules have exceptions, cannot be read, or had exceptions until a change that nobody has approved yet,
    /// with their inodes. One whose rule file is gone stays in here as long as the rules above count.
    private var exceptions: [String: ino_t] = [:]
    private var hadOwnRules = false
    /// What the user knows about the rules.
    private var told = Rules()
    /// What the user did meanwhile can make the same news again, such as approving rules that are then saved once more.
    private var isReviewDue = true
    /// News that is not reported yet, because somebody may be saving right now.
    private var unsettled: Rules?
    private var access: Reason?
    /// Folders nobody could look into. When the content of one arrives from iCloud, macOS only speaks of new flags.
    private var unread: Set<String> = []
    private var reported: Set<Skipped> = []

    private struct Rules: Equatable {
        var waiting: [RuleFile] = []
        var missing: Missing?
    }

    /// Listens to the folder from here on, but fences nothing before the first `rescan`: the user may have changed their
    /// mind while macOS asked for permission. `root` has to be a real path. The handler runs on the queue of the watch.
    public init(root: String, handler: @escaping @Sendable (Event) -> Void) throws {
        guard let info = try Disk.info(root) else { throw Reason.vanished }
        guard info.kind == .folder else { throw info.kind == .link ? Reason.link : Reason.notAFolder }
        self.root = root
        self.handler = handler
        device = info.device
        inode = info.inode
        // The stream comes before the first look, so that nothing made in between is missed.
        events = EventStream(root: root) { [weak self, queue] batch in queue.async { self?.receive(batch) } }
        guard events != nil else { throw Reason.system(EIO) }
    }

    /// Looks at everything. The first time to start, later for what happened while the Mac was asleep or a permission
    /// was missing.
    public func rescan() {
        queue.async { [weak self] in
            guard let self else { return }
            isStarted = true
            pending[root] = true
            schedule(after: 0)
        }
    }

    /// Folders whose rule files had exceptions when the user approved them, and the watched one itself if it had any rules. A file
    /// that has gone since counts as if it went now.
    public func remember(_ folders: [String]) {
        queue.async { [weak self] in
            guard let self else { return }
            hadOwnRules = folders.contains(root)
            for folder in folders { if let info = try? Disk.info(folder), info.kind == .folder { exceptions[folder] = info.inode } }
        }
    }

    /// Nothing is fenced from here on. Fenced items stay fenced.
    public func stop() { events?.stop() }

    // MARK: - On the queue

    private func receive(_ batch: [EventStream.Event]) {
        var delay = 0.2
        for event in batch {
            if event.changesEverything {
                pending[root] = true
            } else if let folder = Self.folder(ofRuleFile: event.path) {
                pending[folder] = true
                isReviewDue = true
                delay = 1   // editors save in several steps, and the file may be missing in between
            } else {
                // A folder may have been moved here, so it is searched. Not for new dates: when a big folder has left iCloud, the
                // ones above it get some every few seconds, for hours.
                let searchesBelow = event.isFolder && (!event.changesOnlyDates || unread.contains(event.path))
                pending[event.path] = (pending[event.path] ?? false) || searchesBelow
            }
        }
        schedule(after: delay)
    }

    private static func folder(ofRuleFile path: String) -> String? {
        for name in ["/" + RuleFile.name, "/." + RuleFile.name + ".icloud"] {
            if let end = path.range(of: name, options: [.anchored, .backwards, .caseInsensitive]) { return String(path[..<end.lowerBound]) }
        }
        return nil
    }

    /// Many events make one pass. Only a longer delay moves a pass that is planned already.
    private func schedule(after delay: Double) {
        guard isStarted, !isStopped else { return }
        let due = DispatchTime.now() + delay, isPlanned = nextPass != nil
        if let nextPass, delay < 1 || due <= nextPass { return }
        nextPass = due
        if !isPlanned { queue.asyncAfter(deadline: due) { [weak self] in self?.pass() } }   // else pass() sees the new time
    }

    private func pass() {
        guard !isStopped, let due = nextPass else { return }
        guard .now() >= due else { return queue.asyncAfter(deadline: due) { [weak self] in self?.pass() } }
        nextPass = nil
        let work = pending.sorted { $0.key < $1.key }   // folders come before what lies in them
        pending = [:]

        guard isStillThere() else { return end() }
        do {
            try withdrawAboveLostExceptions()
            let walker = try Walker(root: root, approvedOnly: true, exceptions: exceptions)
            for (path, searchesBelow) in work where !walker.searched.contains((path as NSString).deletingLastPathComponent) {
                if let place = walker.follow(path), searchesBelow { walker.search(place) { self.isStopped } }
                if isStopped { return }
            }
            for folder in ruleFolders { walker.follow(folder) }
            unread = walker.searched.contains(root) ? [] : unread.subtracting(walker.searched)
            unread.formUnion(walker.scan.unread.map(\.path))
            if walker.searched.contains(root) { report(access: walker.scan.unread.first { $0.path == root }?.reason) }
            guard access == nil else { return }
            let files = walker.scan.ruleFiles
            ruleFolders = Set(files.map(\.folder))
            follow(Set(exceptions.values))   // another folder may have taken the place of one with exceptions
            for file in files {
                if !file.isReadable || file.rules.contains(where: \.isException) {
                    exceptions[file.folder] = walker.inodes[file.folder]
                } else if file.state == .approved {
                    exceptions[file.folder] = nil
                }
            }
            let own = files.first { $0.folder == root }
            if own?.state == .approved { hadOwnRules = true }
            fence(walker.scan.matched)
            for item in walker.scan.skipped where item.reason == .exceptionsGone { report(item) }
            // A folder that was renamed from App to app is found under both names.
            let waiting = files.filter { $0.state != .approved && realPath($0.folder) == $0.folder }
            report(Rules(waiting: waiting.sorted { $0.path < $1.path }, missing: files.isEmpty ? .all : hadOwnRules && own == nil ? .main : nil))
        } catch {
            unread.insert(root)
            report(access: error as? Reason ?? .system(EIO))
        }
    }

    /// Adds the new paths of folders that were moved. The old ones stay: a change of branch deletes a folder and makes it
    /// again.
    private func follow(_ inodes: Set<ino_t>) {
        for inode in inodes {
            if let folder = Disk.path(of: inode, near: root), names(of: folder, below: root) != nil { exceptions[folder] = inode }
        }
    }

    /// A rule file with exceptions is gone, for example after a change of branch. Nobody has seen what the rules above
    /// do without them, so those wait for a new approval.
    private func withdrawAboveLostExceptions() throws {
        guard !exceptions.isEmpty else { return }
        // A folder can be moved at the same time, also between two of these lines. Only in this order is it never lost.
        let inodes = Set(exceptions.values)
        for folder in exceptions.keys where (try? Disk.info(folder)?.kind != .folder) == true || realPath(folder).map({ $0 != folder }) == true {
            exceptions[folder] = nil   // a link to its new place is not it, nor is the way there through one
        }
        follow(inodes)
        let walker = try Walker(root: root)
        for folder in exceptions.keys {
            guard let files = walker.follow(folder)?.files else { continue }   // a rule matches it now, which can change again
            if files.last! != nil { continue }
            if let above = files.compactMap({ $0 }).last {
                do { try Disk.remove(Attribute.approved, from: above.path) } catch { continue }   // the next pass tries again
                exceptions[above.folder] = walker.inodes[above.folder]   // that file may go too, before anybody approves it
            }
            exceptions[folder] = nil
        }
    }

    /// Another folder at the same path is not the one the user chose.
    private func isStillThere() -> Bool {
        do {
            guard let info = try Disk.info(root), info.device == device, info.inode == inode else { return false }
            // A change of upper and lower case is a move too: events would come with the new spelling.
            return realPath(root).map { $0.utf8.elementsEqual(root.utf8) } ?? true
        } catch {
            return true   // not readable now, which is a different problem
        }
    }

    private func fence(_ items: [Item]) {
        for item in items where !isStopped {
            do {
                guard let done = try FenceCore.fence(item.path, in: root, exceptions: exceptions, unless: {
                    self.isStopped || !self.isStillThere()
                }) else { continue }
                reported = reported.filter { $0.path != done.path }
                handler(.fenced(done))
            } catch {
                let skipped = Skipped(item.path, in: root, error)
                // Perhaps a folder above is only in iCloud for a moment. One more look finds the item, or that folder.
                if !reported.contains(skipped) { pending[item.path] = false; schedule(after: 0.2) }
                report(skipped)
            }
        }
    }

    private func report(_ item: Skipped) {
        if reported.insert(item).inserted { handler(.skipped(item)) }
    }

    private func end() {
        stop()
        handler(.gone)
    }

    private func report(access reason: Reason?) {
        guard reason != access else { return }
        if reason != nil, !isStillThere() { return end() }   // it went away in the middle of this pass
        access = reason
        handler(.access(reason))
    }

    private func report(_ rules: Rules) {
        guard rules != told || isReviewDue else { return unsettled = nil }
        guard rules == unsettled else {
            unsettled = rules
            return schedule(after: 1)
        }
        unsettled = nil
        isReviewDue = false
        told = rules
        handler(.rules(waiting: rules.waiting, missing: rules.missing))
    }
}

/// Folder events of macOS (FSEvents).
private final class EventStream {
    struct Event: Sendable {
        let path: String
        let flags: Int
        /// Events were lost, or the watched folder or one above it was moved, deleted or made again.
        var changesEverything: Bool { flags & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 }
        var isFolder: Bool { flags & kFSEventStreamEventFlagItemIsDir != 0 }
        /// Dates or flags of a folder. Everything else has a sign of its own, also a change of who may read it.
        var changesOnlyDates: Bool { flags == kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemInodeMetaMod }
    }

    private final class Handler {
        let receive: @Sendable ([Event]) -> Void
        init(_ receive: @escaping @Sendable ([Event]) -> Void) { self.receive = receive }
    }

    private let stream: FSEventStreamRef
    private let lock = NSLock()
    private var runs = true
    var isRunning: Bool { lock.withLock { runs } }

    /// nil when macOS refuses. `receive` has to return at once, or events get lost.
    init?(root: String, receive: @escaping @Sendable ([Event]) -> Void) {
        // The stream lets go of the handler after its last callback.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(Handler(receive)).toOpaque(), retain: nil,
            release: { info in if let info { Unmanaged<Handler>.fromOpaque(info).release() } }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(nil, { _, info, _, paths, flags, _ in
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            Unmanaged<Handler>.fromOpaque(info!).takeUnretainedValue()
                .receive(paths.indices.map { Event(path: paths[$0], flags: Int(flags[$0])) })
        }, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(flags))
        else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "ifence.events"))
        if !FSEventStreamStart(stream) {
            stop()
            return nil
        }
    }

    deinit { stop() }

    func stop() {
        lock.withLock {
            guard runs else { return }
            runs = false
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
