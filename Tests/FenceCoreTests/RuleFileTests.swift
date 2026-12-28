import Foundation
import Testing
@testable import FenceCore

@Suite struct RuleFileTests {
    let temp = TempFolder()

    func state(_ folder: String = "") -> RuleFile.State? { RuleFile.load(from: folder.isEmpty ? temp.path : temp[folder])?.state }
    func load(_ folder: String = "") throws -> RuleFile {
        try #require(RuleFile.load(from: folder.isEmpty ? temp.path : temp[folder]))
    }

    @Test func countsAsApprovedOnlyWithTheFingerprintOfItsContent() throws {
        #expect(state() == nil)
        temp.file(".icloudignore", "node_modules/\n")
        #expect(state() == .notApproved)
        try load().approve()
        #expect(state() == .approved)
        let file = try load()
        #expect(file.text == "node_modules/\n" && file.rules.map(\.text) == ["node_modules/"])

        // Written in place, so that the attribute stays while the rules change.
        let handle = try #require(FileHandle(forWritingAtPath: temp[".icloudignore"]))
        handle.seekToEndOfFile()
        handle.write(Data("dist/\n".utf8))
        #expect(try Disk.attribute(Attribute.approved, of: temp[".icloudignore"]) != nil)
        #expect(state() == .notApproved)
    }

    @Test func approvesWhatWasReadNotWhatIsThereNow() throws {
        temp.file(".icloudignore", "node_modules/\n")
        let seen = try load()
        temp.file(".icloudignore", "*\n")
        try seen.approve()
        #expect(state() == .notApproved)
    }

    @Test func approvingAgainWritesNothing() throws {
        temp.file(".icloudignore", "a/\n")
        try load().approve()
        let before = temp.snapshot(changeTimes: true)
        usleep(20_000)
        try load().approve()
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    @Test func aCopyInAnotherFolderIsNotApproved() throws {
        temp.file("a/.icloudignore", "node_modules/\n")
        try load("a").approve()
        #expect(try run("/bin/cp", ["-Rp", temp["a"], temp["copy"]]).status == 0)
        #expect(try Disk.attribute(Attribute.approved, of: temp["copy/.icloudignore"]) != nil)
        #expect(state("copy") == .notApproved)
        rename(temp["a"], temp["renamed"])
        #expect(state("renamed") == .approved)
    }

    @Test func refusesWhatItCannotReadSafely() throws {
        temp.file("real", "node_modules/\n")
        temp.folder("link"); symlink(temp["real"], temp["link/.icloudignore"])
        #expect(state("link") == .unreadable(.link))
        temp.file("evicted/..icloudignore.icloud")
        #expect(state("evicted") == .unreadable(.notDownloaded))
        temp.file("dataless/.icloudignore", "a/\n"); temp.evict("dataless/.icloudignore")
        #expect(state("dataless") == .unreadable(.notDownloaded))
        temp.folder("folder/.icloudignore")
        #expect(state("folder") != nil && state("folder") != .notApproved)
        chmod(temp.file("locked/.icloudignore", "a/\n"), 0)
        #expect(state("locked") == .unreadable(.noPermission))
        temp.folder("pipe"); mkfifo(temp["pipe/.icloudignore"], 0o600)   // must not wait for a writer
        #expect(state("pipe") != nil && state("pipe") != .notApproved)
    }

    @Test func neverOverwritesAnExistingFile() throws {
        try RuleFile.create(in: temp.path, text: "a/\n")
        #expect(state() == .notApproved)
        #expect(throws: Reason.system(EEXIST)) { try RuleFile.create(in: temp.path, text: "b/\n") }
        #expect(RuleFile.load(from: temp.path)?.text == "a/\n")
        temp.file("evicted/..icloudignore.icloud")
        #expect(throws: Reason.system(EEXIST)) { try RuleFile.create(in: temp["evicted"], text: "b/\n") }
        #expect(try Disk.info(temp["evicted/.icloudignore"]) == nil)
        temp.folder("link"); symlink(temp["nowhere"], temp["link/.icloudignore"])
        #expect(throws: Reason.system(EEXIST)) { try RuleFile.create(in: temp["link"], text: "b/\n") }
        #expect(try Disk.info(temp["nowhere"]) == nil)
    }

    /// Whoever approves rules has to see them as they are read. Only a line feed ends a line, whatever else looks like it,
    /// and some characters cannot be seen or turn the direction of writing.
    @Test func showsWhatCannotBeSeen() throws {
        temp.file(".icloudignore", "\u{FEFF}# a\u{2028}b\u{2029}/\r\nx\r!dist/\n!\u{202E}y\t/\nก\u{200B}ขี่/\n")
        #expect(try load().lines == [#"# a\u{2028}b\u{2029}/"#, #"x\u{D}!dist/"#, "!\\u{202E}y\t/", #"ก\u{200B}ขี่/"#, ""])
        #expect(try load().rules.count == 3)
    }

    @Test func ruleSetsAreTheRequestedOnes() {
        #expect(RuleSet.node.rules == ["node_modules/", ".next/"])
        #expect(RuleSet.python.rules == [".venv/", "__pycache__/"])
        #expect(RuleSet.terraform.rules == [".terraform/"])
        func rules(_ sets: [RuleSet]) -> [String] { Rule.parse(Data(RuleSet.text(for: sets).utf8)).map(\.text) }
        #expect(rules(RuleSet.allCases) == ["node_modules/", ".next/", ".venv/", "__pycache__/", ".terraform/"])
        #expect(rules([.python]) == [".venv/", "__pycache__/"])
    }
}
