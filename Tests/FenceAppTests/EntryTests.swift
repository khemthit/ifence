import Foundation
import Testing
@testable import FenceApp
@testable import FenceCore

/// The list of a folder in words, for whoever does not know the syntax.
@Suite struct EntryTests {
    let temp = TempFolder()

    private func entries(_ rules: String) throws -> [Entry] {
        temp.file(".icloudignore", rules)
        let scan = try Scan(of: temp.path), file = try #require(scan.original)
        return Entry.list(file.ruleTexts, items: scan.items(of: file))
    }

    @Test func aListInWords() throws {
        for folder in ["app/node_modules", "web/node_modules", "web/.next", "api/.venv", "booking/build", "app3/node_modules"] { temp.folder(folder) }
        temp.file("web/.next/a", "four")
        let entries = try entries("# mine\n.venv/\nnode_modules/\n*.log\n.next/\n/booking/build/\nnode_modules/\n!/app3/node_modules/**\n!/app3/node_modules/\n[ab]c\n")
        #expect(entries.map(\.title) == [".venv", "Web packages and build files", "*.log", "booking/build", "app3/node_modules", "[ab]c"])
        #expect(entries.map(\.words) == ["every folder with this name", "node_modules, .next", "everything that ends like this", "only this folder", "stays in iCloud", "a pattern"])
        #expect(entries.map(\.rules) == [[".venv/"], ["node_modules/", ".next/"], ["*.log"], ["/booking/build/"], ["!/app3/node_modules/**", "!/app3/node_modules/"], ["[ab]c"]])
        #expect(entries.map { $0.items.map(\.name) } == [["api/.venv"], ["web/.next", "app/node_modules", "app3/node_modules", "web/node_modules"], [], ["booking/build"], [], []])   // the biggest first
        #expect(entries.map(\.isException) == [false, false, false, false, true, false])
    }

    @Test(arguments: [("dist", "dist", "everything with this name"), ("tmp*/", "tmp*", "every folder that begins like this"), ("*cache*", "*cache*", "everything with this in its name"),
                      ("/a.txt", "a.txt", "only this one"), ("/logs/**", "logs", "everything in it"), ("*", "Everything", "in this folder"), ("!keep.log", "keep.log", "everything with this name stays in iCloud"),
                      ("!/a/**", "a", "everything in it stays in iCloud"), ("a\u{200B}b/", #"a\u{200B}b"#, "every folder with this name"),
                      ("!\u{0E34}x", "\u{0E34}x", "everything with this name stays in iCloud"), (#"a\ b"#, "a b", "everything with this name")])
    func aRuleInWords(rule: String, title: String, words: String) throws {
        let entry = try #require(try entries(rule + "\n").first)
        #expect(entry.title == title && entry.words == words && entry.isException == words.contains("stays"), "\(entry)")
    }

    /// Only one of the two rules of the kind: nobody may think that the other one counts as well.
    @Test func aKindIsOnlyNamedWhenAllOfItIsThere() throws {
        #expect(try entries("node_modules/\n").map(\.title) == ["node_modules"])
    }
}
