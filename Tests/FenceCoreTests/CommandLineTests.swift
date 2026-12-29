import Foundation
import Testing
@testable import FenceCore

/// Runs the real `ifence` program, as a user or a script would.
@Suite struct CommandLineTests {
    let temp = TempFolder()

    static let program = Bundle(for: TempFolder.self).bundleURL.deletingLastPathComponent().appendingPathComponent("ifence").path

    /// `answer` is what gets typed. Without one the input is empty, as in a script.
    @discardableResult
    func ifence(_ arguments: String..., answer: String = "", in folder: String? = nil) throws -> (status: Int32, output: String, errors: String) {
        let done = try run(Self.program, arguments, in: folder ?? temp.path, input: Data(answer.utf8))
        return (done.status, String(decoding: done.output, as: UTF8.self), done.errors)
    }

    // MARK: init

    @Test func initWritesEveryRuleSetAndNeverOverwrites() throws {
        #expect(try ifence("init").status == 0)
        let text = try String(contentsOfFile: temp[".icloudignore"], encoding: .utf8)
        #expect(Rule.parse(Data(text.utf8)).map(\.text) == ["node_modules/", ".next/", ".venv/", "__pycache__/", ".terraform/"])
        temp.file(".icloudignore", "mine/\n")
        let before = temp.snapshot(changeTimes: true)
        let again = try ifence("init", temp.path)
        #expect(again.status == 1 && again.errors.contains("already"))
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    @Test func initLeavesNothingBehindOnAFullDisk() throws {
        // The shell allows files of no size, and lets the program live to see the error.
        let done = try run("/bin/sh", ["-c", "trap '' XFSZ; ulimit -f 0; exec \"$0\" init", Self.program], in: temp.path)
        #expect(done.status == 1)
        #expect(!FileManager.default.fileExists(atPath: temp[".icloudignore"]))   // or the next try would find a half one
        #expect(try ifence("init").status == 0)
    }

    // MARK: check

    @Test func checkShowsEverythingAndChangesNothing() throws {
        temp.file(".icloudignore", "node_modules/\n*.log\n")
        temp.file("งาน/node_modules/a", String(repeating: "x", count: 2000)); temp.file("b/node_modules/.x.icloud")
        temp.folder("c"); temp.link("c/node_modules", to: temp["งาน"]); temp.folder("closed"); chmod(temp["closed"], 0)
        defer { chmod(temp["closed"], 0o700) }
        temp.fence("old", at: "x"); temp.fence("done/node_modules", at: "x")
        let before = temp.snapshot(changeTimes: true)
        let shown = try ifence("check")
        #expect(shown.status == 1 && shown.errors.contains("may still sync"))   // because of the closed folder
        #expect(temp.snapshot(changeTimes: true) == before)
        for part in [".icloudignore", "not approved", "To be removed from iCloud: 1 item", "งาน/node_modules", "2 kB", "node_modules/", "line 1",
                     "b/node_modules", "not fully downloaded", "c/node_modules", "symbolic link", "closed", "old",
                     "No rule matches any more, but they stay fenced: 1 item", "Fenced already: 1 item", "done/node_modules", "not in iCloud Drive"] {
            #expect(shown.output.contains(part), "missing: \(part) in \(shown.output)")
        }
    }

    @Test func checkTellsWhatICloudHasRenamed() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.fence("a/node_modules", at: "2026-01-01T10:00:00Z"); temp.file("a/node_modules/b", "12345")
        #expect(try !ifence("check").output.contains("Renamed by iCloud"))
        temp.bounce("a/node_modules", to: 2)
        let shown = try ifence("check")
        #expect(shown.output.contains("\nRenamed by iCloud: 1 item\n  a/node_modules 2, before: a/node_modules\n"), "\(shown.output)")
    }

