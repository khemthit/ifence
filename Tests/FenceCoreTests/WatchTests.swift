import Foundation
import Testing
@testable import FenceCore

/// Collects what a watcher reports.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [FolderWatch.Event] = []
    func add(_ event: FolderWatch.Event) { lock.withLock { events.append(event) } }
    var all: [FolderWatch.Event] { lock.withLock { events } }
    var fenced: [String] { all.compactMap { if case .fenced(let item) = $0 { return item.name } else { return nil } } }
    var skipped: [String] { all.compactMap { if case .skipped(let item) = $0 { return "\(item.name) \(item.reason)" } else { return nil } } }
    var isGone: Bool { all.contains { if case .gone = $0 { return true } else { return false } } }
    /// Folders of the rule files that wait for the user, one list per report. The last word tells which ones are missing.
    var reports: [[String]] {
        all.compactMap { if case .rules(let waiting, let missing) = $0 { return waiting.map(\.folder) + (missing.map { ["\($0)"] } ?? []) } else { return nil } }
    }
    /// The same, but only where the list changed. Nothing waits at the start.
    var reviews: [[String]] { Array(reports.reduce(into: [[]]) { if $0.last != $1 { $0.append($1) } }.dropFirst()) }
    var access: [Reason?] { all.compactMap { if case .access(let reason) = $0 { return .some(reason) } else { return nil } } }
}

/// Polls, because the watcher works on its own time. Use with #require: a test that missed one step ends there.
private func wait(_ seconds: Double = 60, until isDone: () -> Bool) -> Bool {
    let end = Date() + seconds
    while !isDone() {
        if Date() > end { return false }
        usleep(20_000)
    }
    return true
}

@Suite struct WatchTests {
    let temp = TempFolder()
    private let seen = Recorder()

    private func watch(_ folder: String? = nil) throws -> FolderWatch {
        let watch = try FolderWatch(root: folder ?? temp.path) { [seen] in seen.add($0) }
        watch.rescan()
        return watch
    }

    private func approve(_ folder: String = "") throws {
        try #require(RuleFile.load(from: folder.isEmpty ? temp.path : temp[folder])).approve()
    }

