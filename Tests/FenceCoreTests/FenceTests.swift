import Foundation
import Testing
@testable import FenceCore

@Suite struct FenceTests {
    let temp = TempFolder()

    @discardableResult
    func apply() throws -> (fenced: [Item], skipped: [Skipped]) { try Scan(of: temp.path).apply() }

    func item(_ name: String) throws -> Item { try #require(try Scan(of: temp.path).fenced.first { $0.name == name }) }

    // MARK: apply

    @Test func applyFencesOnlyTheTopmostMatchAndApproves() throws {
        temp.file(".icloudignore", "node_modules/\n")
        temp.file("app/node_modules/a/node_modules/b"); temp.folder("app/src")
        #expect(try apply().fenced.map(\.name) == ["app/node_modules"])
        #expect(temp.isFenced("app/node_modules"))
        for other in ["", "app", "app/src", "app/node_modules/a", "app/node_modules/a/node_modules"] { #expect(temp.isUntouched(other)) }
        #expect(try Scan(of: temp.path).ruleFiles.map(\.state) == [.approved])
        let time = try #require(try Scan(of: temp.path).fenced.first?.fencedAt)
        #expect(abs(time.timeIntervalSinceNow) < 5)
    }

    @Test func aSecondApplyWritesNothing() throws {
        temp.file(".icloudignore", "node_modules/\n*.log\n"); temp.file("a/.icloudignore", "dist/\n")
        temp.folder("node_modules"); temp.folder("a/dist"); temp.file("a/x.log")
        #expect(try apply().fenced.count == 3)
        let after = temp.snapshot(changeTimes: true)
        usleep(20_000)
        let again = try apply()
        #expect(again.fenced.isEmpty && again.skipped.isEmpty)
        #expect(temp.snapshot(changeTimes: true) == after)
    }

    /// Not everything that matches has to be meant. The lists are approved all the same.
    @Test func appliesOnlyToWhatWasAskedFor() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("a/dist"); temp.folder("b/dist")
        #expect(try Scan(of: temp.path).apply(to: []).fenced.isEmpty && temp.isUntouched("a/dist") && Scan(of: temp.path).ruleFiles.map(\.state) == [.approved])
        let seen = try Scan(of: temp.path)
        #expect(try seen.apply(to: Array(seen.matched.suffix(1))).fenced.map(\.name) == ["b/dist"] && temp.isUntouched("a/dist"))
    }

    @Test func undoRestoresTheOriginalState() throws {
        temp.file(".icloudignore", "node_modules/\n*.log\n"); temp.file("a/.icloudignore", "dist/\n")
        temp.file("node_modules/x/y"); temp.folder("a/dist"); temp.file("a/x.log"); temp.file("a/keep")
        let before = temp.snapshot()
        try apply()
        #expect(temp.snapshot() != before)
        let undo = try Undo(of: temp.path)
        #expect(undo.items.map(\.name) == ["a/dist", "a/x.log", "node_modules"])
        #expect(undo.approvals == [temp[".icloudignore"], temp["a/.icloudignore"]])
        #expect(undo.perform().isEmpty)
        #expect(temp.snapshot() == before)
    }

    @Test func stopsWhenTheRulesChangedSinceThePreview() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("dist"); temp.file("a/.icloudignore", "x/\n")
        let seen = try Scan(of: temp.path)
        temp.file("a/.icloudignore", "y/\n")
        #expect(throws: RulesChanged(path: temp["a/.icloudignore"])) { try seen.apply() }
        #expect(temp.isUntouched("dist"))
        temp.file("a/.icloudignore", "x/\n")
        temp.file(".icloudignore", "dist/\na/\n")
        let before = temp.snapshot(changeTimes: true)
        #expect(throws: RulesChanged.self) { try seen.apply() }
        #expect(temp.snapshot(changeTimes: true) == before)
        temp.file(".icloudignore", "dist/\n")
        #expect(try seen.apply().fenced.map(\.name) == ["dist"])
    }