    /// Whoever takes an exception out here has to see what the rules further up do then.
    @Test func showsWhatApprovedRulesFurtherUpMatch() throws {
        temp.file("p/.icloudignore", "build/\n"); temp.file("p/a/.icloudignore", "dist/\n")
        try ifence("apply", "p", "--yes")
        temp.file("p/a/web/.icloudignore", "# !build/\nown/\n"); temp.file("p/a/web/x/build/y", "12345"); temp.folder("p/a/web/dist"); temp.folder("p/build")
        let shown = try ifence("apply", "p/a/web", answer: "n\n")
        #expect(shown.output.contains("To be removed as well if a folder further up is watched: 2 items, 5 bytes"), "\(shown.output)")
        #expect(shown.output.contains("dist  (dist/ in \(temp["p/a/.icloudignore"]), line 1)"), "\(shown.output)")
        #expect(shown.output.contains("x/build  (build/ in \(temp["p/.icloudignore"]), line 1)") && !shown.output.contains("Nothing to remove"))
        temp.folder("p/a/web/own/build")
        #expect(try ifence("check", "p/a/web").output.contains("To be removed from iCloud: 1 item"))
        #expect(try ifence("check", "p/build/..").output.contains("further up") == false)
        temp.file("p/build/z/.icloudignore", "own/\n")
        #expect(try ifence("check", "p/build/z").output.contains("\(temp["p/build"])  (build/ in"))   // with everything in it
    }

    @Test func checkReadsNoGitignore() throws {
        temp.file(".gitignore", ".env\n"); temp.file(".env")
        let shown = try ifence("check")
        #expect(!shown.output.contains(".env") && shown.errors.contains("ifence init"))
        #expect(shown.status == 1)
    }

    @Test func namesCannotSendCommandsToTheTerminal() throws {
        temp.file(".icloudignore", "*x\n"); temp.folder("a\u{1B}[31m\nx")
        let shown = try ifence("check")
        #expect(shown.output.contains("a?[31m?x") && !shown.output.contains("\u{1B}"))
    }

    // MARK: apply and undo

    @Test func applyThenUndoRestoresTheOriginalState() throws {
        temp.file(".icloudignore", "node_modules/\n*.log\n"); temp.file("a/.icloudignore", "/dist\n")
        temp.file("a/node_modules/b/c"); temp.folder("a/dist"); temp.file("x.log"); temp.file("keep/me")
        let before = temp.snapshot()
        let applied = try ifence("apply", "--yes")
        #expect(applied.status == 0 && applied.output.contains("Fenced 3 items"))
        #expect(temp.isFenced("a/node_modules") && temp.isFenced("a/dist") && temp.isFenced("x.log"))
        let after = temp.snapshot(changeTimes: true)
        usleep(20_000)
        #expect(try ifence("apply", "--yes").status == 0)
        #expect(temp.snapshot(changeTimes: true) == after)   // the second time changes nothing
        #expect(try ifence("undo", "--yes").status == 0)
        #expect(temp.snapshot() == before)
        #expect(try ifence("undo", "--yes").output.contains("Nothing"))
    }

