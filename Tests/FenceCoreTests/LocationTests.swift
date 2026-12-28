import Foundation
import Testing
@testable import FenceCore

@Suite struct LocationTests {
    /// iCloud Drive has a Trash of its own.
    @Test func knowsTheTrash() {
        for path in ["/Users/a/.Trash/old", "/Users/a/Library/Mobile Documents/com~apple~CloudDocs/.Trash/old/b", "/Volumes/Disk/.Trashes/501/old"] { #expect(isInTrash(path), "\(path)") }
        for path in ["/Users/a/Trash/old", "/Users/a/.Trash2", "/Users/a/b.Trash"] { #expect(!isInTrash(path), "\(path)") }
    }

    let temp = TempFolder()

    @Test func realPathsHaveNoLinksAndTheSpellingOnDisk() {
        temp.folder("Projects/กี่"); temp.link("link", to: temp["Projects"])
        #expect(realPath(temp["link/กี่"]) == temp["Projects/กี่"])
        #expect(realPath(temp["pROJECTS"] + "/") == temp["Projects"])
        #expect(realPath(temp["nothing"]) == nil)
    }

    @Test func iCloudIsMobileDocumentsAndNotAnotherProvider() {
        let home = temp.path
        for folder in ["Library/Mobile Documents/com~apple~CloudDocs/Projects", "Library/Mobile Documents X/a",
                       "Library/CloudStorage/GoogleDrive-x/a", "Desktop/a", "Projects"] { temp.folder(folder) }
        #expect(isInICloud(temp["Library/Mobile Documents/com~apple~CloudDocs/Projects"], home: home))
        #expect(isInICloud(temp["Library/Mobile Documents/com~apple~CloudDocs"], home: home))
        #expect(isInICloud(temp["Library/Mobile Documents/iCloud~md~obsidian/Documents"], home: home))   // apps have places of their own
        for folder in ["Library/Mobile Documents X/a", "Library/CloudStorage/GoogleDrive-x/a", "Desktop/a", "Projects"] {
            #expect(!isInICloud(temp[folder], home: home) && !touchesICloud(temp[folder], home: home))
        }
        for folder in [home, temp["Library"], temp["Library/Mobile Documents"], temp["Library/Mobile Documents/com~apple~CloudDocs/Projects"]] { #expect(touchesICloud(folder, home: home)) }
        for folder in [home, temp["Library/Mobile Documents"]] { #expect(!isInICloud(folder, home: home)) }   // around iCloud Drive, and not in it
    }

    @Test func aHomeBehindALinkIsTheSameHome() {
        temp.folder("disk/home/Library/Mobile Documents/com~apple~CloudDocs/Projects"); temp.link("home", to: temp["disk/home"])
        let folder = temp["disk/home/Library/Mobile Documents/com~apple~CloudDocs/Projects"]
        #expect(isInICloud(folder, home: temp["home"]) && touchesICloud(temp["disk"], home: temp["home"]))
    }

    @Test func overlapsWithItselfAndEverythingAboveAndBelow() {
        #expect(overlap("/a/b", "/a/b") && overlap("/a/b", "/a") && overlap("/a", "/a/b"))
        #expect(!overlap("/a/b", "/a/bc") && !overlap("/a/b", "/a/c"))
    }

    @Test func findsTheFencedFolderAround() throws {
        temp.folder("a/node_modules/x/y")
        #expect(ignoredItem(around: temp["a/node_modules/x/y"]) == nil)
        try Disk.set(Attribute.ignore, to: "1", on: temp["a/node_modules"])
        #expect(ignoredItem(around: temp["a/node_modules/x/y"]) == temp["a/node_modules"])
        #expect(ignoredItem(around: temp["a/node_modules"]) == temp["a/node_modules"])
        #expect(ignoredItem(around: temp["a"]) == nil)
    }

    @Test func findsApprovedRulesFurtherUp() throws {
        temp.file(".icloudignore", "a/\n"); temp.folder("x/y")
        #expect(approvedRules(above: temp["x/y"]) == [])
        try #require(RuleFile.load(from: temp.path)).approve()
        #expect(approvedRules(above: temp["x/y"]) == [temp[".icloudignore"]])
        #expect(approvedRules(above: temp.path) == [])
    }

    @Test func sizesReadLikeInFinder() {
        #expect(sizeText(3_200_000_000) == "3.2 GB" && sizeText(2000) == "2 kB" && sizeText(0) == "0 bytes")
    }
}
