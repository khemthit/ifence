import Foundation
import Testing
@testable import FenceCore

/// Rules that are added and taken away in the app.
@Suite struct RuleChangesTests {
    let temp = TempFolder()

    func changes(remove: [String] = [], add: [String] = []) -> RuleChanges {
        var changes = RuleChanges()
        changes.removed = Set(remove)
        add.forEach { changes.add($0) }
        return changes
    }

    func applied(_ changes: RuleChanges, to text: String) -> String { String(decoding: changes.applied(to: Data(text.utf8)), as: UTF8.self) }

    func scan(_ changes: RuleChanges = RuleChanges()) throws -> Scan { try Scan(of: temp.path, changes: changes) }

    // MARK: the text

    @Test func touchesNoOtherLine() {
        let mark = Data([0xEF, 0xBB, 0xBF]), odd = Data("caf".utf8) + Data([0xE9]) + Data("/\r\n".utf8)
        let old = mark + Data("dist/\r\n# mine\r\n\r\n".utf8) + odd + Data("dist/\n[broken\r\n!keep/\r\nlast".utf8)
        #expect(RuleChanges().applied(to: old) == old)
        #expect(changes(remove: ["dist/"], add: ["ครั้งที่/"]).applied(to: old)
            == mark + Data("# mine\r\n\r\n".utf8) + odd + Data("[broken\r\n!keep/\r\nlast\nครั้งที่/\n".utf8))
    }

    /// The last rule wins, so new ones go to the end. The exceptions that stand there stay in force: Sync Again has written them.
    @Test func newRulesGoAboveTheExceptionsAtTheEnd() {
        let new = changes(add: ["dist/"])
        #expect(applied(new, to: "") == "dist/\n")
        #expect(applied(new, to: "a/") == "a/\ndist/\n")
        #expect(applied(new, to: "a/\n\n# end\n") == "a/\n\n# end\ndist/\n")
        #expect(applied(new, to: "# only\n!x\n") == "# only\ndist/\n!x\n")
        #expect(applied(new, to: "\u{FEFF}!x\n") == "\u{FEFF}dist/\n!x\n")
        #expect(applied(changes(add: ["dist/", "!b", "c"]), to: "*.log\n# but\n!x.log\nlib/\n!y") == "*.log\n# but\n!x.log\nlib/\ndist/\nc\n!y\n!b\n")
        #expect(applied(new, to: "a/\n# but\n!x\n") == "a/\ndist/\n# but\n!x\n" && applied(new, to: "dist\n!dist\nb/\n") == "dist\n!dist\nb/\ndist/\n")
        #expect(applied(changes(add: ["!\u{E31}b", "a/"]), to: "") == "a/\n!\u{E31}b\n")   // a sign that melts into the one before it
        // One that is there already, but further up, does not win over what comes after it.
        #expect(applied(changes(remove: ["*.x"], add: ["*.x*", "!b"]), to: "*.x\n!b\nb/\n") == "!b\nb/\n*.x*\n!b\n")
        #expect(applied(changes(add: ["!y"]), to: "*.x\nb/\n!y\n!z\n") == "*.x\nb/\n!y\n!z\n" && applied(changes(add: ["b/"]), to: "b/\n*.x\n") == "b/\n*.x\n")
    }

    /// Whoever has chosen one certain thing wants it out, whatever was put back before. And the next exception wins over that.
    @Test func aLineForOnePlaceGoesToTheVeryEnd() {
        let back = "!/a/lib/**\n!/a/lib/\n"
        #expect(applied(changes(add: ["/a/lib/x/", "dist/"]), to: "lib/\n" + back) == "lib/\ndist/\n" + back + "/a/lib/x/\n")
        #expect(applied(changes(add: ["dist/", "/b", "!/c"]), to: "lib/\n/d/\n" + back + "/a/lib/x/\n") == "lib/\n/d/\ndist/\n" + back + "/a/lib/x/\n/b\n!/c\n")
        #expect(applied(changes(add: ["dist/"]), to: "lib/\n/d/\n") == "lib/\n/d/\ndist/\n")   // no exception is in danger
        // One that is there already counts only as long as no other one below it is about the same.
        for (line, other) in [("/a/lib/x/", back), ("/a/lib/x", "!x\n"), ("!/a/x/", "/a/x/\n"), ("!*.md", "/a/read.md\n"), ("!dist/", "a/d*/\n")] {
            #expect(applied(changes(add: [line]), to: line + "\n" + other) == line + "\n" + other + line + "\n", "\(line)")
        }
        for (line, other) in [("/a/lib/", "!/a/lib/x/\n!/b/\n"), ("!/a/x/", "/a/y/\n/a/\n"), ("!*.md", "/a/read.txt\n"), ("!keep.log", "dist/\n"), ("lib/", back)] {
            #expect(applied(changes(add: [line]), to: line + "\n" + other) == line + "\n" + other, "\(line)")
        }
        #expect(applied(changes(add: ["/a/x/", "!/a/x/"]), to: "!/a/x/\n") == "!/a/x/\n/a/x/\n!/a/x/\n")   // the last word counts here too
        // So does the line for everything, and one folder can be an exception from it.
        #expect(applied(changes(add: ["/*", "dist/"]), to: "lib/\n!/b/\n") == "lib/\ndist/\n!/b/\n/*\n" && applied(changes(add: ["!/b/"]), to: "!/b/\n/*\n") == "!/b/\n/*\n!/b/\n")
        // Some lists bring all folders back. A line for a name has to stand below that, also one that is there already.
        #expect(applied(changes(add: ["dist/", "x"]), to: "*.tmp\n!*/\n" + back) == "*.tmp\n!*/\ndist/\nx\n" + back)
        #expect(applied(changes(add: ["DIST/", "x"]), to: "x\nDIST/\n!dist/\n!/c\n") == "x\nDIST/\n!dist/\nDIST/\n!/c\n")
        for new in [["*.log", "!keep.log"], ["!keep.log", "*.log"]] {   // a new line for many wins over what stands above it as well
            #expect(applied(changes(add: new), to: "!keep.log\n*.tmp\n!b\n") == "!keep.log\n*.tmp\n*.log\n!b\n!keep.log\n")
        }
    }

    /// Sorted by an editor, for example, or with a line once more at the end. The last matching line wins.
    @Test func anExceptionThatHasLostIsFound() {
        func lost(_ now: [String], _ before: [String]?) -> Set<String> { RuleFile.overruled(in: now, before: before) }
        let before = ["*.log", "!keep.log", "!/a/dist/", "tmp/", "!*.md"]
        #expect(lost(before, before).isEmpty)
        #expect(lost(before.sorted(), before) == ["!keep.log", "!*.md"])   // nothing below the third one is about it
        #expect(lost(before + ["*.log"], before) == ["!keep.log", "!*.md"])
        #expect(lost(before + ["*.LOG", "dist"], before).isEmpty)   // those are news themselves
        #expect(lost(["*.log", "!keep.log", "*.log", "!keep.log"], ["*.log", "!keep.log"]).isEmpty)   // the last one of each counts
        #expect(lost(["!keep.log", "*.log"], ["!keep.log", "*.log"]).isEmpty && lost(["!keep.log"], ["*.log", "!keep.log"]).isEmpty)
        // Without a list of before, only what is certain.
        #expect(lost(["!keep.log", "!*.md", "!/a/dist/", "!/b/dist/", "*.log", "/a/dist"], nil) == ["!keep.log", "!/a/dist/"] && lost(before, nil).isEmpty)
        #expect(lost(["!/a/dist/**", "!/a/dist/", "dist/", "/b/", "!/b/x/**", "!/c/dist/**", "!/c/dist/"], nil) == ["!/a/dist/**", "!/a/dist/", "!/b/x/**"])
        // What lies in a folder leaves together with it, also when the line for the folder stands above the exception. Unless that stays itself.
        #expect(lost(["*.zip", "!keep.zip", "!/a/", "!/a/b/", "!c*", "/*"], nil) == ["!keep.zip", "!/a/", "!/a/b/", "!c*"])
        // Where one folder comes back below that line, the others count again in there.
        #expect(lost(["*.zip", "!keep.zip", "!/a/", "!/a/b/", "!c*", "/*", "!/d/"], nil) == ["!/a/", "!/a/b/"])
        #expect(lost(["*.zip", "!keep.zip", "/*", "!/d/", "/*"], nil) == ["!keep.zip", "!/d/"])
        #expect(lost(["*.zip", "!keep.zip", "/*", "!/one.txt"], nil) == ["!keep.zip"] && lost(["*.zip", "!keep.zip", "/*", "!d"], nil).isEmpty)   // one file brings nothing with it
        #expect(lost(["dist/", "!/a/dist/**"], nil) == ["!/a/dist/**"] && lost(["dist/*", "!/a/dist/**", "*", "!/b/", "!/b/**"], nil) == ["!/a/dist/**"])
        #expect(lost(["!/a/dist/**", "!/a/dist/", "dist/"], ["!/a/dist/**", "dist/", "!/a/dist/"]) == ["!/a/dist/**", "!/a/dist/"])
        #expect(lost(["*.log", "!keep.log", "/a/keep.log"], nil).isEmpty)   // it still counts everywhere else
        // The same for something that was chosen.
        #expect(lost(["/a/dist/", "/b", "dist/", "!dist/"], nil) == ["/a/dist/", "dist/"] && lost(["/a/dist/", "!dist/"], ["!dist/", "/a/dist/"]) == ["/a/dist/"])
        // And for a line that an exception takes all of. Not when something is left.
        #expect(lost(["keep.log", "tmp/", "!KEEP.log", "!tmp"], nil) == ["keep.log", "tmp/"])
        #expect(lost(["*.log", "!*.log", "a.b", "dist/", "!*/", "!*.*"], nil) == ["*.log", "a.b", "dist/"])
        for rules in [["tmp", "!tmp/"], ["tmp/", "!/a/tmp/**", "!/a/tmp/"], ["*.log", "!*log", "!a.log"], ["/a/x", "!x/"], ["*.tmp", "!*.tmp/"]] { #expect(lost(rules, nil).isEmpty, "\(rules)") }
        #expect(lost(["!tmp/", "**/tmp/"], nil) == ["!tmp/"] && lost(["!tmp/", "/*/tmp/", "/tmp/"], nil).isEmpty)
        // Nothing comes back from a folder that is out as a whole, wherever its line stands. An exception for that folder helps.
        #expect(lost(["build/", "!/build/keep/", "!/build/a/b/**", "!/build/a/b/", "!/c/build/x"], nil) == ["!/build/keep/", "!/build/a/b/**", "!/build/a/b/", "!/c/build/x"])
        #expect(lost(["!/build/keep/", "build/", "!/build/", "/other/x/"], nil).isEmpty)
        func around(_ exception: String, _ rules: [String]) -> String? { RuleFile.folderOut(around: exception, in: rules) }
        #expect(around("!/a/build/b/keep/", ["build/", "/a/"]) == "a" && around("!/a/build/b/**", ["b", "BUILD/"]) == "a/build" && around("!/a/b/**", ["b/"]) == "a/b")
        for (exception, rules) in [("!/a/b/", ["b/"]), ("!b/", ["/a/"]), ("/a/b/", ["/a/"]), ("!*", ["/a/"]), ("!/a/b", ["/a/", "!/a/"])] { #expect(around(exception, rules) == nil, "\(exception)") }
        let odd = "\u{0E34}x/"   // Swift takes this vowel for a part of the slash before it
        #expect(lost(["!/a/" + odd, odd], nil) == ["!/a/" + odd] && lost(["!/a/" + odd + "**", odd], nil) == ["!/a/" + odd + "**"])
    }

    /// What becomes of the things that an exception was for, when it goes.
    @Test func knowsWhatTheOtherLinesKeepOut() {
        for (rules, line) in [(["build/"], "!/a/build/"), (["build/", "!build/", "/A/build/"], "!/a/build/"), (["/a/", "!build/"], "!/a/build/"), (["dist"], "!dist/"), (["*"], "!dist/"),
                              (["a/dist/"], "!/a/dist/**"), (["*.log"], "!*.log"), (["dist/", "!/a/dist/"], "!dist/"), (["build/", "!/a/"], "!/a/build/x"), (["*.x*"], "!*.x*")] {
            #expect(RuleFile.keptOut([line], by: rules) == [line], "\(rules) \(line)")
        }
        for (rules, line) in [(["build/", "!build/"], "!/a/build/"), (["dist/"], "!dist"), (["dist", "!dist/"], "!dist"), (["/dist/", "/a/"], "!dist/"), (["/a/dist/x"], "!/a/dist/**"),
                              (["*.log"], "!*.tmp"), ([], "!dist/"), (["a", "/b/"], "!*"), (["/*/dist/"], "!dist/")] {
            #expect(RuleFile.keptOut([line], by: rules).isEmpty, "\(rules) \(line)")
        }
    }

    @Test func newRulesStayOutOfWhatSyncsAgain() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.folder("app/node_modules/x/dist"); temp.folder("web/dist")
        try SyncAgain(#require(try scan().apply().fenced.first), in: temp.path).perform()
        #expect(try scan(changes(add: ["dist/"])).matched.map(\.name) == ["web/dist"])
    }

    @Test func theLastWordCounts() {
        #expect(applied(changes(remove: ["a/"]), to: "a/\nb/\na/\n") == "b/\n")
        #expect(applied(changes(remove: ["a/"], add: ["a/"]), to: "a/\nb/\n") == "a/\nb/\n")
        #expect(applied(changes(add: ["a/", "c/", "c/"]), to: "a/\nb/\n") == "a/\nb/\nc/\n")   // is there already
    }

    /// A tick beside a rule. An exception that was typed again is there twice, and goes away as one.
    @Test func whatIsTakenAwayCanComeBack() throws {
        let text = "!b\nb/\n", file = try RuleFile(folder: temp.path, content: Data(text.utf8), isDraft: true)
        var changes = self.changes(add: ["!b", "c/"])
        #expect(changes.rules(with: file) == ["!b", "b/", "c/", "!b"] && changes.rules(with: nil) == ["c/", "!b"])
        changes.set("!b", isOn: false, in: file)
        #expect(changes.rules(with: file) == ["b/", "c/"] && applied(changes, to: text) == "b/\nc/\n")
        changes.set("c/", isOn: false, in: file); changes.set("!b", isOn: true, in: file)
        #expect(changes == RuleChanges())   // it is back at its place, and nothing is left of what was never in the file
        changes.set("x/", isOn: true, in: file); changes.set("b/", isOn: false, in: file); changes.set("y/", isOn: false, in: nil)
        #expect(changes.rules(with: file) == ["x/", "!b"])
    }

    @Test func takesOnlyWhatCanMatch() {
        #expect(RuleChanges.rules(in: "  dist/\r\n# remark\n\n[broken\n!\nb c/\u{2028}*.log") == ["dist/", "b c/", "*.log"])
        #expect(RuleChanges.rules(in: "a/ \t\nb\\  \nc\\") == ["a/", "b\\  "])   // a backslash protects the first space behind it
    }

    /// The ticks for ready-made rules stay as they are. Only what somebody typed can be taken away.
    @Test func aNewFileHasTheTicksAndTheRulesOfTheUser() throws {
        let new = changes(remove: ["node_modules/", "y/"], add: ["x/"]), found = try Scan(of: temp.path, draft: "node_modules/\n", changes: new)
        #expect(found.ruleFiles.map(\.text) == ["node_modules/\nx/\n"] && found.original == nil)
    }

    // MARK: a rule for something that was chosen

    /// Whoever chooses something in a panel does not know what a star or a backslash means in a rule.
    @Test(arguments: ["build", "a b", " a ", "[1]*?.txt", "!x", "#x", "#\u{0E34}x", "x\\", "\\!", "กี่ครั้ง", "A", "ends "], [true, false])
    func aRuleForAChosenItemMatchesNothingElse(name: String, isFolder: Bool) throws {
        for path in ["p/" + name, name, "p/q/" + name, "p/other", "other"] { if isFolder { temp.folder(path) } else { temp.file(path) } }
        func matched(isEverywhere: Bool) throws -> [String] {
            var changes = RuleChanges()
            changes.add(try #require(RuleChanges.rule(for: temp["p/" + name], in: temp.path, isEverywhere: isEverywhere)))
            return try scan(changes).matched.map(\.name).sorted()
        }
        #expect(try matched(isEverywhere: false) == ["p/" + name])
        #expect(try matched(isEverywhere: true) == [name, "p/" + name, "p/q/" + name].sorted())
    }

    @Test func aChosenItemHasToLieInTheFolder() throws {
        temp.folder("p/q"); temp.folder("other"); temp.file("p/two\nlines")
        for path in ["p", "other", "p/gone", "p/two\nlines"] { #expect(RuleChanges.rule(for: temp[path], in: temp["p"]) == nil, "\(path)") }
        #expect(RuleChanges.rule(for: temp["p/q"], in: temp["p"]) == "/q/")
        #expect(RuleChanges.rule(for: temp["p/q"], in: temp["p"], isEverywhere: true) == "q/")
    }

    // MARK: a rule in words

    /// For whoever does not know what a star or a slash means. nil is better than words that are nearly right.
    @Test(arguments: [
        ("node_modules/", .init(.named, "node_modules", isFolder: true)), ("Dist", .init(.named, "Dist")), ("**/x/", .init(.named, "x", isFolder: true)),
        ("!keep", .init(.named, "keep", isException: true)), ("*.log", .init(.ending, ".log")), ("*.tmp/", .init(.ending, ".tmp", isFolder: true)),
        ("~$*", .init(.beginning, "~$")), ("*cache*", .init(.containing, "cache")), ("*", .init(.everythingIn, "")), ("**", .init(.everythingIn, "")), ("/**", .init(.everythingIn, "")), ("/", nil),
        ("/dist/", .init(.at, "dist", isFolder: true)), ("app/dist", .init(.at, "app/dist")), ("!/app/dist/", .init(.at, "app/dist", isFolder: true, isException: true)),
        ("app/dist/**", .init(.everythingIn, "app/dist")), ("/app/*", .init(.everythingIn, "app")), ("/*", .init(.everythingIn, "")),
        ("a\\*b", .init(.named, "a*b")), ("\\!x", .init(.named, "!x")), ("*\\[1]", .init(.ending, "[1]")), ("a\\ ", .init(.named, "a ")), ("กี่ครั้ง/", .init(.named, "กี่ครั้ง", isFolder: true)),
        ("a?", nil), ("[ab]c", nil), ("a*b", nil), ("*a*b", nil), ("a/*/b", nil), ("a/**/b", nil), ("*/x", nil), ("a/*.log", nil), ("***", nil), ("app/*/", nil), ("a//b", nil), ("./a", nil), ("../\u{0E34}x", nil), (".", nil),
        ("*/", nil), ("\\A", nil), ("!*", .init(.everythingIn, "", isException: true)), ("!/*", nil), ("!a/*", nil), ("!a/**", .init(.everythingIn, "a", isException: true)),
    ] as [(String, RuleMeaning?)])
    func saysWhatARuleIsAbout(rule: String, meaning: RuleMeaning?) { #expect(RuleMeaning(rule) == meaning) }

    /// Every rule of up to four signs, compared with what it matches.
    @Test func theWordsAreTrue() {
        let signs = ["a", "b", "*", "/", "\\", "?", "!", "."], names = ["a", "b", "ab", "ba", "aab", "*", "a*", "!", "?a", ".a", "a.", "bb"]
        let paths = names + names.prefix(6).flatMap { name in names.map { name + "/" + $0 } } + ["a/b/a", "a/b/ab", "b/a/b/a"]
        var rules = [""], all: [String] = []
        for _ in 1...4 { rules = rules.flatMap { rule in signs.map { rule + $0 } }; all += rules }
        var known = 0, wrong: Set<String> = []
        for text in all {
            guard let meaning = RuleMeaning(text), let rule = Rule.parse(Data(text.utf8)).first else { continue }
            known += 1
            for path in paths {
                let parts = path.split(separator: "/").map(String.init)
                func isMeant(_ count: Int) -> Bool {
                    let name = parts[count - 1], path = parts[..<count].joined(separator: "/")
                    switch meaning.kind {
                    case .named: return name == meaning.name
                    case .beginning: return name.hasPrefix(meaning.name)
                    case .ending: return name.hasSuffix(meaning.name)
                    case .containing: return name.contains(meaning.name)
                    case .at: return path == meaning.name
                    case .everythingIn: return meaning.name.isEmpty || path.hasPrefix(meaning.name + "/")
                    }
                }
                func isMatched(_ count: Int) -> Bool { rule.matches(rule.nameOnly ? foldedName(parts[count - 1]) : foldedName(parts[..<count].joined(separator: "/"))) }
                // What lies in a folder goes along with it. An exception is about the item itself.
                let counts = rule.isException ? [parts.count] : Array(1...parts.count)
                if counts.contains(where: isMeant) != counts.contains(where: isMatched) { wrong.insert("\(text) \(meaning.kind) “\(meaning.name)” \(path)") }
            }
        }
        #expect(wrong.isEmpty && known > 500, "\(known), \(wrong.sorted().prefix(20))")
    }

    // MARK: ready-made rules

    /// Before anybody has ticked anything. What lies in something that goes is not counted, what is out already is.
    @Test func tellsWhatTheReadyMadeRulesWouldFind() throws {
        for folder in ["a/node_modules/x/node_modules", "b/node_modules", "b/.next", "c/__pycache__", "a/node_modules/y/.venv", "d/node_modules", "e/terraform"] { temp.folder(folder) }
        temp.fence("e/.venv", at: "2026-09-01T10:00:00Z"); temp.file("d/.icloudignore", "!node_modules/\n"); temp.file("f/.venv")
        let before = temp.snapshot(changeTimes: true)
        #expect(try RuleSet.found(in: temp.path) == ["node_modules/": 2, ".next/": 1, ".venv/": 1, "__pycache__/": 1])
        #expect(try RuleSet.found(in: temp["e/terraform"]) == [:] && temp.snapshot(changeTimes: true) == before)
        #expect(throws: Reason.vanished) { try RuleSet.found(in: temp["gone"]) }
        // Where there are rules already, only what those leave.
        temp.file(".icloudignore", ".next/\nc/\n!/b/node_modules/\n")
        #expect(try RuleSet.found(in: temp.path) == ["node_modules/": 1, ".venv/": 1])
        temp.file("e/..icloudignore.icloud")
        #expect(try RuleSet.found(in: temp["e"]) == [:])   // nobody can add to rules that cannot be read
    }

    // MARK: before and after saving

    @Test func previewWritesNothing() throws {
        temp.file(".icloudignore", "node_modules/\n"); temp.file("a/.icloudignore", "!dist/\n")
        for folder in ["node_modules", "dist", "a/dist"] { temp.folder(folder) }
        _ = try scan().apply()
        let before = temp.snapshot(changeTimes: true), found = try scan(changes(remove: ["node_modules/"], add: ["dist/"]))
        #expect(found.matched.map(\.name) == ["dist"] && found.fenced.map(\.name) == ["node_modules"] && found.fenced.map(\.rule) == [nil])
        #expect(found.ruleFiles.map(\.text) == ["dist/\n", "!dist/\n"] && found.ruleFiles.map(\.isDraft) == [true, false])
        #expect(found.ruleFiles.map(\.state) == [.notApproved, .approved])
        #expect(try scan(changes(remove: ["node_modules/"])).ruleFiles.map(\.text) == ["", "!dist/\n"])
        #expect(try scan(changes(add: ["node_modules/"])).ruleFiles.map(\.isDraft) == [false, false])
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    /// The approval on the file is the one of an earlier content.
    @Test func goingBackToApprovedRulesIsAChangeAsWell() throws {
        temp.file(".icloudignore", "a/\n")
        _ = try scan().apply()
        let handle = FileHandle(forWritingAtPath: temp[".icloudignore"])   // in place, so that the approval stays
        handle?.seekToEndOfFile(); handle?.write(Data("b/\n".utf8))
        #expect(try scan(changes(remove: ["b/"])).ruleFiles.map(\.state) == [.notApproved])
    }

    @Test func savesAndApproves() throws {
        let file = temp.file(".icloudignore"), mine = Data("# caf".utf8) + [0xE9, 0x0A], born = Date(timeIntervalSince1970: 1_600_000_000)
        try (Data("node_modules/\n".utf8) + mine).write(to: URL(fileURLWithPath: file)); temp.folder("node_modules"); temp.folder("dist")
        _ = try scan().apply()
        try FileManager.default.setAttributes([.creationDate: born, .posixPermissions: 0o640], ofItemAtPath: file)
        setxattr(file, "com.apple.metadata:_kMDItemUserTags", "red", 3, 0, 0)
        let done = try scan(changes(remove: ["node_modules/"], add: ["dist/"])).apply()
        #expect(done.fenced.map(\.name) == ["dist"] && done.skipped.isEmpty && temp.isFenced("node_modules"))
        let now = try #require(RuleFile.load(from: temp.path))
        #expect(now.content == mine + Data("dist/\n".utf8) && now.state == .approved)
        // What else the user did with the file stays, and nothing lies beside it.
        #expect(temp.attribute("com.apple.metadata:_kMDItemUserTags", ".icloudignore") == "red")
        let kept = try FileManager.default.attributesOfItem(atPath: file)
        #expect(kept[.posixPermissions] as? Int == 0o640 && kept[.creationDate] as? Date == born)
        #expect(try scan(changes(add: ["out/"])).items(of: now).mapValues(\.count) == ["dist/": 1])   // the other one is no rule of this file
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: temp.path)) == [".icloudignore", "node_modules", "dist"])
    }

    /// One wrong item among many goes on syncing, with everything in it.
    @Test func oneOfManyCanBeLeftOut() throws {
        temp.file(".icloudignore", "build/\n*.log\n")
        for folder in ["a/build/x/build", "b/[x] *?/build", "c/build"] { temp.folder(folder) }
        temp.file("d/1.log"); temp.file("d/2.log")
        func exceptions(_ name: String, in folder: String? = nil) throws -> [String]? {
            RuleChanges.exceptions(for: try #require(try scan().matched.first { $0.name == name }), in: folder ?? temp.path)
        }
        let lines = try ["a/build", "b/[x] *?/build", "d/1.log"].map { try #require(try exceptions($0)) }
        #expect(lines[0] == ["!/a/build/**", "!/a/build/"] && lines[2] == ["!/d/1.log"])
        #expect(try scan(changes(add: lines.flatMap { $0 })).matched.map(\.name) == ["c/build", "d/2.log"])
        temp.folder("a\nb/build")   // would become two lines, and the second one a rule of its own
        #expect(try exceptions("a\nb/build") == nil && exceptions("a/build", in: temp["c"]) == nil && exceptions("a/build", in: temp["a/build"]) == nil)
    }

    /// Whoever takes a rule away may want its items back in iCloud, too. All others stay as they are.
    @Test func whatNoRuleMatchesCanGoBackTogether() throws {
        temp.file(".icloudignore", "node_modules/\nout/\nb/\n")
        for folder in ["a/node_modules/x/node_modules", "b/node_modules", "c/node_modules", "d/node_modules", "out"] { temp.folder(folder) }
        _ = try scan().apply()
        let done = try scan(changes(remove: ["node_modules/"])).apply(), left = try scan().fenced.filter { $0.rule == nil }
        #expect(done.skipped.isEmpty && left.map(\.name) == ["a/node_modules", "c/node_modules", "d/node_modules"])
        chmod(temp["c/node_modules"], 0o500); rename(temp["d"], temp["e"])
        defer { chmod(temp["c/node_modules"], 0o700) }
        #expect(SyncAgain.letGo(of: left, in: temp.path).map(\.name) == ["c/node_modules"])   // the one that is gone is no failure
        #expect(temp.isUntouched("a/node_modules") && temp.isUntouched("a/node_modules/x/node_modules") && temp.isFenced("c/node_modules") && temp.isFenced("out") && temp.isFenced("b"))
        #expect(RuleFile.load(from: temp.path)?.text == "out/\nb/\n" && RuleFile.load(from: temp.path)?.state == .approved)
        // Lines that would have to be written have to be agreed on first.
        let one = try #require(try scan().fenced.first { $0.name == "out" }), lines = try SyncAgain(one, in: temp.path).lines
        #expect(SyncAgain.letGo(of: [one], in: temp.path).map(\.reason) == [.rulesNotApproved] && temp.isFenced("out"))
        #expect(SyncAgain.letGo(of: [one], in: temp.path, adding: ["out": lines, one.path: ["!/out/"]]).map(\.name) == ["out"] && temp.isFenced("out"))
        #expect(SyncAgain.letGo(of: [one], in: temp.path, adding: [one.path: lines]).isEmpty && temp.isUntouched("out"))
        #expect(RuleFile.load(from: temp.path)?.text == "out/\nb/\n!/out/**\n!/out/\n" && RuleFile.load(from: temp.path)?.state == .approved)
    }

    /// Whoever only adds rules keeps the very same file, for iCloud and for everything else that knows it. Also in a closed folder.
    @Test(arguments: ["a/\n", "a/"]) func addingWritesIntoTheFile(before: String) throws {
        let file = temp.file("p/.icloudignore", before), number = try Disk.info(file)?.inode
        chmod(temp["p"], 0o500)
        defer { chmod(temp["p"], 0o700) }
        _ = try Scan(of: temp["p"], changes: changes(add: ["dist/", "!x"])).apply()
        let now = try #require(RuleFile.load(from: temp["p"]))
        #expect(try now.text == "a/\ndist/\n!x\n" && now.state == .approved && Disk.info(file)?.inode == number)
    }

    @Test func neverSavesOverRulesThatNobodySaw() throws {
        temp.file(".icloudignore", "a/\n"); temp.folder("dist")
        let new = changes(add: ["dist/"]), seen = try scan(new)
        temp.file(".icloudignore", "a/\nby somebody else/\n")
        let before = temp.snapshot(changeTimes: true)
        #expect(throws: RulesChanged(path: temp[".icloudignore"])) { try seen.apply() }
        #expect(temp.snapshot(changeTimes: true) == before)
        unlink(temp[".icloudignore"])
        #expect(throws: RulesChanged(path: temp[".icloudignore"])) { try seen.apply() }
        #expect(temp.isUntouched("dist") && RuleFile.load(from: temp.path) == nil)
        temp.file(".icloudignore", "a/\nby somebody else/\n")
        _ = try scan(new).apply()   // looked at again
        #expect(RuleFile.load(from: temp.path)?.text == "a/\nby somebody else/\ndist/\n" && temp.isFenced("dist"))
        // The button approves the rules further down as well. When those are others by now, nothing is saved here either.
        temp.file("b/.icloudignore", "c/\n")
        let both = try scan(changes(add: ["late/"]))
        temp.file("b/.icloudignore", "d/\n")
        let untouched = temp.snapshot(changeTimes: true)
        #expect(throws: RulesChanged(path: temp["b/.icloudignore"])) { try both.apply() }
        #expect(temp.snapshot(changeTimes: true) == untouched)
    }

    /// Read-only, "Locked" in Finder, in a folder that is, or one and the same file as .gitignore: git would follow every
    /// change, and with `!.env` it would take the passwords along. Nothing may be fenced by rules that are not on disk.
    @Test(arguments: ["read-only", "locked", "closed", "linked"], [[], ["a/"]])
    func whatCannotBeSavedChangesNothing(how: String, removed: [String]) throws {
        if how == "closed", removed.isEmpty { return }   // can be saved
        let file = temp.file("p/.icloudignore", "a/\n")
        temp.folder("p/dist")
        _ = try Scan(of: temp["p"]).apply()
        let seen = try Scan(of: temp["p"], changes: changes(remove: removed, add: ["dist/"]))
        switch how {
        case "read-only": chmod(file, 0o444)
        case "locked": chflags(file, UInt32(UF_IMMUTABLE))
        case "linked": link(file, temp["p/.gitignore"])
        default: chmod(temp["p"], 0o500)
        }
        defer { chflags(file, 0); chmod(temp["p"], 0o700) }
        let before = temp.snapshot(changeTimes: true)
        #expect(throws: how == "locked" ? Reason.notAllowed : how == "linked" ? .secondName : .noPermission) { try seen.apply() }
        #expect(temp.snapshot(changeTimes: true) == before)
    }

    @Test func rulesThatCannotBeReadStayAsTheyAre() throws {
        temp.file("..icloudignore.icloud"); temp.folder("dist")
        let found = try scan(changes(add: ["dist/"]))
        #expect(found.ruleFiles.map(\.state) == [.unreadable(.notDownloaded)] && found.ruleFiles.map(\.isDraft) == [false])
    }

    /// iCloud, the watch or an editor may read the file at any moment.
    @Test func savesInOneStep() throws {
        let texts = ["a", "b"].map { letter in Data((0..<20_000).map { "\(letter)\($0)/\n" }.joined().utf8) }
        let path = temp[".icloudignore"], folder = temp.path, done = DispatchSemaphore(value: 0), end = Date() + 20
        try texts[0].write(to: URL(fileURLWithPath: path))
        var reads = 0, odd = 0, isOver = false
        let lock = NSLock()
        DispatchQueue.global(qos: .userInteractive).async {
            while Date() < end, !lock.withLock({ isOver }) {
                reads += 1
                // Now and then macOS itself says that a file is not there while another one takes its place. A second look settles it.
                if let text = FileManager.default.contents(atPath: path) ?? FileManager.default.contents(atPath: path), texts.contains(text) { continue }
                odd += 1
            }
            done.signal()
        }
        for round in 1...40 {
            try RuleFile(folder: folder, content: texts[round % 2], isDraft: true).save(over: RuleFile.load(from: folder))
        }
        lock.withLock { isOver = true }
        done.wait()
        #expect(odd == 0 && reads > 40, "\(odd) of \(reads)")
    }

    /// Somebody may watch the folder around this one. Its rules reach what an exception here protected.
    @Test func showsWhatRulesFurtherUpWouldDo() throws {
        temp.file("p/.icloudignore", "dist/\n"); temp.file("p/a/.icloudignore", "!dist/\n"); temp.folder("p/a/dist")
        _ = try Scan(of: temp["p"]).apply()
        let draft = try Scan(of: temp["p/a"], changes: changes(remove: ["!dist/"])).ruleFiles.first
        #expect(matchedFromAbove(temp["p/a"]).isEmpty && matchedFromAbove(temp["p/a"], draft: draft).map(\.name) == ["a/dist"])
    }
}
