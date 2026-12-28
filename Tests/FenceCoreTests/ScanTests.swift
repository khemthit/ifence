import Foundation
import Testing
@testable import FenceCore

@Suite struct ScanTests {
    let temp = TempFolder()

    /// What is out of iCloud already does not leave it once more.
    @Test func whatIsOutAlreadyIsNotCounted() throws {
        temp.file(".icloudignore", "/web/\n"); temp.file("web/film.mov", "123"); temp.file("web/node_modules/a", "12345"); temp.fence("web/node_modules", at: "2026-01-01T00:00:00Z")
        #expect(try Scan(of: temp.path).matched.map(\.size) == [3])
        try Disk.remove(Attribute.ignore, from: temp["web/node_modules"])
        #expect(try Scan(of: temp.path).matched.map(\.size) == [8])
    }

    func scan(draft: String = "") throws -> Scan { try Scan(of: temp.path, draft: draft) }

    @Test func findsTheTopmostMatchWithItsSizeAndRule() throws {
        temp.file(".icloudignore", "# mine\nnode_modules/\n*.log\n")
        temp.file("app/node_modules/a/index.js", String(repeating: "x", count: 700))
        temp.file("app/node_modules/a/node_modules/b.js", String(repeating: "x", count: 300))
        temp.file("app/src/main.js")
        temp.file("app/debug.LOG", "12345")
        let found = try scan()
        #expect(found.matched.map(\.name) == ["app/debug.LOG", "app/node_modules"])
        #expect(found.matched.map(\.size) == [5, 1000])
        #expect(found.matched.map(\.isFolder) == [false, true])
        #expect(found.matched.last?.path == temp["app/node_modules"] && found.matched.last?.fencedAt == nil)
        #expect(found.matched.last?.rule == Match(file: temp[".icloudignore"], line: 2, text: "node_modules/"))
        #expect(found.fenced.isEmpty && found.skipped.isEmpty && found.unread.isEmpty)
        #expect(found.ruleFiles.map(\.state) == [.notApproved])
    }

    @Test func rulesInSubfoldersWinOverTheirParents() throws {
        temp.file(".icloudignore", "build/\n")
        temp.file("a/.icloudignore", "!build/\n/dist\n")
        for folder in ["build", "a/build", "a/dist", "a/b/dist", "a/b/build", "b/build"] { temp.folder(folder) }
        #expect(try scan().matched.map(\.name) == ["a/dist", "b/build", "build"])
        #expect(try scan().ruleFiles.map(\.folder).sorted() == [temp.path, temp["a"]])
    }

    /// Below a rule file that cannot be read, no other one counts.
    @Test(arguments: [("", false), ("web", true), ("web/app", true)]) func knowsWhetherAnyRuleCanWork(unreadable: String, isUsable: Bool) throws {
        for folder in ["", "web/", "web/app/"] { temp.file(folder + ".icloudignore", "dist/\n") }
        temp.evict(unreadable + (unreadable.isEmpty ? "" : "/") + ".icloudignore")
        #expect(try scan().hasUsableRules == isUsable)
        #expect(try Scan(of: temp["web"]).hasUsableRules == (unreadable != "web"))
        temp.file("other/.icloudignore", "# remark\n!dist/\n")   // an exception alone fences nothing
        #expect(try !Scan(of: temp["other"]).hasUsableRules)
    }

    @Test func looksAtNothingInsideAFencedFolder() throws {
        temp.file(".icloudignore", "node_modules/\ndist/\n")
        temp.file("node_modules/dist/a", "1234")
        temp.file("node_modules/.icloudignore", "x\n")
        temp.fence("node_modules", at: "2026-12-26T03:03:00Z")
        let found = try scan()
        #expect(found.matched.isEmpty && found.ruleFiles.count == 1)
        #expect(found.fenced.map(\.name) == ["node_modules"] && found.fenced.first?.size == 6)
        #expect(found.fenced.first?.rule?.line == 1)
        #expect(found.fenced.first?.fencedAt == Date(timeIntervalSince1970: 1_798_254_180))
    }

    @Test func showsFencedItemsThatNoRuleMatches() throws {
        temp.fence("old", at: "written by another version")
        let found = try scan()
        #expect(found.fenced.map(\.name) == ["old"] && found.fenced.first?.rule == nil)
        #expect(found.fenced.first?.fencedAt == nil)
    }