    @Test(arguments: ["", "\n", "n\n", "no\n", "x\n"])
    func changesNothingWithoutAYes(answer: String) throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("node_modules"); temp.fence("done", at: "x")
        let before = temp.snapshot(changeTimes: true)
        for command in ["apply", "watch", "undo"] {
            let done = try ifence(command, answer: answer)
            #expect(done.status == 1 && done.output.contains("Nothing changed"))
            #expect(done.output.contains("[y/N]"))
        }
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    @Test func statesTheResultBeforeAsking() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("a/node_modules"); temp.folder("b/node_modules")
        let done = try ifence("apply", answer: "y\n")
        #expect(done.status == 0 && temp.isFenced("a/node_modules") && temp.isFenced("b/node_modules"))
        #expect(done.output.contains("Remove 2 items from iCloud and approve these rules? [y/N]"))
        #expect(done.output.contains("stay on this Mac but disappear from iCloud and your other devices"))
    }

    /// Whoever says yes approves every rule in there, also those that match nothing yet.
    @Test func showsTheRulesThatItAsksToApprove() throws {
        temp.file(".icloudignore", "# big\r\n*.pages\r\n"); temp.file("shared/.icloudignore", "ก*.key\n# \u{1B}[2K hidden\nx\u{2028}!a/\n")
        for command in ["check", "apply", "watch"] {
            let shown = try ifence(command, answer: "n\n").output
            for line in ["# big\n", "*.pages\n", "ก*.key\n", "# \\u{1B}[2K hidden\n", "x\\u{2028}!a/\n", "Nothing to remove from iCloud now.\n"] {
                #expect(shown.contains(line), "missing: \(line) in \(shown)")
            }
        }
        try ifence("apply", "--yes")
        #expect(try ifence("check").output.contains("shared/.icloudignore: approved") && !ifence("check").output.contains(".key"))
    }

    @Test func skipsLinksAndIncompleteFolders() throws {
        temp.file(".icloudignore", "node_modules\n*.log\n")
        temp.folder("target"); temp.folder("a"); temp.link("a/node_modules", to: temp["target"])
        temp.file("important.txt"); link(temp["important.txt"], temp["x.log"])
        temp.file("b/node_modules/deep/.x.icloud"); temp.folder("c/node_modules")
        let done = try ifence("apply", "--yes")
        #expect(done.status == 0 && done.errors.isEmpty && done.output.contains("Fenced 1 item"))   // as it should be, no failure
        #expect(temp.isFenced("c/node_modules"))
        for name in ["a/node_modules", "target", "b/node_modules", "x.log", ""] { #expect(temp.isUntouched(name)) }
    }

    /// What it cannot do is listed before the question, and the question does not count it.
    @Test func offersNothingThatItCannotDo() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("a/node_modules"); temp.folder("b/node_modules"); chmod(temp["a/node_modules"], 0o500)
        defer { chmod(temp["a/node_modules"], 0o700) }
        let done = try ifence("apply", answer: "y\n")
        #expect(done.output.contains("a/node_modules: no permission") && done.output.contains("Remove 1 item from iCloud"))
        #expect(done.status == 1 && done.errors.contains("may still sync"))
        #expect(temp.isFenced("b/node_modules") && temp.isUntouched("a/node_modules"))
    }

    @Test func undoTellsWhatItCouldNotChange() throws {
        temp.file(".icloudignore", "a/\nb/\n"); temp.folder("a"); temp.folder("b")
        try ifence("apply", "--yes")
        chmod(temp["a"], 0o500)
        defer { chmod(temp["a"], 0o700) }
        let done = try ifence("undo", "--yes")
        #expect(done.status == 1 && done.errors.contains("not changed: a: no permission") && !done.output.contains("Done."))
        #expect(temp.isFenced("a") && temp.isUntouched("b"))
    }

    @Test func undoTellsWhenItCouldNotSeeEverything() throws {
        temp.file(".icloudignore", "a/\n"); temp.folder("a"); temp.folder("closed")
        try ifence("apply", "--yes")
        chmod(temp["closed"], 0)
        defer { chmod(temp["closed"], 0o700) }
        let done = try ifence("undo", "--yes")
        #expect(temp.isUntouched("a") && done.status == 1 && done.errors.contains("may still be fenced"))
        let again = try ifence("undo", "--yes")
        #expect(again.status == 1 && again.output.contains("closed: no permission") && !again.output.contains("Nothing is fenced"))
        #expect(again.errors.contains("may still be fenced"))
    }

    /// The heading and the sentence give the same size, also when an item lies in another one.
    @Test func undoTellsWhatICloudUploads() throws {
        temp.file(".icloudignore", "a/\nb/\n"); temp.file("a/b/c", String(repeating: "x", count: 2_000))
        try ifence("apply", "--yes")
        for name in [Attribute.fenced, Attribute.ignore] { try Disk.set(name, to: "1", on: temp["a/b"]) }
        let done = try ifence("undo", answer: "n\n")
        #expect(done.output.contains("Will sync to iCloud again: 2 items, 2 kB") && done.output.contains("not in iCloud Drive, so nothing is uploaded now"))
        #expect(done.output.contains("The approval of 1 rule file is withdrawn.") && done.output.contains("Let 2 items sync again? [y/N]"))
    }

    @Test func applyNamesTheRuleFileThatItCannotApprove() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("node_modules"); temp.file("shared/.icloudignore", "x/\n")
        chmod(temp["shared/.icloudignore"], 0o444)
        let done = try ifence("apply", "--yes")
        #expect(done.status == 1 && done.errors.contains("not done: shared/.icloudignore: no permission") && temp.isFenced("node_modules"))
    }

    /// A script has to learn that something that matches may still sync.
    @Test func applyTellsWhenItCouldNotSeeEverything() throws {
        for name in ["rules", "folder"] { temp.file(name + "/.icloudignore", "node_modules/\n"); temp.folder(name + "/node_modules") }
        temp.file("rules/a/..icloudignore.icloud"); temp.folder("folder/closed"); chmod(temp["folder/closed"], 0)
        defer { chmod(temp["folder/closed"], 0o700) }
        for name in ["rules", "folder"] {
            let done = try ifence("apply", name, "--yes")
            #expect(done.status == 1 && done.errors.contains("may still sync") && temp.isFenced(name + "/node_modules"))
        }
        rename(temp["rules/.icloudignore"], temp["rules/..icloudignore.icloud"])
        let shown = try ifence("check", "rules")   // the rule is still there, only not on this Mac
        #expect(shown.output.contains("No rule that can be read matches, but they stay fenced: 1 item") && !shown.output.contains("any more"))
    }

    /// What lies in a fenced folder does not sync, whatever happens to its own marks.
    @Test func undoInAFencedFolderPromisesNoUpload() throws {
        temp.fence("web/dist", at: "x"); temp.fence("web", at: "x")
        let done = try ifence("undo", "web/dist", "--yes")
        #expect(done.status == 0 && temp.isUntouched("web/dist") && temp.isFenced("web"))
        #expect(done.output.contains(temp["web"] + " is out of iCloud, with everything in it, so nothing is uploaded now."))
    }

    @Test func undoWarnsAboutApprovedRulesFurtherUp() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("a/node_modules/b")
        try ifence("apply", "--yes")
        let inside = try ifence("undo", "a/node_modules/b", "--yes")   // nothing to undo in there, but it does not sync either
        #expect(inside.output.contains("Nothing is fenced in") && inside.output.contains("a/node_modules is out of iCloud"))
        let done = try ifence("undo", "a", "--yes")
        #expect(done.status == 0 && temp.isUntouched("a/node_modules"))
        #expect(done.output.contains(temp[".icloudignore"]))
    }

    // MARK: watch

    @Test func watchFencesNewFoldersAndStopsWhenRulesChange() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("old/node_modules")
        let watch = try Running(Self.program, ["watch", temp.path, "--yes"])
        try #require(watch.waits(for: "Watching"))
        #expect(temp.isFenced("old/node_modules"))
        temp.folder("new/node_modules")
        try #require(watch.waits(5, for: "new/node_modules"))
        #expect(temp.isFenced("new/node_modules"))

        temp.file(".icloudignore", "node_modules/\ndist/\n")
        try #require(watch.waits(for: ".icloudignore is not approved. Nothing in its folder is fenced"))
        temp.folder("later/node_modules"); temp.folder("dist")
        usleep(1_500_000)
        #expect(temp.isUntouched("later/node_modules") && temp.isUntouched("dist"))
        temp.folder("later/other")
        #expect(try ifence("check").output.contains("not approved"))

        let before = watch.output.count
        #expect(try ifence("apply", "--yes").status == 0)
        try #require(watch.waits(for: "All rules are approved.", after: before))
        temp.folder("last/node_modules")
        try #require(watch.waits(for: "last/node_modules"))
        #expect(watch.isRunning)
    }

    @Test func watchSaysWhyRulesCannotBeUsed() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.file("a/.icloudignore", "x/\n")
        let watch = try Running(Self.program, ["watch", "--yes"], in: temp.path)
        try #require(watch.waits(for: "Watching"))
        rename(temp["a/.icloudignore"], temp["a/..icloudignore.icloud"])   // what macOS did when it freed space
        try #require(watch.waits(for: "a/.icloudignore cannot be used: not fully downloaded"))
    }

    @Test func watchAlwaysAsksFirst() throws {
        temp.file(".icloudignore", "node_modules/\n")
        try ifence("apply", "--yes")   // all rules are approved now, and nothing matches yet
        let watch = try Running(Self.program, ["watch"], in: temp.path)
        try #require(watch.waits(for: "Watch for new items? [y/N]"))
        #expect(watch.exitStatus() == 1)
    }

    @Test func watchTellsWhatItCannotFenceAndEndsWhenItMayNotLook() throws {
        temp.file("root/.icloudignore", "node_modules/\n")
        let watch = try Running(Self.program, ["watch", temp["root"], "--yes"])
        try #require(watch.waits(for: "Watching"))
        temp.file("root/a/node_modules/.x.icloud")
        try #require(watch.waits(for: "Not fenced: a/node_modules: not fully downloaded"))
        chmod(temp["root"], 0)
        defer { chmod(temp["root"], 0o700) }
        try #require(watch.waits(for: "cannot read " + temp["root"]))
        #expect(watch.exitStatus() == 1)
    }

    /// Those of the folder itself. Others further down do not make up for them, and may wait at the same time.
    @Test func watchTellsWhenRulesAreMissing() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.file("sub/.icloudignore", "dist/\n")
        let watch = try Running(Self.program, ["watch", "--yes"], in: temp.path)
        try #require(watch.waits(for: "All rules are approved."))
        unlink(temp[".icloudignore"])
        try #require(watch.waits(for: "The .icloudignore in \(temp.path) is not found any more. Its rules fence nothing new."))
        temp.file("sub/.icloudignore", "other/\n")
        try #require(watch.waits(for: "sub/.icloudignore is not approved."))
        #expect(watch.output.components(separatedBy: "All rules are approved.").count == 2)   // said once, before
        unlink(temp["sub/.icloudignore"])
        try #require(watch.waits(for: "No .icloudignore is left in \(temp.path). Nothing new is fenced."))
    }

    @Test func watchEndsWhenTheFolderIsMoved() throws {
        temp.file("root/.icloudignore", "node_modules/\n")
        let watch = try Running(Self.program, ["watch", temp["root"], "--yes"])
        try #require(watch.waits(for: "Watching"))
        rename(temp["root"], temp["moved"])
        try #require(watch.waits(for: "moved or deleted"))
        #expect(watch.exitStatus() == 1)
    }

    // MARK: arguments

    @Test func explainsItself() throws {
        #expect(try ifence("--help").output.contains("undo") && ifence("--help").status == 0)
        for wrong in [[], ["fly"], ["check", "--force"], ["check", "a", "b"]] {
            let done = try run(Self.program, wrong, in: temp.path)
            #expect(done.status == 2 && done.errors.contains("apply"))
        }
        temp.folder("closed/inside"); chmod(temp["closed"], 0)
        defer { chmod(temp["closed"], 0o700) }
        for path in ["nothing", "closed/inside"] {   // for one of them, "not there" would be wrong
            let missing = try ifence("check", path)
            #expect(missing.status == 1 && missing.errors.contains(path + ": not found, or no access"))
        }
        temp.file("file")
        for command in ["init", "check"] { #expect(try ifence(command, "file").errors.contains("not a folder")) }
        temp.file("help/.icloudignore", "a/\n")   // a folder may have this name
        #expect(try ifence("check", "help").output.contains("Rules in") && ifence("help").output.contains("usage"))
    }

    /// Typed as it stands, a hint has to be about the same folder.
    @Test func hintsNameTheFolder() throws {
        temp.folder("it's ก")
        for (arguments, named) in [([], "\n"), (["it's ก"], #" 'it'\''s ก'"# + "\n")] {
            let missing = try run(Self.program, ["check"] + arguments, in: temp.path)
            #expect(missing.errors.hasSuffix(": ifence init" + named), "\(missing.errors)")
            let made = try run(Self.program, ["init"] + arguments, in: temp.path)
            #expect(String(decoding: made.output, as: UTF8.self).hasSuffix(": ifence check" + named))
        }
        let watch = try Running(Self.program, ["watch", "it's ก", "--yes"], in: temp.path)
        try #require(watch.waits(for: "Watching"))
        temp.file("it's ก/.icloudignore", "changed/\n")
        try #require(watch.waits(for: #": ifence apply 'it'\''s ก'"#))
    }

    @Test func worksOnTheCurrentFolderAndThroughLinks() throws {
        temp.file("real/.icloudignore", "node_modules/\n"); temp.folder("real/node_modules"); temp.link("link", to: temp["real"])
        #expect(try ifence("apply", "link", "--yes").status == 0)
        #expect(temp.isFenced("real/node_modules") && temp.isUntouched("link"))
        #expect(try ifence("undo", "--yes", in: temp["real"]).status == 0)
        #expect(temp.isUntouched("real/node_modules"))
    }
}

/// A program that keeps running. Ends with the test.
private final class Running {
    private let process = Process()
    private let temp = TempFolder()

    init(_ program: String, _ arguments: [String], in folder: String? = nil) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")   // ends by itself when the tests are interrupted: Control-C does not reach it
        process.arguments = ["-e", "alarm 600; exec @ARGV", program] + arguments
        if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle(forWritingAtPath: temp.file("out", ""))
        process.standardError = process.standardOutput
        try process.run()
    }

    deinit { process.terminate(); process.waitUntilExit() }

    var isRunning: Bool { process.isRunning }
    var output: String { (try? String(contentsOfFile: temp["out"], encoding: .utf8)) ?? "" }

    func waits(_ seconds: Double = 10, for text: String, after start: Int = 0) -> Bool {
        let end = Date() + seconds
        while Date() < end {
            if output.dropFirst(start).contains(text) { return true }
            usleep(20_000)
        }
        print("waited in vain for \(text) in: \(output)")
        return false
    }

    /// nil if it goes on running.
    func exitStatus() -> Int32? {
        let end = Date() + 10
        while process.isRunning { if Date() > end { return nil }; usleep(20_000) }
        return process.terminationStatus
    }
}
