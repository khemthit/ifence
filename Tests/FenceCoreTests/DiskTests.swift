import Foundation
import Testing
@testable import FenceCore

/// Swift's String equality ignores how letters are composed. The disk does not, so tests compare bytes.
func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

@Suite struct DiskTests {
    let temp = TempFolder()

    @Test func looksAtTheItemItselfAndNeverBehindALink() throws {
        temp.file("folder/a.txt", "12345")
        symlink(temp["folder"], temp["link"])
        mkfifo(temp["pipe"], 0o600)
        #expect(try Disk.info(temp["folder"])?.kind == .folder)
        let file = try #require(try Disk.info(temp["folder/a.txt"]))
        #expect(file.kind == .file && file.size == 5 && file.name == "a.txt" && !file.isDataless)
        #expect(try Disk.info(temp["link"])?.kind == .link)
        #expect(try Disk.info(temp["pipe"])?.kind == .other)
        #expect(try Disk.info(temp["nothing"]) == nil)
        #expect(try Disk.info(temp["folder/a.txt/below"]) == nil)
        #expect(throws: Reason.link) { try Disk.list(temp["link"]) }
    }

    @Test func listsNamesExactlyAsStored() throws {
        let names = ["cafe\u{301}", "กี่ครั้ง", "\u{0E35}x", ".hidden", "a b\n"]
        for name in names { temp.file(name) }
        #expect(try Set(Disk.list(temp.path).map { bytes($0.name) }) == Set(names.map(bytes)))
        #expect(throws: Reason.vanished) { try Disk.list(temp["nothing"]) }
    }

    @Test func datalessComesFromTheStatusFlags() {
        // No program can set this flag on a real file, so the check is tested on a made-up status.
        var status = stat()
        #expect(!Disk.Info(name: "a", status).isDataless)
        status.st_flags = UInt32(UF_HIDDEN)
        #expect(!Disk.Info(name: "a", status).isDataless)
        status.st_flags = 0x4000_0000
        #expect(Disk.Info(name: "a", status).isDataless)
        status.st_flags = 0x4000_0000 | UInt32(UF_HIDDEN)
        #expect(Disk.Info(name: "a", status).isDataless)
    }

    @Test func opensNoFolderThatIsOnlyInICloud() throws {
        temp.file("a/b"); temp.evict("a")
        #expect(throws: Reason.notDownloaded) { try Disk.list(temp["a"]) }
        #expect(throws: Reason.notDownloaded) { try Disk.size(of: temp.path, complete: true) }
    }

    @Test(arguments: [(".x.icloud", "x"), (".node_modules.icloud", "node_modules"), (".\u{0E35}ก.icloud", "\u{0E35}ก"),
                      (".icloud", nil), ("x.icloud", nil), (".x.icloud2", nil), ("..icloud", nil)] as [(String, String?)])
    func oldPlaceholdersNameTheMissingItem(name: String, missing: String?) {
        #expect(Disk.Info(name: name, stat()).missingName.map(bytes) == missing.map(bytes))
    }

    @Test func downloadsAreSwitchedOffBeforeTheFirstLook() throws {
        _ = try Disk.info(temp.path)
        #expect(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        #expect(Reason(errno: EDEADLK) == .notDownloaded)
    }

    @Test func attributesStayOnTheLinkItself() throws {
        temp.folder("target")
        symlink(temp["target"], temp["link"])
        try Disk.set(Attribute.fenced, to: "v", on: temp["link"])
        #expect(try Disk.attribute(Attribute.fenced, of: temp["link"]) == "v")
        #expect(try Disk.attribute(Attribute.fenced, of: temp["target"]) == nil)
        try Disk.remove(Attribute.fenced, from: temp["link"])
        try Disk.remove(Attribute.fenced, from: temp["link"])   // missing is fine
        #expect(try Disk.attribute(Attribute.fenced, of: temp["link"]) == nil)
    }

    @Test func attributeNamesAndBytesAreExact() throws {
        #expect(Attribute.ignore == "com.apple.fileprovider.ignore#P")
        #expect(Attribute.fenced == "local.ifence")
        #expect(Attribute.approved == "local.ifence.approved")
        temp.folder("a")
        try Disk.set(Attribute.ignore, to: "1", on: temp["a"], onlyIfMissing: true)
        let hex = try run("/usr/bin/xattr", ["-px", Attribute.ignore, temp["a"]]).output   // read by another program
        #expect(String(decoding: hex, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "31")
        #expect(throws: Reason.system(EEXIST)) { try Disk.set(Attribute.ignore, to: "1", on: temp["a"], onlyIfMissing: true) }
        try Disk.set(Attribute.ignore, to: String(repeating: "x", count: 5000), on: temp["a"])
        #expect(try Disk.attribute(Attribute.ignore, of: temp["a"]) != nil)   // set by somebody else, still there
    }

    @Test func tellsWhyAFolderCannotBeRead() throws {
        let locked = temp.folder("locked")
        chmod(locked, 0)
        defer { chmod(locked, 0o700) }
        #expect(throws: Reason.noPermission) { try Disk.list(locked) }
        #expect(Reason(errno: EPERM) == .notAllowed && Reason(errno: ENOSPC) == .system(ENOSPC))
    }

    @Test func pathsAreCutBetweenBytes() {
        // For Character, a Thai vowel at the start of a name melts into the slash before it.
        #expect(names(of: "/r/a/\u{0E35}x/b", below: "/r")?.map(bytes) == ["a", "\u{0E35}x", "b"].map(bytes))
        #expect(names(of: "/r/\u{0E35}x", below: "/r")?.count == 1)
        #expect(names(of: "/r", below: "/r") == [])
        #expect(names(of: "/rest/a", below: "/r") == nil)
        #expect(names(of: "/other", below: "/r") == nil)
    }
}