    /// Whichever list decides about it. An exception can be about something that is out all the same.
    @Test func knowsWhetherALineIsAboutSomethingThatIsOutAlready() throws {
        temp.file(".icloudignore", "cache/\n*.log\n"); temp.file("api/.icloudignore", "dist/\n")
        for folder in ["web/cache", "api/dist", "\u{0E34}x/cache", "build"] { temp.folder(folder) }
        temp.file("a.log")
        #expect(try !scan().isOutAlready(["cache/"]))
        _ = try scan().apply()
        let found = try scan()
        for line in ["dist/", "!*.LOG", "/web/cache/", "!/\u{0E34}x/cache/", "c*"] { #expect(found.isOutAlready(["nothing", line]), "\(line)") }
        for line in ["build/", "/cache/", "a.log/", "#a.log", ""] { #expect(!found.isOutAlready([line]), "\(line)") }
    }

    /// Only when that is sure: whatever a look does not show in full can hide something.
    @Test func knowsWhenThereIsNothingForALine() throws {
        temp.file(".icloudignore", "cache/\n*.log\nlink\n"); temp.folder("web/cache"); temp.file("a.log"); temp.link("link", to: "/nowhere")
        for line in ["dist/", "a.log/", "/cache/"] { #expect(try scan().hasNothing(for: [line]), "\(line)") }
        for line in ["cache/", "*.LOG", "!/web/cache/", "link"] { #expect(try !scan().hasNothing(for: ["dist/", line]), "\(line)") }
        _ = try scan().apply()
        #expect(try !scan().hasNothing(for: ["cache/"]) && scan().hasNothing(for: ["dist/"]))
        temp.file("api/.icloudignore", "!/dist/\n")
        #expect(try !scan().hasNothing(for: ["dist/"]))
        temp.file("api/.icloudignore", "build/\n")
        #expect(try scan().hasNothing(for: ["dist/"]))
        temp.folder("far"); temp.evict("far")
        #expect(try !scan().hasNothing(for: ["dist/"]))
    }

    /// Whoever lets one item go on syncing has to find it again, beside the others of its rule.
    @Test func showsWhatAnExceptionKeepsInICloud() throws {
        temp.file("a/node_modules/x/node_modules/b", "12345"); temp.file("d/x.zip", "123"); temp.file("api/cache/y", "1234")
        for folder in ["b/node_modules", "c/node_modules", "e/node_modules", "f"] { temp.folder(folder) }
        temp.file(".icloudignore", "*.zip\nnode_modules/\n!/a/node_modules/**\n!/a/node_modules/\n!/d/x.zip\n!/c/**\n!/e/\n!/f/\n!/gone/\n")
        temp.file("api/.icloudignore", "cache/\n!/cache/**\n!/cache/\n")
        let found = try scan()
        // Not what lies in one of them, nor what an exception for something bigger covers, nor what no rule matches anyway.
        #expect(found.excepted.map(\.name) == ["a/node_modules", "api/cache", "d/x.zip"] && found.excepted.map(\.size) == [5, 4, 3])
        #expect(found.excepted.map { $0.rule?.text } == ["node_modules/", "cache/", "*.zip"] && found.excepted.map(\.isFolder) == [true, true, false])
        #expect(found.matched.map(\.name) == ["b/node_modules", "e/node_modules"] && found.fenced.isEmpty)
        let file = try #require(found.original)
        #expect(found.items(of: file)["node_modules/"]?.map(\.name) == ["a/node_modules", "b/node_modules", "e/node_modules"])
        temp.file(".icloudignore", "!/b/node_modules/\nnode_modules/\n")   // a later rule wins
        #expect(try scan().excepted.map(\.name) == ["api/cache"])
    }

    @Test func skipsAndNamesTheReason() throws {
        temp.file(".icloudignore", "node_modules/\n")
        let elsewhere = TempFolder()
        elsewhere.file("node_modules/a")
        temp.folder("link"); temp.link("link/node_modules", to: elsewhere["node_modules"])
        temp.link("way-out", to: elsewhere.path)
        temp.file("evicted/node_modules/a/.x.icloud")
        temp.file("gone/.node_modules.icloud")
        temp.folder("other/node_modules")
        try Disk.set(Attribute.ignore, to: "1", on: temp["other/node_modules"])
        temp.folder("locked/node_modules/secret"); chmod(temp["locked/node_modules/secret"], 0)
        temp.folder("closed"); chmod(temp["closed"], 0)
        defer { chmod(temp["locked/node_modules/secret"], 0o700); chmod(temp["closed"], 0o700) }
        temp.folder("fine/node_modules")
        let found = try scan()
        #expect(found.matched.map(\.name) == ["fine/node_modules"])
        #expect(found.skipped.map { "\($0.name) \($0.reason)" } == [
            "evicted/node_modules notDownloaded", "gone/node_modules notDownloaded", "link/node_modules link",
            "locked/node_modules noPermission", "other/node_modules ignoredByOther",
        ])
        #expect(found.unread.map { "\($0.name) \($0.reason)" } == ["closed noPermission"])
    }

    /// Fencing it would take the only complete copy out of iCloud, and opening it would download it.
    @Test func leavesAloneWhatIsOnlyInICloud() throws {
        temp.file(".icloudignore", "node_modules/\n*.log\n")
        temp.folder("itself/node_modules"); temp.evict("itself/node_modules")
        temp.file("file/node_modules/deep/x"); temp.evict("file/node_modules/deep/x")
        temp.file("folder/node_modules/deep/x"); temp.evict("folder/node_modules/deep")
        temp.file("x.log"); temp.evict("x.log")
        temp.file("above/.icloudignore", "a/\n"); temp.folder("above/node_modules"); temp.evict("above")
        temp.folder("here/node_modules")
        let found = try scan()
        #expect(found.matched.map(\.name) == ["here/node_modules"])
        #expect(found.skipped.map(\.name) == ["file/node_modules", "folder/node_modules", "itself/node_modules", "x.log"])
        #expect(found.unread.map(\.name) == ["above"] && found.ruleFiles.count == 1)
        #expect((found.skipped + found.unread).allSatisfy { $0.reason == .notDownloaded })
        temp.evict("")
        #expect(throws: Reason.notDownloaded) { try scan() }
    }

    /// What nobody may change is not offered either: the button would promise too much.
    @Test func skipsWhatCannotBeFenced() throws {
        temp.file(".icloudignore", "node_modules/\n*.log\n")
        temp.folder("node_modules"); chmod(temp["node_modules"], 0o555)
        // Attributes belong to the file, not to its name, so important.txt would leave iCloud as well.
        temp.file("important.txt"); link(temp["important.txt"], temp["x.log"])
        let found = try scan()
        #expect(found.matched.isEmpty)
        #expect(found.skipped.map { "\($0.name) \($0.reason)" } == ["node_modules noPermission", "x.log secondName"])
    }

    @Test func endsTheWayDownAtTheTopmostMatch() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("app/node_modules/a/node_modules")
        let walker = try Walker(root: temp.path)
        #expect(walker.follow(temp["app/node_modules/a/node_modules"]) == nil)
        #expect(walker.scan.matched.map(\.name) == ["app/node_modules"])
    }

    @Test func anUnreadableRuleFileProtectsItsFolder() throws {
        temp.file(".icloudignore", "node_modules/\n")
        temp.folder("a/node_modules"); temp.folder("a/b/node_modules"); temp.folder("c/node_modules")
        temp.file("a/..icloudignore.icloud")
        let found = try scan()
        #expect(found.matched.map(\.name) == ["c/node_modules"])
        #expect(found.skipped.map(\.reason) == [.rulesNotReadable, .rulesNotReadable])
        #expect(found.ruleFiles.map(\.state).contains(.unreadable(.notDownloaded)))
    }

    @Test func neverReadsGitignore() throws {
        temp.file(".gitignore", ".env\nnode_modules/\n")
        temp.file(".env", "KEY=1"); temp.folder("node_modules")
        let found = try scan()
        #expect(found.matched.isEmpty && found.ruleFiles.isEmpty)
    }

    @Test func neverOffersTheTopFolderOrARuleFile() throws {
        temp.file("top/.icloudignore", "*\n.*\ntop/\n/\n")
        temp.file("top/a/.icloudignore", "")
        let found = try Scan(of: temp["top"])
        #expect(found.matched.map(\.name) == ["a"])
        temp.file("top/a/.icloudignore", "!*\n")
        temp.file("top/.icloudignore", ".*\n")
        #expect(try Scan(of: temp["top"]).matched.isEmpty)
    }

    @Test func staysOutOfGitButCanFenceItAsAWhole() throws {
        temp.file(".icloudignore", "node_modules/\nobjects/\n")
        temp.folder(".git/objects"); temp.folder("a/.git/node_modules"); temp.folder(".Trash/node_modules")
        #expect(try scan().matched.isEmpty)
        temp.file(".icloudignore", ".git/\n")
        #expect(try scan().matched.map(\.name) == [".git", "a/.git"])
    }

    @Test func keepsThaiNamesAndOddOnes() throws {
        temp.file(".icloudignore", "ก*/\n\u{0E35}x/\n")
        for folder in ["งาน/กี่ครั้ง", "งาน/\u{0E35}x", "caf\u{65}\u{301}/กา"] { temp.folder(folder) }
        let found = try scan().matched
        #expect(Set(found.map { bytes($0.path) }) == Set(["งาน/กี่ครั้ง", "งาน/\u{0E35}x", "cafe\u{301}/กา"].map { bytes(temp[$0]) }))
    }

    @Test func previewsRulesThatAreNotWrittenYet() throws {
        temp.folder("node_modules")
        let before = temp.snapshot(changeTimes: true)
        let found = try scan(draft: "node_modules/\n")
        #expect(found.matched.map(\.name) == ["node_modules"])
        #expect(found.ruleFiles.map(\.path) == [temp[".icloudignore"]])
        #expect(temp.snapshot(changeTimes: true) == before)
        temp.file(".icloudignore", "dist/\n")
        #expect(try scan(draft: "node_modules/\n").matched.isEmpty)   // an existing file is used as it is
    }

    @Test func refusesATopFolderItCannotRead() throws {
        #expect(throws: Reason.vanished) { try Scan(of: temp["nothing"]) }
        #expect(throws: Reason.notAFolder) { try Scan(of: temp.file("file")) }
        temp.folder("real"); temp.link("link", to: temp["real"])
        #expect(throws: Reason.link) { try Scan(of: temp["link"]) }
        let locked = temp.folder("locked")
        chmod(locked, 0)
        defer { chmod(locked, 0o700) }
        #expect(throws: Reason.noPermission) { try Scan(of: locked) }
    }

    @Test func aSearchCanBeCalledOff() throws {
        for number in 0..<20 { temp.folder("\(number)/deep/er") }
        let walker = try Walker(root: temp.path)
        walker.search(walker.top) { walker.searched.count == 3 }
        #expect(walker.searched.count == 3)
    }

    @Test func survivesFilesThatComeAndGo() throws {
        temp.file(".icloudignore", "node_modules/\n")
        let path = temp.path, stop = path + "/stop", done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var round = 0
            while !FileManager.default.fileExists(atPath: stop) {
                round += 1
                let folder = "\(path)/p\(round % 7)"
                try? FileManager.default.createDirectory(atPath: folder + "/node_modules/a/b", withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: folder + "/node_modules/a/c", contents: Data([1]))
                try? FileManager.default.createDirectory(atPath: folder + "/src/lib", withIntermediateDirectories: true)
                try? FileManager.default.removeItem(atPath: "\(path)/p\((round + 3) % 7)")
            }
            done.signal()
        }
        defer { done.wait() }
        defer { temp.file("stop") }
        for number in 0..<20 { temp.folder("still\(number)/node_modules") }   // some come after a folder that vanishes
        var scans = 0, seen = 0
        let end = Date() + 300
        while scans < 500 || seen < 500 {   // counted, not timed: the Mac may be busy
            try #require(Date() < end)
            let found = try scan()
            #expect(found.unread.isEmpty && found.skipped.allSatisfy { $0.reason == .vanished })
            #expect(found.matched.filter { $0.name.hasPrefix("still") }.count == 20)
            scans += 1
            seen += found.matched.count
        }
    }
}
