import AppKit
import Testing
@testable import FinderAction

/// What Finder starts for "Keep Out of iCloud…". That Finder offers it at all, only a person can see.
@Suite struct FinderActionTests {
    /// What the program has done, in order. It works on threads of its own.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        var lines: [String] { lock.withLock { kept } }
        func add(_ line: String) { lock.withLock { kept.append(line) } }
    }

    /// Stands for Finder, which waits for the end.
    private final class Request: NSExtensionContext, @unchecked Sendable {
        let items: [Any], log: Log
        init(_ items: [Any], _ log: Log) { (self.items, self.log) = (items, log) }
        override var inputItems: [Any] { items }
        override func completeRequest(returningItems items: [Any]?, completionHandler: ((Bool) -> Void)? = nil) { log.add(items == nil ? "end" : "end with a list") }
        override func cancelRequest(withError error: Error) { log.add("failed: \(error.localizedDescription)") }
    }

    private func ask(with attachments: [NSItemProvider]?) async -> [String] {
        let log = Log(), item = NSExtensionItem(), action = FinderAction()
        item.attachments = attachments
        action.place = URL(fileURLWithPath: "/Applications/iFence.app/Contents/PlugIns/FinderAction.appex")
        action.open = { folders, app, _, done in
            log.add("open \(folders.map(\.path).sorted()) with \(app.path)")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { log.add("open now"); done?(nil, nil) }
        }
        action.beginRequest(with: Request(attachments == nil ? [] : [item], log))
        _ = await wait { log.lines.last?.hasPrefix("end") == true || log.lines.last?.hasPrefix("failed") == true }
        return log.lines
    }

    /// As Finder packs what is selected: one representation, of the type of the item, to be opened where it is. No address (`public.file-url`).
    private func packed(_ path: String, as type: String = "public.folder", options: NSItemProviderFileOptions = .openInPlace) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: options, visibility: .all) { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { done(URL(fileURLWithPath: path), true, nil) }   // from another process
            return nil
        }
        return provider
    }

    /// Finder deletes what is missing in a list that comes back, so there must be none, not even an empty one.
    @Test func handsTheFoldersToTheAppAroundIt() async {
        let temp = TempFolder(), folders = [temp.folder("งาน ใหม่"), temp.folder("Projects")], file = temp.file("งาน ใหม่/a.txt")
        let selected = folders.map { packed($0) } + [packed(file, as: "public.plain-text")]
        // Not before the app is there, or macOS could end this program too early.
        #expect(await ask(with: selected) == ["open \(folders.sorted()) with /Applications/iFence.app", "open now", "end"])
    }

    /// Finder shows that something is going on until it hears of the end. It can also ask when the selection does not fit, even without anything.
    /// An error at that moment ends this program with a crash.
    @Test func endsAlsoWithoutAFolder() async {
        let temp = TempFolder(), file = packed(temp.file("a.txt"), as: "public.plain-text"), onlyACopy = packed(temp.folder("Projects"), options: [])
        for attachments in [nil, [], [file], [onlyACopy]] { #expect(await ask(with: attachments) == ["end"]) }
    }
}