    /// Approving many rule files takes a moment. What somebody saves in that moment does not count as seen.
    @Test func approvesNothingThatIsSavedInBetween() throws {
        for number in 100..<400 { temp.file("p\(number)/.icloudignore", "a/\n") }
        let seen = try Scan(of: temp.path), first = temp["p100"], last = temp["p399/.icloudignore"], done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            let end = Date() + 10
            while RuleFile.load(from: first)?.state != .approved, Date() < end { usleep(20) }
            let handle = FileHandle(forWritingAtPath: last)   // in place, so that attributes stay
            handle?.write(Data("b/\n".utf8))
            done.signal()
        }
        _ = try? seen.apply()
        done.wait()
        #expect(RuleFile.load(from: temp["p399"])?.text == "b/\n")
        #expect(RuleFile.load(from: temp["p399"])?.state == .notApproved)
    }

    /// One locked file somewhere below must not keep the user from everything else.
    @Test func goesOnAfterARuleFileItCannotApprove() throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/shared/node_modules"); temp.file("Projects/shared/.icloudignore", "b/\n")
        chmod(temp["Projects/shared/.icloudignore"], 0o444)
        let done = try Scan(of: temp["Projects"], draft: "node_modules/\n").apply()
        #expect(done.skipped.map { "\($0.name) \($0.reason)" } == ["shared/.icloudignore noPermission", "shared/node_modules rulesNotApproved"])
        #expect(done.fenced.map(\.name) == ["node_modules"] && temp.isUntouched("Projects/shared/node_modules"))
        chmod(temp["Projects/shared/.icloudignore"], 0o644)
        _ = try Scan(of: temp["Projects"]).apply()
        chmod(temp["Projects/shared/.icloudignore"], 0o444)
        #expect(try Scan(of: temp["Projects"]).apply().skipped.isEmpty)   // approved already, nothing to write
    }

    /// The last look before the attributes are set. It does not count on anybody having asked before.
    @Test func fencesByApprovedRulesOnly() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("dist")
        #expect(throws: Reason.rulesNotApproved) { try fence(temp["dist"], in: temp.path) }
        #expect(temp.isUntouched("dist"))
        try #require(RuleFile.load(from: temp.path)).approve()
        #expect(try fence(temp["dist"], in: temp.path)?.name == "dist" && temp.isFenced("dist"))
    }

    /// A failure halfway can be undone only as long as an ignored item has our mark, so somebody who looks all the
    /// time must never see one without.
    @Test func ourMarkComesFirstAndGoesLast() throws {
        temp.file(".icloudignore", "d*/\n"); try #require(RuleFile.load(from: temp.path)).approve()
        let paths = (100..<300).map { temp.folder("d\($0)") }, looksDone = DispatchSemaphore(value: 0)
        var wrong = 0
        @Sendable func has(_ name: String, _ path: String) -> Bool { getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0 }
        /// Watches one item after the other until it has changed. Reads last what has to be there first.
        func look(until isIgnored: Bool, whileDoing work: (String) throws -> Void) throws {
            DispatchQueue.global(qos: .userInteractive).async {
                let end = Date() + 20
                for path in paths {
                    while Date() < end {
                        let first = has(isIgnored ? Attribute.ignore : Attribute.fenced, path), second = has(isIgnored ? Attribute.fenced : Attribute.ignore, path)
                        if first != second, first == isIgnored { wrong += 1 }
                        if first == isIgnored, second == isIgnored { break }
                    }
                }
                looksDone.signal()
            }
            for path in paths { try work(path) }
            looksDone.wait()
        }
        try look(until: true) { try #expect(fence($0, in: temp.path) != nil) }
        #expect(wrong == 0, "ignored without our mark while fencing")
        wrong = 0
        try look(until: false) { try #expect(Undo(of: $0).perform().isEmpty) }
        #expect(wrong == 0, "ignored without our mark while undoing")
    }

    @Test func aRuleFileNobodySawProtectsItsFolder() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("a/dist"); temp.folder("b/dist")
        let seen = try Scan(of: temp.path)
        temp.file("a/.icloudignore", "!dist/\n")
        let done = try seen.apply()
        #expect(done.fenced.map(\.name) == ["b/dist"])
        #expect(temp.isUntouched("a/dist"))
    }

    @Test func checksTheDownloadAgainRightBeforeFencing() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("a/dist/deep"); temp.folder("b/dist")
        temp.file("c/dist/deep/x")
        let seen = try Scan(of: temp.path)
        #expect(seen.matched.count == 3)
        temp.file("a/dist/deep/.x.icloud"); temp.evict("c/dist/deep/x")
        let done = try seen.apply()
        #expect(done.fenced.map(\.name) == ["b/dist"])
        #expect(done.skipped.map { "\($0.name) \($0.reason)" } == ["a/dist notDownloaded", "c/dist notDownloaded"])
        #expect(temp.isUntouched("a/dist") && temp.isUntouched("c/dist"))
    }

    @Test func neverFollowsALinkThatReplacedTheItem() throws {
        temp.file(".icloudignore", "dist\n"); temp.folder("a/dist"); temp.folder("target")
        let seen = try Scan(of: temp.path)
        rmdir(temp["a/dist"]); temp.link("a/dist", to: temp["target"])
        #expect(try seen.apply().fenced.isEmpty)
        #expect(temp.isUntouched("a/dist") && temp.isUntouched("target"))
    }

    @Test func goesOnAfterAnItemItMayNotChange() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("a/dist"); temp.folder("b/dist")
        let seen = try Scan(of: temp.path)
        chmod(temp["a/dist"], 0o500)
        defer { chmod(temp["a/dist"], 0o700) }
        let done = try seen.apply()
        #expect(done.fenced.map(\.name) == ["b/dist"])
        #expect(done.skipped.map(\.reason) == [.noPermission])
        #expect(temp.isUntouched("a/dist"))
    }

    @Test func finishesAnInterruptedFence() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("dist"); temp.folder("other")
        try Disk.set(Attribute.fenced, to: "2020-01-01T00:00:00Z", on: temp["dist"])   // first step done, second not
        try Disk.set(Attribute.fenced, to: "2020-01-01T00:00:00Z", on: temp["other"])
        #expect(try apply().fenced.map(\.name) == ["dist"])
        #expect(temp.isFenced("dist"))
        #expect(temp.attribute(Attribute.fenced, "dist") == "2020-01-01T00:00:00Z")   // written once: each write wakes the watcher
        #expect(try Undo(of: temp.path).perform().isEmpty)
        #expect(temp.isUntouched("dist") && temp.isUntouched("other"))
    }

    @Test func writesTheDraftOnlyWhenApplied() throws {
        temp.folder("node_modules")
        let seen = try Scan(of: temp.path, draft: "node_modules/\n")
        #expect(try Disk.info(temp[".icloudignore"]) == nil)
        #expect(try seen.apply().fenced.map(\.name) == ["node_modules"])
        #expect(try String(contentsOfFile: temp[".icloudignore"], encoding: .utf8) == "node_modules/\n")
        #expect(try Scan(of: temp.path).ruleFiles.map(\.state) == [.approved])
    }

    @Test func doesNotReplaceARuleFileThatAppearedMeanwhile() throws {
        temp.folder("node_modules")
        let seen = try Scan(of: temp.path, draft: "node_modules/\n")
        temp.file(".icloudignore", "mine/\n")
        #expect(throws: RulesChanged.self) { try seen.apply() }
        #expect(try String(contentsOfFile: temp[".icloudignore"], encoding: .utf8) == "mine/\n")
        #expect(temp.isUntouched("node_modules"))
    }

    // MARK: undo

    @Test func undoReachesNestedItemsAndTheFolderItself() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.file("app/node_modules/a/b")
        try apply()
        for name in [Attribute.fenced, Attribute.ignore] { try Disk.set(name, to: "1", on: temp["app/node_modules/a"]) }   // fenced before its parent
        let undo = try Undo(of: temp["app/node_modules"])
        #expect(undo.items.map(\.path) == [temp["app/node_modules"], temp["app/node_modules/a"]])
        #expect(undo.perform().isEmpty)
        #expect(temp.isUntouched("app/node_modules") && temp.isUntouched("app/node_modules/a"))
        #expect(try Scan(of: temp.path).ruleFiles.map(\.state) == [.approved])   // lies above, not part of this undo
    }

    // MARK: renamed by iCloud

    private func fenced(_ name: String, holding text: String = "12345") { temp.fence(name, at: "2026-01-01T10:00:00Z"); temp.file(name + "/a", text) }
    private func renamed() throws -> [[String]] { try Scan(of: temp.path).renamed.map { [$0.name, relativePath($0.formerPath, in: temp.path)] } }

    /// Whether iFence has marked the new one or not, and whichever rule matches the new name.
    @Test(arguments: [nil, "2026-01-01T10:05:00Z"] as [String?], ["node_modules/\n", "node_modules*/\n", "other/\n"])
    func findsAFolderThatICloudHasRenamed(mark: String?, rules: String) throws {
        temp.file(".icloudignore", rules); fenced("a/node_modules"); fenced("b/node_modules")
        #expect(try renamed().isEmpty)
        temp.bounce("a/node_modules", to: 2, mark: mark)
        let before = temp.snapshot(changeTimes: true)
        #expect(try renamed() == [["a/node_modules 2", "a/node_modules"]])
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    /// As it was on a real Mac: at the end there were five, and iCloud had left something that it could not delete in the newest one.
    @Test func theOneWithTheFilesCountsWhenICloudDoesItAgain() throws {
        fenced("node_modules", holding: String(repeating: "x", count: 5_000))
        temp.bounce("node_modules", to: 2, mark: "2026-01-01T10:05:00Z")
        for number in 3...12 {
            if number == 5 { temp.file("node_modules/left", "12345678") }
            temp.bounce("node_modules", to: number, mark: number == 12 ? nil : "2026-01-01T10:\(number + 10):00Z")
        }
        temp.file("node_modules/esbuild/bin/esbuild", "123"); temp.evict("node_modules/esbuild/bin/esbuild")
        #expect(try renamed() == [["node_modules 2", "node_modules"]])
    }

    /// Somebody made these, or nothing has to be done about them.
    @Test func whatOthersHaveNumberedIsLeftAlone() throws {
        for name in ["copy", "again", "empty", "used", "file", "alone 2", "word two", "1", "one"] { fenced(name) }
        // Finder takes the mark and the time along when it keeps both.
        #expect(try run("/bin/cp", ["-Rp", temp["copy"], temp["copy 2"]]).status == 0)
        temp.file("copy 2/b")
        temp.setBirth("copy", Date(timeIntervalSince1970: 1_750_000_000)); temp.setBirth("copy 2", Date(timeIntervalSince1970: 1_750_000_000))
        // A tool made it anew, long after the other one.
        rename(temp["again"], temp["again 2"]); temp.folder("again"); temp.setBirth("again", Date(timeIntervalSince1970: 1_750_000_000))
        // Nothing was in it.
        unlink(temp["empty/a"]); temp.bounce("empty", to: 2)
        // The user has installed everything again.
        temp.bounce("used", to: 2); temp.file("used/a", "123456")
        // No folder is in its place.
        temp.bounce("file", to: 2); rmdir(temp["file"]); temp.file("file")
        temp.setBirth("file", try #require(FileManager.default.attributesOfItem(atPath: temp["file 2"])[.creationDate] as? Date))
        // Not a number that iCloud gives.
        temp.bounce("one", to: 1)
        #expect(try renamed().isEmpty)
        temp.bounce("alone 2", to: 2)
        #expect(try renamed() == [["alone 2 2", "alone 2"]])
    }

    /// `node_modules 2` comes between a folder and its content in the order of names.
    @Test func undoCountsWhatLiesInsideOnlyOnce() throws {
        temp.file(".icloudignore", "node_modules*/\n")
        temp.file("node_modules/a/node_modules/b", String(repeating: "x", count: 1_000)); temp.file("node_modules 2/c", "12345")
        try apply()
        for name in [Attribute.fenced, Attribute.ignore] { try Disk.set(name, to: "1", on: temp["node_modules/a/node_modules"]) }
        let undo = try Undo(of: temp.path)
        #expect(undo.items.count == 3 && undo.size == 1_005)
    }

    /// A watcher goes on while the user thinks about the question.
    @Test func undoLetsGoWhatWasFencedMeanwhile() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("a/dist"); temp.folder("b")
        try apply()
        let undo = try Undo(of: temp.path)
        temp.folder("b/dist"); try apply()
        #expect(undo.perform().isEmpty)
        #expect(temp.isUntouched("a/dist") && temp.isUntouched("b/dist"))
    }

    /// The same goes for approvals, and for rule files whose folder got another name meanwhile.
    @Test func undoWithdrawsWhatWasApprovedOrRenamedMeanwhile() throws {
        temp.file("old/.icloudignore", "dist/\n"); temp.folder("old/dist")
        try apply()
        temp.file("late/.icloudignore", "dist/\n"); temp.folder("late/dist")
        let undo = try Undo(of: temp.path)
        #expect(undo.approvals == [temp["old/.icloudignore"]])
        rename(temp["old"], temp["new"]); try apply()
        #expect(undo.perform().isEmpty)
        #expect(try Undo(of: temp.path).isEmpty)
        #expect(temp.isUntouched("new/dist") && temp.isUntouched("late/dist"))
    }

    @Test func undoSaysWhatItCouldNotFindAgain() throws {
        temp.file("root/a/.icloudignore", "dist/\n"); temp.folder("root/a/dist"); temp.folder("root/closed")
        chmod(temp["root/closed"], 0)
        defer { for name in ["root/closed", "root/a", "moved/closed", "moved/a"] { chmod(temp[name], 0o700) } }
        _ = try Scan(of: temp["root"]).apply()
        let undo = try Undo(of: temp["root"])
        #expect(undo.unread.map(\.name) == ["closed"])   // known already, so it is not news below
        chmod(temp["root/a"], 0)
        #expect(undo.perform().map { "\($0.name) \($0.reason)" } == ["a noPermission"])
        chmod(temp["root/a"], 0o700)
        rename(temp["root"], temp["moved"])
        #expect(undo.perform().map { "\($0.path) \($0.reason)" } == ["\(temp["root"]) vanished"])
        #expect(temp.isFenced("moved/a/dist"))
    }

    /// Otherwise a watcher would fence everything again while this goes on.
    @Test func undoWithdrawsTheApprovalFirst() throws {
        temp.file(".icloudignore", "dist/\n")
        let folders = (0..<300).map { temp.folder("\($0)/dist") }, rules = temp[".icloudignore"], done = DispatchSemaphore(value: 0)
        try apply()
        var fenced = 0
        DispatchQueue.global(qos: .userInteractive).async {
            let end = Date() + 10
            while getxattr(rules, Attribute.approved, nil, 0, 0, 0) >= 0, Date() < end {}
            fenced = folders.filter { getxattr($0, Attribute.ignore, nil, 0, 0, XATTR_NOFOLLOW) >= 0 }.count
            done.signal()
        }
        #expect(try Undo(of: temp.path).perform().isEmpty)
        done.wait()
        #expect(fenced > 0, "nothing was fenced any more when the approval went")
    }

    @Test func undoSaysWhatItCouldNotCheck() throws {
        temp.file("Projects/.icloudignore", "*.log\n"); temp.file("Projects/x.log"); temp.file("Projects/sub/.icloudignore", "a/\n")
        temp.folder("Projects/closed"); temp.folder("Projects/evicted")
        _ = try Scan(of: temp["Projects"]).apply()
        for name in ["x.log", "sub/.icloudignore", "closed"] { chmod(temp["Projects/" + name], 0) }
        defer { for name in ["Projects", "Projects/x.log", "Projects/sub/.icloudignore", "Projects/closed"] { chmod(temp[name], 0o700) } }
        temp.evict("Projects/evicted"); temp.file("Projects/other"); temp.evict("Projects/other")   // iCloud has this file, so it is not fenced
        #expect(try Undo(of: temp["Projects"]).unread.map { "\($0.name) \($0.reason)" }
            == ["closed noPermission", "evicted notDownloaded", "sub/.icloudignore noPermission", "x.log noPermission"])
        chmod(temp["Projects"], 0)
        #expect(throws: Reason.noPermission) { try Undo(of: temp["Projects"]) }
    }

    /// The rules are no longer on this Mac, but the approval is. It would count again after the next download.
    @Test func undoWithdrawsTheApprovalOfRulesThatAreOnlyInICloud() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("dist")
        try apply()
        temp.evict(".icloudignore")
        #expect(try Undo(of: temp.path).perform().isEmpty)
        lchflags(temp[".icloudignore"], 0)
        #expect(try Scan(of: temp.path).ruleFiles.map(\.state) == [.notApproved])
    }

    /// The disk finds `.iCloudIgnore` too when it is asked for the rules, so it has to count as a rule file everywhere.
    @Test func aRuleFileInOtherLettersIsOneAsWell() throws {
        temp.file(".iCloudIgnore", ".i*\nnode_modules/\n"); temp.folder("node_modules")
        guard try Disk.info(temp[".icloudignore"]) != nil else { return }   // this disk tells them apart
        let before = temp.snapshot()
        #expect(try apply().fenced.map(\.name) == ["node_modules"])
        #expect(try Undo(of: temp.path).perform().isEmpty)
        #expect(temp.snapshot() == before)
    }

    @Test func undoLeavesOtherToolsAndLinksAlone() throws {
        let elsewhere = TempFolder()
        elsewhere.fence("dist", at: "x")
        temp.link("way-out", to: elsewhere.path)
        temp.folder("other"); try Disk.set(Attribute.ignore, to: "1", on: temp["other"])
        let undo = try Undo(of: temp.path)
        #expect(undo.items.isEmpty && undo.perform().isEmpty)
        #expect(throws: Reason.link) { try Undo(of: temp["way-out"]) }
        #expect(elsewhere.isFenced("dist"))
        #expect(temp.attribute(Attribute.ignore, "other") == "1")
    }

    @Test func undoReportsWhatItMayNotChangeAndCanBeRepeated() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("a/dist"); temp.folder("b/dist")
        for (locked, other) in [("a/dist", "b/dist"), ("b/dist", "a/dist")] {   // the first one must not stop it, whichever that is
            try apply()
            chmod(temp[locked], 0o500)
            #expect(try Undo(of: temp.path).perform().map(\.name) == [locked])
            #expect(temp.isFenced(locked) && temp.isUntouched(other))
            chmod(temp[locked], 0o700)
            #expect(try Undo(of: temp.path).perform().isEmpty)
            #expect(temp.isUntouched(locked))
        }
    }

    // MARK: Sync Again

    @Test func syncAgainAddsTheExceptionApprovesAndRemovesTheAttributes() throws {
        temp.file(".icloudignore", "node_modules/\n")
        temp.file("app3/node_modules/a/node_modules/b"); temp.folder("app4/node_modules")
        try apply()
        for name in [Attribute.fenced, Attribute.ignore] { try Disk.set(name, to: "1", on: temp["app3/node_modules/a/node_modules"]) }   // before its parent
        let plan = try SyncAgain(item("app3/node_modules"), in: temp.path)
        #expect(plan.ruleFile == temp[".icloudignore"])
        #expect(plan.lines == ["!/app3/node_modules/**", "!/app3/node_modules/"])
        #expect(temp.isFenced("app3/node_modules"))   // nothing happens before perform
        try plan.perform()
        #expect(try String(contentsOfFile: temp[".icloudignore"], encoding: .utf8)
            == "node_modules/\n!/app3/node_modules/**\n!/app3/node_modules/\n")
        #expect(temp.isUntouched("app3/node_modules") && temp.isUntouched("app3/node_modules/a/node_modules"))
        let after = try Scan(of: temp.path)
        #expect(after.ruleFiles.map(\.state) == [.approved])
        #expect(after.matched.isEmpty)   // neither the folder nor the node_modules inside it
        #expect(after.fenced.map(\.name) == ["app4/node_modules"])
    }

    /// iCloud would begin to upload it, and a watcher would have to take it out again.
    @Test func syncAgainLeavesOutWhatTheListKeepsOutInThere() throws {
        temp.file(".icloudignore", "node_modules/\n*.tmp\n")
        for name in ["app/web/node_modules", "api/node_modules", "lib/old", "node_modules/a"] { temp.folder(name) }
        try apply()
        temp.fence("lib/old", at: "2026-01-01T00:00:00Z")   // on no list any more
        temp.file(".icloudignore", "node_modules/\n*.tmp\n/*\n")
        try apply()
        #expect(["app", "api", "lib", "node_modules"].allSatisfy { temp.isFenced($0) } && temp.isUntouched(".icloudignore"))
        // An exception from the line for everything is about the folder alone.
        let plan = try SyncAgain(item("app"), in: temp.path)
        #expect(plan.lines == ["!/app/"])
        try plan.perform()
        #expect(temp.isUntouched("app") && temp.isFenced("app/web/node_modules") && temp.isFenced("api"))
        // For what tools have made, it is not: node_modules often contains more of them.
        #expect(try SyncAgain(item("node_modules"), in: temp.path).lines == ["!/node_modules/**", "!/node_modules/"])
        // Without that line, nothing has to be added.
        temp.file(".icloudignore", "node_modules/\n*.tmp\n")
        let items = try Scan(of: temp.path).fenced.filter { ["api", "lib"].contains($0.name) }
        #expect(items.count == 2 && SyncAgain.letGo(of: items, in: temp.path).isEmpty)
        #expect(temp.isUntouched("api") && temp.isFenced("api/node_modules") && temp.isUntouched("lib") && temp.isUntouched("lib/old") && temp.isFenced("node_modules"))
    }

    /// The mark on a folder that no line is about any more goes with the folder around it. What lies in there has a mark of its own.
    @Test func whatStaysOutInThereIsFoundBelowOldMarks() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("a/old/node_modules"); temp.folder("a/web/node_modules")
        try apply()
        temp.fence("a/old", at: "2026-01-01T00:00:00Z")
        temp.file(".icloudignore", "node_modules/\n/*\n")
        try apply()
        try SyncAgain(item("a"), in: temp.path).perform()
        #expect(temp.isUntouched("a") && temp.isUntouched("a/old") && temp.isFenced("a/old/node_modules") && temp.isFenced("a/web/node_modules"))
    }

    /// `*` is about what lies deeper too. With the exception for the folder alone, a watcher would take everything in it out again.
    @Test(arguments: ["*\n/*\n", "**\n/*\n", "/*\n*\n", "*.txt\n/*\n"]) func syncAgainHelpsAgainstEveryLineForEverything(rules: String) throws {
        temp.file("b/x.txt"); temp.file("c/y.txt"); temp.file(".icloudignore", rules)
        try apply()
        try SyncAgain(item("b"), in: temp.path).perform()
        #expect(temp.isUntouched("b") && temp.isUntouched("b/x.txt") && temp.isFenced("c"))
        #expect(try Scan(of: temp.path).matched.map(\.name) == (rules.hasPrefix("*.txt") ? ["b/x.txt"] : []))   // that line is about certain files, and the question says so
    }

    @Test func syncAgainWritesIntoTheFileThatDecided() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.file("app/.icloudignore", "/x/*.log")   // no final newline
        temp.file("app/x/a b.log"); temp.folder("node_modules")
        try apply()
        let plan = try SyncAgain(item("app/x/a b.log"), in: temp.path)
        #expect(plan.ruleFile == temp["app/.icloudignore"] && plan.lines == ["!/x/a b.log"])
        try plan.perform()
        #expect(try String(contentsOfFile: temp["app/.icloudignore"], encoding: .utf8) == "/x/*.log\n!/x/a b.log\n")
        #expect(try Scan(of: temp.path).matched.isEmpty)
        #expect(temp.isFenced("node_modules"))
    }

    /// Rules further down win. In the file that decided about the folder, the exception would leave `react/dist` to them.
    @Test func syncAgainHoldsAgainstRulesBetween() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.file("app/.icloudignore", "dist/\n"); temp.file("app/web/.icloudignore", "# nothing\n")
        temp.folder("app/web/node_modules/react/dist")
        try apply()
        let plan = try SyncAgain(item("app/web/node_modules"), in: temp.path)
        #expect(plan.ruleFile == temp["app/.icloudignore"] && plan.lines == ["!/web/node_modules/**", "!/web/node_modules/"])
        try plan.perform()
        #expect(temp.isUntouched("app/web/node_modules"))
        #expect(try Scan(of: temp.path).matched.isEmpty)
    }

    @Test(arguments: ["a[b]c", "*", "a?", "back\\slash", "!bang", "#hash", "end ", " start", "กี่ครั้ง", "cafe\u{301}", "\u{0E35}x",
                      "A[B-C]\\D", "tab\t", "cr\r", "**"])
    func syncAgainEscapesTheName(name: String) throws {
        temp.file(".icloudignore", "/top/*\n"); temp.folder("top/" + name); temp.folder("top/other")
        try apply()
        try SyncAgain(item("top/" + name), in: temp.path).perform()
        let after = try Scan(of: temp.path)
        #expect(after.matched.isEmpty && after.fenced.map(\.name) == ["top/other"])
        #expect(after.ruleFiles.map(\.state) == [.approved])
    }

    @Test func syncAgainRefusesWhatItCannotWriteAsOneLine() throws {
        temp.file(".icloudignore", "/*\n"); temp.folder("a\nb")
        try apply()
        let before = temp.snapshot(changeTimes: true)
        #expect(throws: (any Error).self) { try SyncAgain(item("a\nb"), in: temp.path).perform() }
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    @Test func syncAgainNeedsApprovedRules() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("dist")
        try apply()
        let old = try item("dist"), plan = try SyncAgain(old, in: temp.path)
        temp.file(".icloudignore", "dist/\nsecret/\n")
        let before = temp.snapshot(changeTimes: true)
        #expect(throws: RulesChanged.self) { try plan.perform() }
        #expect(throws: RulesChanged.self) { try SyncAgain(old, in: temp.path) }
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    /// Nobody knows then whether they match the item. A watcher would find out later, and fence it again.
    /// Or git would follow, and take in all of node_modules.
    @Test func syncAgainWritesIntoNoFileThatIsAnotherOneToo() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("dist")
        try apply()
        link(temp[".icloudignore"], temp[".gitignore"])
        #expect(throws: Reason.secondName) { try SyncAgain(item("dist"), in: temp.path) }
    }

    @Test func syncAgainNeedsRulesThatCanBeRead() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.file("a/.icloudignore", "x/\n"); temp.folder("a/node_modules")
        try apply()
        let old = try item("a/node_modules")
        for name in ["", "a/"] {
            rename(temp[name + ".icloudignore"], temp[name + "..icloudignore.icloud"])
            #expect(throws: Reason.rulesNotReadable) { try SyncAgain(old, in: temp.path) }
            rename(temp[name + "..icloudignore.icloud"], temp[name + ".icloudignore"])
        }
        #expect(temp.isFenced("a/node_modules"))
    }

    /// The other way round, a watcher could fence the item again before the exception is there.
    @Test func syncAgainWritesTheExceptionFirst() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("node_modules")
        try apply()
        let plan = try SyncAgain(item("node_modules"), in: temp.path)
        chmod(temp[".icloudignore"], 0o444)
        #expect(throws: Reason.noPermission) { try plan.perform() }
        #expect(temp.isFenced("node_modules"))
    }

    /// Nor lets a part of it sync: what the user is told has to be the whole truth. Refuses before the user decides.
    @Test(arguments: ["web", "web/dist"]) func syncAgainAddsNoExceptionForAnItemItMayNotChange(locked: String) throws {
        temp.file(".icloudignore", "web/\n"); temp.folder("web/dist")
        try apply()
        for name in [Attribute.fenced, Attribute.ignore] { try Disk.set(name, to: "1", on: temp["web/dist"]) }   // fenced on its own before
        chmod(temp[locked], 0o500)
        defer { chmod(temp[locked], 0o700) }
        let before = temp.snapshot(changeTimes: true)
        #expect(throws: Reason.noPermission) { try SyncAgain(item("web"), in: temp.path) }
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    @Test func syncAgainWithoutAMatchingRuleOnlyRemovesTheAttributes() throws {
        temp.file(".icloudignore", "dist/\n"); temp.folder("dist")
        try apply()
        temp.file(".icloudignore", "other/\n")   // edited and not approved: does not matter here
        let plan = try SyncAgain(item("dist"), in: temp.path)
        #expect(plan.ruleFile == nil && plan.lines.isEmpty)
        try plan.perform()
        #expect(temp.isUntouched("dist"))
        #expect(try String(contentsOfFile: temp[".icloudignore"], encoding: .utf8) == "other/\n")
        #expect(try Scan(of: temp.path).ruleFiles.map(\.state) == [.notApproved])
        // Nothing lies in a file, so an exception for it is enough.
        temp.file("a.log"); temp.file(".icloudignore", "*.log\n")
        try apply()
        temp.file(".icloudignore", "*.log\n!a.log\n")
        try apply()
        #expect(try SyncAgain(item("a.log"), in: temp.path).lines.isEmpty)
    }

    /// Made on another Mac, for example, or before a line of its own took the item out once more.
    @Test func syncAgainAddsNoExceptionTwice() throws {
        let before = "dist/\n!/a/dist/**\n!/a/dist/\n/b/tmp/\n"
        temp.folder("a/dist/x/dist")
        temp.file(".icloudignore", before + "/a/dist/\n")
        try apply()
        temp.file(".icloudignore", before)
        try apply()
        #expect(try Scan(of: temp.path).outDespiteException == [temp["a/dist"]])
        let plan = try SyncAgain(item("a/dist"), in: temp.path)
        #expect(plan.lines.isEmpty)
        try plan.perform()
        #expect(temp.isUntouched("a/dist") && RuleFile.load(from: temp.path)?.text == before && RuleFile.load(from: temp.path)?.state == .approved)
        #expect(try Scan(of: temp.path).matched.isEmpty && Scan(of: temp.path).outDespiteException.isEmpty)
        // What stands below them could match something in there.
        temp.file(".icloudignore", before + "/a/dist/\n"); try apply()
        temp.file(".icloudignore", before + "*.tmp\n"); try apply()
        #expect(try SyncAgain(item("a/dist"), in: temp.path).lines == ["!/a/dist/**", "!/a/dist/"])
    }

    /// Without such an exception, no rule would match the folder either. Lines for it would only switch the others off in there.
    @Test(arguments: ["clients/\n!/clients/**\n!/clients/\nnode_modules/\n", "*.tmp\n!*/\nnode_modules/\n", "node_modules/\n!/clients/old/\n"])
    func syncAgainAddsNothingForAnExceptionThatCoversMore(rules: String) throws {
        temp.folder("clients/old/node_modules")
        temp.file(".icloudignore", rules + "/clients/old/\n")   // a mistake
        try apply()
        temp.file(".icloudignore", rules)
        try apply()
        let plan = try SyncAgain(item("clients/old"), in: temp.path)
        #expect(plan.lines.isEmpty && plan.ruleFile == nil)
        try plan.perform()
        #expect(temp.isUntouched("clients/old"))
        #expect(try Scan(of: temp.path).matched.map(\.name) == ["clients/old/node_modules"])
    }

    /// Taken back because it was a mistake. What the other rules match in the folder has to stay out of iCloud.
    @Test func syncAgainLeavesTheOtherRulesInForce() throws {
        temp.folder("packages/a/node_modules"); temp.file("packages/b/.icloudignore", "dist/\n"); temp.folder("packages/b/dist")
        temp.file(".icloudignore", "node_modules/\npackages/\n")
        try apply()
        temp.file(".icloudignore", "node_modules/\n")
        try apply()
        let plan = try SyncAgain(item("packages"), in: temp.path)
        #expect(plan.lines.isEmpty && plan.ruleFile == nil)
        try plan.perform()
        #expect(temp.isUntouched("packages"))
        #expect(try Scan(of: temp.path).matched.map(\.name) == ["packages/a/node_modules", "packages/b/dist"])
    }

    /// Whoever writes an exception for a folder wants all of it. But the rule matches what is in there, as soon as it syncs:
    /// a package in node_modules often has a node_modules of its own.
    @Test(arguments: [false, true]) func syncAgainCountsForWhatLiesInAnException(areFenced: Bool) throws {
        temp.folder("old/node_modules/a/node_modules"); temp.folder("old/node_modules/a/dist")
        temp.file("old/node_modules/b/.icloudignore", "*.log\n")   // the exception does not belong in there
        if areFenced {   // on their own, before the folder was
            temp.file(".icloudignore", "/old/node_modules/a/*\n")
            try apply()
        }
        temp.file(".icloudignore", "node_modules/\n")
        try apply()
        temp.file(".icloudignore", "node_modules/\n!/old/node_modules/\n")
        try apply()
        let plan = try SyncAgain(item("old/node_modules"), in: temp.path)
        #expect(plan.lines == ["!/old/node_modules/**", "!/old/node_modules/"] && plan.ruleFile == temp[".icloudignore"])
        try plan.perform()
        #expect(["", "/a/dist", "/a/node_modules"].allSatisfy { temp.isUntouched("old/node_modules" + $0) })
        #expect(try Scan(of: temp.path).matched.isEmpty)
    }
}