    @Test func fencesANewFolderWithinFiveSeconds() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.folder("before/node_modules")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait(5) { temp.isFenced("before/node_modules") })   // was there before the start
        temp.folder("งาน/กี่/node_modules/a")
        try #require(wait(5) { temp.isFenced("งาน/กี่/node_modules") })
        #expect(temp.isUntouched("งาน/กี่/node_modules/a") && temp.isUntouched("งาน") && temp.isUntouched(""))
        try #require(wait { seen.fenced == ["before/node_modules", "งาน/กี่/node_modules"] })
    }

    /// The second item appears when the first look at the folder is over.
    @Test func missesNothingCreatedDuringTheStart() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.folder("before/node_modules")
        let during = temp["during/node_modules"]
        let watch = try FolderWatch(root: temp.path) { [seen] event in
            if case .fenced = event, seen.fenced.isEmpty { try? FileManager.default.createDirectory(atPath: during, withIntermediateDirectories: true) }
            seen.add(event)
        }
        defer { watch.stop() }
        watch.rescan()
        try #require(wait { seen.fenced == ["before/node_modules", "during/node_modules"] })
    }

    @Test func recordsOneItemForABigInstall() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        let watch = try watch()
        defer { watch.stop() }
        for package in 0..<150 {
            for file in 0..<20 { temp.file("app/node_modules/p\(package)/node_modules/lib/f\(file).js") }
        }
        try #require(wait { temp.isFenced("app/node_modules") })
        temp.folder("last/node_modules")   // handled after everything above
        try #require(wait { temp.isFenced("last/node_modules") })
        try #require(wait { seen.fenced == ["app/node_modules", "last/node_modules"] })
        #expect(temp.isUntouched("app/node_modules/p1/node_modules"))
    }

    @Test(arguments: [false, true]) func findsItemsInAFolderThatWasMovedIn(getsNewDates: Bool) throws {
        temp.file("watched/.icloudignore", "node_modules/\n"); try approve("watched")
        temp.folder("outside/project/deep/node_modules/a")
        let watch = try watch(temp["watched"])
        defer { watch.stop() }
        temp.folder("watched/x/node_modules")
        try #require(wait { temp.isFenced("watched/x/node_modules") })
        rename(temp["outside/project"], temp["watched/project"])
        if getsNewDates { utimes(temp["watched/project"], nil) }   // macOS may say both at once
        try #require(wait { temp.isFenced("watched/project/deep/node_modules") })
    }

    @Test func fencesAFolderThatWasDeletedAndMadeAgain() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.folder("node_modules")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { temp.isFenced("node_modules") })
        rmdir(temp["node_modules"])
        temp.folder("node_modules")   // a new folder never has the attributes of the old one
        try #require(wait { temp.isFenced("node_modules") })
        try #require(wait { seen.fenced == ["node_modules", "node_modules"] })
    }

    @Test func usesNoRulesThatAreNotApproved() throws {
        temp.file(".icloudignore", "node_modules/\n")
        temp.folder("node_modules")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reviews == [[temp.path]] })
        #expect(temp.isUntouched("node_modules") && seen.skipped.isEmpty)
        try approve()
        try #require(wait { temp.isFenced("node_modules") })
        try #require(wait { seen.reviews == [[temp.path], []] })
    }

    @Test func noticesARuleFileInOtherLetters() throws {
        temp.file(".iCloudIgnore", "node_modules/\n"); temp.folder("node_modules")
        guard try Disk.info(temp[".icloudignore"]) != nil else { return }   // this disk tells them apart
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reviews == [[temp.path]] })
        try approve()
        try #require(wait { temp.isFenced("node_modules") })
    }

    @Test func stopsUsingRulesAsSoonAsTheyChange() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.file("sub/.icloudignore", "!node_modules/\n"); try approve("sub")
        let watch = try watch()
        defer { watch.stop() }
        temp.folder("a/node_modules")
        try #require(wait { temp.isFenced("a/node_modules") })
        // The exception is gone from the file. The rules above would match now, but nobody has seen that yet.
        temp.file("sub/.icloudignore", "dist/\n")
        temp.folder("sub/node_modules"); temp.folder("sub/dist")
        try #require(wait { seen.reviews == [[temp["sub"]]] })
        temp.folder("b/node_modules")   // the other rules go on working, and this comes after sub
        try #require(wait { temp.isFenced("b/node_modules") })
        #expect(temp.isUntouched("sub/node_modules") && temp.isUntouched("sub/dist"))
        #expect(temp.isFenced("a/node_modules"))
        try approve("sub")
        try #require(wait { temp.isFenced("sub/node_modules") && temp.isFenced("sub/dist") })
        try #require(wait { seen.reviews == [[temp["sub"]], []] })
    }

    /// They may have had exceptions, so they protect their folder also when they are gone. Until macOS 13, the second name
    /// was left behind when only iCloud had them.
    @Test(arguments: [".icloudignore", "..icloudignore.icloud"]) func rulesThatNobodyCouldReadProtectUntilTheNextApproval(name: String) throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.folder("a/node_modules"); temp.file("a/" + name); temp.evict("a/" + name)
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reviews == [[temp["a"]]] })
        #expect(temp.isUntouched("a/node_modules"))
        unlink(temp["a/" + name])
        try #require(wait { seen.reviews == [[temp["a"]], [temp.path]] })
        #expect(temp.isUntouched("a/node_modules"))
        try approve()
        try #require(wait { temp.isFenced("a/node_modules") })
    }

    /// While a program saves the rules, they look unapproved for a moment. Nobody has to be called for that.
    @Test func reportsOnlyChangesThatLast() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        let name = "local.ifence.approved", approval = try #require(temp.attribute(name, ".icloudignore"))
        let watch = try watch()
        defer { watch.stop() }
        removexattr(temp[".icloudignore"], name, 0)
        watch.rescan()
        usleep(300_000)
        setxattr(temp[".icloudignore"], name, approval, approval.utf8.count, 0, 0)
        temp.folder("app/node_modules")
        try #require(wait { temp.isFenced("app/node_modules") })
        usleep(1_500_000)
        #expect(seen.reviews.isEmpty)
        temp.file(".icloudignore", "dist/\n")
        try #require(wait { seen.reviews == [[temp.path]] })
    }

    /// A change of branch can do that. Nobody has seen what the rules above do without the exceptions, so the next file
    /// above waits, and with it everything in its folder.
    @Test func exceptionsThatAreGoneProtectUntilTheNextApproval() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        temp.file("web/.icloudignore", "dist/\n"); try approve("web")
        temp.file("web/site/.icloudignore", "!build/\n"); try approve("web/site"); temp.folder("web/site/build")
        temp.file("old/.icloudignore", "!build/\n"); try approve("old"); temp.folder("old/build")
        temp.file("plain/.icloudignore", "dist/\n"); try approve("plain")
        let watch = try watch()
        defer { watch.stop() }
        temp.folder("a/build")
        try #require(wait { temp.isFenced("a/build") })
        unlink(temp["plain/.icloudignore"])   // protected nothing
        rename(temp["old"], temp[".Trash"])   // went with everything it protected
        usleep(1_500_000)
        temp.folder("old/build")   // a new one, which nobody has protected
        try #require(wait { temp.isFenced("old/build") } && seen.reviews.isEmpty)
        unlink(temp["web/site/.icloudignore"])
        try #require(wait { seen.reviews == [[temp["web"]]] })
        #expect(temp.isUntouched("web/site/build"))
        try approve("web")
        try #require(wait { temp.isFenced("web/site/build") })
        try #require(wait { seen.reviews == [[temp["web"]], []] })
    }

    /// Nobody was watching. But whoever starts the watch knows which lists had some.
    @Test func exceptionsThatWentBeforeTheStartProtectAsWell() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        for folder in ["web", "lib"] { temp.file(folder + "/.icloudignore", "!build/\n"); try approve(folder); temp.folder(folder + "/build") }
        unlink(temp["web/.icloudignore"])
        let watch = try FolderWatch(root: temp.path) { [seen] in seen.add($0) }
        defer { watch.stop() }
        watch.remember(["web", "lib", "gone"].map { temp[$0] })
        watch.rescan()
        try #require(wait { seen.reviews == [[temp.path]] })
        #expect(temp.isUntouched("web/build"))
        try approve()
        try #require(wait { temp.isFenced("web/build") })
        #expect(temp.isUntouched("lib/build"))
    }

    /// Nobody looks in between, and the folder is not where it was.
    @Test(arguments: [true, false]) func exceptionsThatGoWithARenameStillProtect(isRenamedFirst: Bool) throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        temp.file("งาน/web/.icloudignore", "!build/\n"); try approve("งาน/web"); temp.folder("งาน/web/build")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports == [[]] })
        if !isRenamedFirst { unlink(temp["งาน/web/.icloudignore"]) }
        rename(temp["งาน"], temp["กี่"])
        if isRenamedFirst { unlink(temp["กี่/web/.icloudignore"]) }
        try #require(wait { seen.reviews == [[temp.path]] })
        #expect(temp.isUntouched("กี่/web/build"))
    }

    /// Written, and deleted before anybody approved them.
    @Test func exceptionsThatNeverCountedProtectAsWell() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        temp.file("web/.icloudignore", "!build/\n"); temp.folder("web/build")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reviews == [[temp["web"]]] })
        unlink(temp["web/.icloudignore"])
        try #require(wait { seen.reviews == [[temp["web"]], [temp.path]] })
        #expect(temp.isUntouched("web/build"))
    }

    /// The file above goes as well, before anybody has approved it without the exceptions.
    @Test func aSecondLossBeforeTheApprovalProtectsAsWell() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        temp.file("web/.icloudignore", "dist/\n"); try approve("web")
        temp.file("web/site/.icloudignore", "!build/\n"); try approve("web/site"); temp.folder("web/site/build")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports == [[]] })
        unlink(temp["web/site/.icloudignore"])
        try #require(wait { seen.reviews == [[temp["web"]]] })
        unlink(temp["web/.icloudignore"])
        try #require(wait { seen.reviews.count == 2 })
        #expect(seen.reviews.last == [temp.path] && temp.isUntouched("web/site/build"))
    }

    /// While a rule matches the folder, nobody looks for the exceptions in it. Taking the rule out again brings the old
    /// approval back, because the content is the same as before.
    @Test func exceptionsThatGoWhileARuleMatchesTheirFolderStillProtect() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        temp.file("web/.icloudignore", "!build/\n"); try approve("web"); temp.folder("web/build")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports == [[]] })
        temp.file(".icloudignore", "build/\nweb/\n")
        try #require(wait { seen.reports.count == 2 })
        unlink(temp["web/.icloudignore"])
        try #require(wait { seen.reports.count == 3 })
        temp.file(".icloudignore", "build/\n")
        try #require(wait { seen.reports.count == 4 })
        #expect(seen.reports.last == [temp.path] && temp.isUntouched("web/build"))
    }

    /// The approval above cannot be withdrawn: one file is locked, the other one is only in iCloud. What was protected
    /// stays protected, and everything else goes on.
    @Test func exceptionsThatAreGoneProtectBelowRulesThatCannotBeChanged() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        temp.file("web/.icloudignore", "!build/\n"); try approve("web"); temp.folder("web/build")
        temp.file("app/.icloudignore", "dist/\n"); try approve("app")
        temp.file("app/site/.icloudignore", "!build/\n"); try approve("app/site"); temp.folder("app/site/build")
        chmod(temp[".icloudignore"], 0o400)
        let watch = try watch()
        defer { watch.stop() }
        temp.folder("a/build")
        try #require(wait { temp.isFenced("a/build") })
        rename(temp["app/.icloudignore"], temp["app/..icloudignore.icloud"])
        try #require(wait { seen.reviews == [[temp["app"]]] })
        unlink(temp["web/.icloudignore"]); unlink(temp["app/site/.icloudignore"])
        try #require(wait { seen.skipped == ["web/build exceptionsGone"] })
        temp.folder("b/build")
        try #require(wait { temp.isFenced("b/build") })
        #expect(temp.isUntouched("web/build") && temp.isUntouched("app/site/build") && seen.access.isEmpty)
        chmod(temp[".icloudignore"], 0o600)
        watch.rescan()
        try #require(wait { seen.reviews.last?.contains(temp.path) == true })
        try approve()
        try #require(wait { temp.isFenced("web/build") })
        #expect(temp.isUntouched("app/site/build"))
    }

    /// The search takes longer than the look for lost exceptions before it. They go in one of both.
    @Test(arguments: ["web", "new"], [3_000, 30_000] as [UInt32]) func exceptionsThatGoDuringALookStillProtect(name: String, delay: UInt32) throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        for number in 0..<1500 { temp.folder("\(number)/src") }
        let folders = (0..<20).map { "\($0 * 70)/" }
        for folder in folders { temp.file(folder + "web/.icloudignore", "!build/\n"); try approve(folder + "web"); temp.folder(folder + "web/build") }
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { !seen.reports.isEmpty })
        watch.rescan()
        usleep(delay)
        for folder in folders { unlink(temp[folder + "web/.icloudignore"]); rename(temp[folder + "web"], temp[folder + name]) }
        try #require(wait { seen.reviews == [[temp.path]] })
        #expect(folders.filter { temp.isFenced($0 + name + "/build") } == [])
    }

    /// However quickly somebody approves the rules again, nobody has to do it twice, whatever stands at the old place now.
    @Test(arguments: ["nothing", "link", "file", "folder", "link further up"]) func exceptionsThatGoWithAMoveWithdrawTheApprovalOnce(left: String) throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        let folders = (0..<12).map(String.init), isFurtherUp = left == "link further up"
        for folder in folders { temp.file(folder + "/web/.icloudignore", "!build/\n"); try approve(folder + "/web"); temp.folder(folder + "/web/build") }
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { !seen.reports.isEmpty })
        watch.queue.sync {   // so the watch sees all of it at once, however slow the Mac is
            for folder in folders {
                unlink(temp[folder + "/web/.icloudignore"])
                if isFurtherUp { rename(temp[folder], temp["new" + folder]) } else { rename(temp[folder + "/web"], temp[folder + "/new"]) }
                switch left {
                case "link": temp.link(folder + "/web", to: "new")
                case "file": temp.file(folder + "/web")
                case "folder": temp.folder(folder + "/web")
                case "link further up": temp.link(folder, to: "new" + folder)
                default: break
                }
            }
        }
        try #require(wait { RuleFile.load(from: temp.path)?.state == .notApproved })
        watch.queue.sync { }   // until this look is over, which withdraws it for each of the folders. The next one comes a second later
        try approve()
        try #require(wait { folders.allSatisfy { temp.isFenced(isFurtherUp ? "new\($0)/web/build" : $0 + "/new/build") } })
    }

    /// Another folder with exceptions takes the place of the first one, in the middle of a search that comes there last.
    @Test func exceptionsOfAReplacedFolderStillProtect() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        for number in 0..<3000 { temp.folder("\(number)/src") }
        let last = try #require(try Disk.list(temp.path).first { $0.kind == .folder }).name + "/"
        temp.file(last + "web/.icloudignore", "!build/\n"); try approve(last + "web"); temp.folder(last + "web/build")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { !seen.reports.isEmpty })
        watch.rescan()
        usleep(30_000)
        unlink(temp[last + "web/.icloudignore"]); rename(temp[last + "web"], temp[last + "old"])
        temp.file(last + "web/.icloudignore", "!build/\n"); try approve(last + "web")
        try #require(wait { seen.reviews.last == [temp.path] })   // on a slow Mac, the new list is seen before it is approved
        #expect(temp.isUntouched(last + "old/build"))
    }

    /// They go after the look, while the items that it found are fenced one by one.
    @Test func exceptionsThatGoBetweenTwoItemsStillProtect() throws {
        temp.file(".icloudignore", "build/\ndist/\n"); try approve()
        temp.file("web/.icloudignore", "!build/\n"); try approve("web"); temp.folder("web/dist")
        temp.folder("a/dist")
        let exceptions = temp["web/.icloudignore"]
        let watch = try FolderWatch(root: temp.path) { [seen] event in
            if case .fenced = event { unlink(exceptions) }
            seen.add(event)
        }
        defer { watch.stop() }
        watch.rescan()
        try #require(wait { seen.reviews == [[temp.path]] })
        #expect(seen.fenced == ["a/dist"] && seen.skipped == ["web/dist exceptionsGone"] && temp.isUntouched("web/dist"))
    }

    /// The user has approved the rules without them.
    @Test func exceptionsThatWereTakenOutProtectNothing() throws {
        temp.file(".icloudignore", "build/\n"); try approve()
        temp.file("web/.icloudignore", "!build/\n"); try approve("web")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports == [[]] })
        temp.file("web/.icloudignore", "dist/\n"); try approve("web")
        try #require(wait { seen.reports == [[], []] })
        unlink(temp["web/.icloudignore"])
        try #require(wait { seen.reports.count == 3 })
        temp.folder("web/build")
        try #require(wait { temp.isFenced("web/build") } && seen.reviews.isEmpty)
    }

    /// Whatever else happens meanwhile. No event names the file when its folder goes.
    @Test func newRulesWaitUntilTheyAreApprovedOrGone() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports == [[]] })
        temp.file("new/.icloudignore", "dist/\n")
        try #require(wait { seen.reviews == [[temp["new"]]] })
        temp.folder("a/node_modules")
        try #require(wait { temp.isFenced("a/node_modules") })
        usleep(1_500_000)
        #expect(seen.reviews == [[temp["new"]]])
        rename(temp["new"], temp[".Trash"])
        try #require(wait { seen.reviews == [[temp["new"]], []] })
    }

    /// The user may have approved the rules in between, so even the same list can be news.
    @Test func tellsAgainWhatWaitsAfterARuleFileWasTouched() throws {
        temp.file(".icloudignore", "node_modules/\n")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports.last == [temp.path] })
        let before = seen.reports.count
        try approve()
        unlink(temp[".icloudignore"]); temp.file(".icloudignore", "node_modules/\n")   // a new file has no approval
        try #require(wait { seen.reports.count > before && seen.reports.last == [temp.path] })
        #expect(seen.reviews == [[temp.path]])
    }

    /// Rules further down do not make up for those of the folder itself.
    @Test func tellsWhenTheMainRulesAreMissing() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.file("sub/.icloudignore", "dist/\n"); try approve("sub")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports == [[]] })   // tells once at the start, also that nothing waits
        unlink(temp["sub/.icloudignore"])
        try #require(wait { seen.reports == [[], []] })
        unlink(temp[".icloudignore"])
        try #require(wait { seen.reports.last == ["all"] })
        temp.file("sub/.icloudignore", "dist/\n")
        try #require(wait { seen.reports.last == [temp["sub"], "main"] })
        temp.file(".icloudignore", "node_modules/\n")
        try #require(wait { seen.reports.last == [temp.path, temp["sub"]] })
    }

    /// Nothing that counted is lost with the first one, and the second one never lay in the folder itself.
    @Test func onlyApprovedRulesOfTheFolderItselfGoMissing() throws {
        temp.file(".icloudignore", "node_modules/\n")
        temp.file("a/.icloudignore", "dist/\n"); try approve("a")
        temp.file("b/.icloudignore", "dist/\n"); try approve("b")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reports == [[temp.path]] })
        unlink(temp[".icloudignore"])
        try #require(wait { seen.reports == [[temp.path], []] })
        unlink(temp["a/.icloudignore"])
        try #require(wait { seen.reports == [[temp.path], [], []] })
    }

    /// No event names the rule file when its folder is moved to the Trash, or when nobody may look into it.
    @Test(arguments: [true, false]) func tellsWhenTheLastRulesLeaveWithTheirFolder(isMoved: Bool) throws {
        temp.file("root/app/.icloudignore", "dist/\n"); try approve("root/app")
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        try #require(wait { seen.reports == [[]] })
        defer { chmod(temp["root/app"], 0o700) }
        if isMoved { rename(temp["root/app"], temp["elsewhere"]) } else { chmod(temp["root/app"], 0) }
        try #require(wait { seen.reports == [[], ["all"]] })
        if isMoved { rename(temp["elsewhere"], temp["root/app"]) } else { chmod(temp["root/app"], 0o700) }   // still approved
        try #require(wait { seen.reports == [[], ["all"], []] })
        temp.folder("root/app/dist")
        try #require(wait { temp.isFenced("root/app/dist") })
    }

    /// The disk goes on finding such a folder under its old name.
    @Test func listsAFolderWithNewCaseOnce() throws {
        temp.file("App/.icloudignore", "dist/\n")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.reviews == [[temp["App"]]] })
        rename(temp["App"], temp["app"])
        try #require(wait { seen.reviews.count > 1 })
        #expect(seen.reviews == [[temp["App"]], [temp["app"]]])
    }

    @Test func fencesNothingBeforeTheFirstRescan() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        let watch = try FolderWatch(root: temp.path) { [seen] in seen.add($0) }
        defer { watch.stop() }
        temp.folder("node_modules")
        usleep(1_000_000)
        #expect(temp.isUntouched("node_modules") && seen.all.isEmpty)
        watch.rescan()
        try #require(wait { temp.isFenced("node_modules") })
    }

    @Test func reportsOnceWhatItCannotFenceAndGoesOn() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        for number in 0..<8 { temp.folder("\(number)/node_modules") }
        for number in [1, 3, 5] { chmod(temp["\(number)/node_modules"], 0o555) }
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { [0, 2, 4, 6, 7].allSatisfy { temp.isFenced("\($0)/node_modules") } })
        watch.rescan()
        temp.folder("later/node_modules")
        try #require(wait { temp.isFenced("later/node_modules") })
        #expect(seen.skipped.sorted() == [1, 3, 5].map { "\($0)/node_modules noPermission" })
        chmod(temp["1/node_modules"], 0o755)
        try #require(wait { temp.isFenced("1/node_modules") })
    }

    @Test func leavesSyncAgainInPlace() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.folder("app3/node_modules/a/node_modules")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { temp.isFenced("app3/node_modules") })
        let item = try #require(try Scan(of: temp.path).fenced.first)
        try SyncAgain(item, in: temp.path).perform()
        temp.folder("app3/node_modules/b"); temp.folder("app4/node_modules")
        try #require(wait { temp.isFenced("app4/node_modules") })
        watch.rescan()
        temp.folder("app5/node_modules")
        try #require(wait { temp.isFenced("app5/node_modules") })
        #expect(temp.isUntouched("app3/node_modules") && temp.isUntouched("app3/node_modules/a/node_modules"))
        #expect(seen.reviews.isEmpty)
    }

    @Test func waitsForAnIncompleteItemAndFencesItLater() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        temp.file("app/node_modules/deep/.x.icloud")
        let watch = try watch()
        defer { watch.stop() }
        try #require(wait { seen.skipped == ["app/node_modules notDownloaded"] })
        #expect(temp.isUntouched("app/node_modules"))
        rename(temp["app/node_modules/deep/.x.icloud"], temp["app/node_modules/deep/x"])
        try #require(wait { temp.isFenced("app/node_modules") })
        #expect(seen.skipped.count == 1)
    }

    /// When a big folder has left iCloud, the ones above it get new dates every few seconds, for hours. A look at everything in them
    /// each time would keep the Mac busy. The sign of a look: it fences a file that has lost its second name since the last one.
    @Test(arguments: [false, true]) func looksIntoNoFolderForItsDates(wasOnlyInICloud: Bool) throws {
        temp.file("root/.icloudignore", "*.bin\nnode_modules/\n"); try approve("root")
        temp.file("new/a/b/1.bin"); link(temp["new/a/b/1.bin"], temp["1"])
        temp.file("root/b/2.bin"); link(temp["root/b/2.bin"], temp["2"])
        temp.folder("new/a/node_modules")
        if wasOnlyInICloud { temp.evict("new/a") }
        rename(temp["new"], temp["root/x"])   // for some seconds macOS calls a folder new, but not one that came inside another
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        try #require(wait { !seen.all.isEmpty })   // the first look is over
        lchflags(temp["root/x/a"], 0)
        try #require(wait { temp.isFenced("root/x/a/node_modules") })
        /// macOS tells everything in order, so the watch has seen to what happened before as well.
        func catchUp(with folder: String) throws {
            temp.folder(folder + "/node_modules")
            try #require(wait { temp.isFenced(folder + "/node_modules") })
            watch.queue.sync { }
        }
        try catchUp(with: "root/c")
        unlink(temp["1"]); unlink(temp["2"])   // the watch hears of nothing outside
        utimes(temp["root/x/a"], nil)
        try catchUp(with: "root/d")
        // Both are fenced when macOS has lost events, because the watch then looks at everything.
        #expect(temp.isUntouched("root/x/a/b/1.bin") || temp.isFenced("root/b/2.bin"))
        watch.rescan()
        try #require(wait { temp.isFenced("root/x/a/b/1.bin") })
    }

    /// macOS says no more about it than about new dates. The first case is the watched folder itself.
    @Test(arguments: ["here/root", "here/root/a"]) func looksIntoAFolderThatWasOnlyInICloud(name: String) throws {
        temp.file("new/root/.icloudignore", "node_modules/\n"); try approve("new/root")
        temp.folder("new/root/a/b/node_modules")
        rename(temp["new"], temp["here"])   // as above
        temp.evict(name)
        let watch = try watch(temp["here/root"])
        defer { watch.stop() }
        try #require(wait { !seen.all.isEmpty })   // the first look is over
        lchflags(temp[name], 0)
        try #require(wait { temp.isFenced("here/root/a/b/node_modules") })
        #expect(seen.access == (name == "here/root" ? [.notDownloaded, nil] : []))
    }

    /// The folder above is only in iCloud for a moment while the watch is at work, and back before its next look.
    @Test(arguments: ["here/root", "here/root/a"]) func triesAgainWhenTheFolderAboveWasGoneForAMoment(name: String) throws {
        temp.file("new/root/.icloudignore", "node_modules/\n"); try approve("new/root")
        temp.folder("new/root/a/1/node_modules"); temp.folder("new/root/a/2/node_modules")
        rename(temp["new"], temp["here"])   // as above
        let folder = temp[name]
        let watch = try FolderWatch(root: temp["here/root"]) { [seen] event in
            if case .fenced = event, seen.fenced.isEmpty { lchflags(folder, UInt32(UF_NODUMP)) }
            if case .skipped = event { lchflags(folder, 0) }
            seen.add(event)
        }
        defer { watch.stop() }
        watch.rescan()
        try #require(wait { seen.fenced.count == 2 })
        #expect(seen.skipped.count == 1)
    }

    /// Otherwise one folder that is not fully downloaded would keep the Mac busy.
    @Test func comesToRestWhenSomethingCannotBeFenced() throws {
        temp.file("root/.icloudignore", "node_modules/\n"); try approve("root")
        temp.file("root/a/node_modules/1"); temp.evict("root/a/node_modules/1")
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        try #require(wait { !seen.skipped.isEmpty })
        try #require(wait { watch.queue.sync { watch.nextPass == nil } })
    }

    @Test func endsWhenTheFolderIsMovedAndTouchesNoOther() throws {
        temp.file("root/.icloudignore", "node_modules/\n"); try approve("root")
        temp.folder("other/node_modules")
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        temp.folder("root/a/node_modules")
        try #require(wait { temp.isFenced("root/a/node_modules") })
        rename(temp["root"], temp["moved"])
        try #require(wait { seen.isGone })
        temp.folder("moved/b/node_modules")
        temp.file("root/.icloudignore", "node_modules/\n"); try approve("root"); temp.folder("root/node_modules")
        watch.rescan()
        usleep(1_500_000)
        #expect(temp.isUntouched("moved/b/node_modules") && temp.isUntouched("root/node_modules"))
        #expect(seen.all.filter { if case .gone = $0 { return true } else { return false } }.count == 1)
    }

    /// Then any step of the look can fail, and that must not pass for a folder that cannot be read.
    @Test func aFolderThatDisappearsWhileItIsLookedAtIsGone() throws {
        temp.file("root/.icloudignore", String(repeating: "node_modules/\n", count: 100_000))   // takes a while to read
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        usleep(20_000)
        rename(temp["root"], temp["moved"])
        try #require(wait { !seen.all.isEmpty })
        usleep(500_000)
        #expect(seen.all.count == 1 && seen.isGone, "\(seen.all)")
    }

    /// Events come with the new spelling from then on.
    @Test func aChangeOfCaseIsAMoveToo() throws {
        temp.file("root/.icloudignore", "node_modules/\n"); try approve("root")
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        try #require(wait { !seen.reports.isEmpty })
        rename(temp["root"], temp["Root"])
        try #require(wait { seen.isGone })
    }

    @Test func aMoveOfAFolderAboveCountsAsWell() throws {
        temp.file("above/root/.icloudignore", "node_modules/\n"); try approve("above/root")
        let watch = try watch(temp["above/root"])
        defer { watch.stop() }
        try #require(wait { !seen.reports.isEmpty })   // the start is over, so only an event can tell
        rename(temp["above"], temp["moved"])
        try #require(wait { seen.isGone })
    }

    @Test func noticesAnotherFolderInItsPlace() throws {
        temp.file("root/.icloudignore", "node_modules/\n"); try approve("root")
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        temp.file("new/.icloudignore", "node_modules/\n"); try approve("new"); temp.folder("new/node_modules")
        rename(temp["root"], temp["old"]); rename(temp["new"], temp["root"])
        try #require(wait { seen.isGone })
        #expect(temp.isUntouched("root/node_modules"))
    }

    @Test func fencesNothingAfterStop() throws {
        temp.file(".icloudignore", "node_modules/\n"); try approve()
        let watch = try watch()
        temp.folder("a/node_modules")
        try #require(wait { temp.isFenced("a/node_modules") })
        watch.stop()
        temp.folder("b/node_modules")
        watch.rescan()
        usleep(1_000_000)
        #expect(temp.isUntouched("b/node_modules"))
    }

    @Test func reportsAFolderItMayNotReadAndRecovers() throws {
        temp.file("root/.icloudignore", "node_modules/\n"); try approve("root"); temp.folder("root/node_modules")
        chmod(temp["root/.icloudignore"], 0); chmod(temp["root"], 0o300)
        defer { chmod(temp["root"], 0o700) }
        let watch = try watch(temp["root"])
        defer { watch.stop() }
        try #require(wait { seen.access == [.noPermission] })
        #expect(seen.reviews.isEmpty)   // one cause, one report
        chmod(temp["root"], 0o700); chmod(temp["root/.icloudignore"], 0o600)
        watch.rescan()
        try #require(wait { temp.isFenced("root/node_modules") })
        try #require(wait { seen.access == [.noPermission, nil] })
    }

    @Test func refusesAFolderThatIsNotThere() {
        #expect(throws: Reason.vanished) { try watch(temp["nothing"]) }
    }
}
