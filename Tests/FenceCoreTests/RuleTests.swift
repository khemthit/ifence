import Foundation
import Testing
@testable import FenceCore

/// The rule that decides about a path, judged from the top folder down as git does:
/// once a folder is ignored, nothing below it can be brought back.
private func decide(_ path: String, isFolder: Bool, files: [String: String]) -> (file: String, rule: Rule)? {
    let names = path.split(separator: "/").map(String.init)
    let folders = names.indices.map { names[..<$0].joined(separator: "/") }
    let rules = folders.map { Rule.parse(Data((files[$0] ?? "").utf8)) }
    for depth in 1...names.count {
        let match = lastMatch(names[..<depth].map(foldedName), isFolder: depth < names.count || isFolder,
                              rules: Array(rules[..<depth]))
        if let match, depth == names.count || !match.rule.isException { return (folders[match.level], match.rule) }
    }
    return nil
}

/// Whether the rules in one file ignore a path. A trailing slash marks a folder.
private func ignores(_ rules: String, _ path: String) -> Bool {
    let isFolder = path.hasSuffix("/")
    guard let match = decide(isFolder ? String(path.dropLast()) : path, isFolder: isFolder, files: ["": rules])
    else { return false }
    return !match.rule.isException
}

@Suite struct RuleTests {
    // Expected values were read from `git check-ignore --no-index` 2.54 with core.ignorecase=true.
    @Test(arguments: [
        ("node_modules/", "node_modules/", true), ("node_modules/", "a/b/node_modules/", true),
        ("node_modules/", "node_modules", false), ("node_modules/", "node_modules/x/y.js", true),
        ("NODE_modules/", "node_modules/", true), ("/dist", "dist/", true), ("/dist", "a/dist/", false),
        ("a/b", "a/b", true), ("a/b", "x/a/b", false), ("a/b/", "a/b/c", true),
        ("*.log", "a/x.LOG", true), ("*", "a", true), ("a/*", "a/x/", true), ("a/*", "a/", false),
        ("a/**", "a/", false), ("a/**", "a/x/y", true), ("**/b/", "b/", true), ("**/b/", "a/c/b/", true),
        ("a/**/b", "a/b", true), ("a/**/b", "a/q/r/b", true), ("a/***/b", "a/q/r/b", true),
        ("foo**/bar", "foo/bar", true), ("foo**/bar", "fooa/bar", true), ("foo**/bar", "fooa/b/bar", false),
        ("q/**a", "q/ba", true), ("q/**a", "q/z/a", false),
        ("**\\/x", "x", false), ("**\\/x", "a/b/x", true),
        ("[a-c]x", "Ax", true), ("[!a-c]y", "by", false), ("[^z]z", "az", true), ("[]]w", "]w", true),
        ("[a-c-e]x", "dx", false), ("[a-c-e]x", "-x", true), ("[c-a]x", "bx", false),
        ("[A]x", "Ax", false), ("[ab", "[ab", false), ("a[/]b", "a/b", false), ("a[!x]b", "a/b", false),
        ("[[:digit:]_]x", "_x", true), ("[[:upper:]]k", "ak", true), ("[[:foo:]]x", "ax", false),
        ("[[:alpha]x", "[x", true), ("[[:alpha]x", ":x", true),
        ("a\\ ", "a ", true), ("a\\ ", "a", false), ("a  ", "a", true), ("a\t", "a", false),
        ("\\#x", "#x", true), ("#x", "#x", false), ("\\!y", "!y", true), ("foo\\", "foo\\", false),
        ("a//b", "a/b", false), ("./a", "a", false), ("/", "a/", false), ("!", "a", false),
        ("a\r\nb \r\n", "b", true), ("\u{FEFF}a", "a", true),
        ("*\n!*/\n!keep", "a/b", true), ("*\n!*/\n!keep", "a/keep", false),
        ("d/\n!d/keep", "d/keep", true), ("foo/*\n!foo/bar", "foo/bar", false),
        ("a\n!a\na", "a", true),
        ("/a?b", "a/b", false), ("\\Ax", "ax", false), ("[A-C]x", "ax", true), ("[a-]x", "-x", true), ("[[:no:]a]x", "ax", false),
    ])
    func matchesLikeGit(rules: String, path: String, expected: Bool) {
        #expect(ignores(rules, path) == expected)
    }

    @Test func thaiMarksCountAsTheirOwnCharacters() {
        #expect(ignores("ก*", "กี่ครั้ง"))       // the vowel belongs to the first consonant for Character
        #expect(ignores("กี่*/", "งาน/กี่ครั้ง/"))
        #expect(!ignores("ก", "กี่"))
        #expect(ignores("ก??", "กี่") && !ignores("ก?", "กี่"))   // one ? per scalar; git counts bytes
        #expect(ignores("[ก-ฮ]*", "ครั้ง") && !ignores("[ก-ฮ]", "ขี"))
    }

    @Test func composedAndDecomposedNamesAreTheSame() {
        #expect(ignores("caf\u{E9}/", "cafe\u{301}/"))
        #expect(ignores("cafe\u{301}/", "caf\u{E9}/"))
        #expect(ignores("caf?/", "cafe\u{301}/"))
    }

    @Test func laterLinesAndDeeperFilesWin() {
        let files = ["": "build/\n*.log\n", "app": "!build/\n", "app/x": "build/\n"]
        #expect(decide("build", isFolder: true, files: files)?.rule.line == 1)
        #expect(decide("app/build", isFolder: true, files: files)?.rule.isException == true)
        let deepest = decide("app/x/build", isFolder: true, files: files)
        #expect(deepest?.file == "app/x" && deepest?.rule.isException == false)
        #expect(decide("app/x/a.log", isFolder: false, files: files)?.file == "")
    }

    @Test func hostilePatternEndsQuickly() {
        let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)   // other tests run at the same time
        #expect(!ignores(String(repeating: "*a", count: 60) + "b", String(repeating: "a", count: 250)))
        #expect(!ignores("/" + String(repeating: "**/a*/", count: 40) + "b", String(repeating: "a/", count: 120) + "c"))
        #expect(!ignores(String(repeating: "**/", count: 2_000) + "b", String(repeating: "a/", count: 10) + "c"))
        #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started < 5_000_000_000)
    }
}

/// Compares our decisions with the installed git on random rules and random folders.
@Suite struct RulesAgainstGit {
    /// The whole environment of git: nothing from the settings of whoever runs the tests, nor from a hook that does.
    static let quiet = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "LC_ALL": "en_US.UTF-8"]

    /// Every class with every ASCII character that a name can have.
    @Test func agreesOnCharacterClasses() throws {
        let classes = ["alnum", "alpha", "blank", "cntrl", "digit", "graph", "lower", "print", "punct", "space", "upper", "xdigit", "word"]
        let names = (1...127).filter { $0 != 47 }.map { String(UnicodeScalar(UInt8($0))) + "y" }
        let repository = TempFolder(), git = "/usr/bin/git"
        #expect(try run(git, ["init", "-q", "."], in: repository.path, environment: Self.quiet).status == 0)
        for name in classes { repository.file(name + "/.gitignore", "[[:\(name):]]y\n") }
        let paths = classes.flatMap { folder in names.map { folder + "/" + $0 } }
        let answer = try run(git, ["-c", "core.ignorecase=true", "check-ignore", "--no-index", "--stdin", "-z"], in: repository.path,
                             input: Data(paths.map { $0 + "\0" }.joined().utf8), environment: Self.quiet)
        let theirs = Set(answer.output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
        let ours = Set(classes.flatMap { folder in names.filter { ignores("[[:\(folder):]]y", $0) }.map { folder + "/" + $0 } })
        #expect(ours == theirs, "only ours: \(ours.subtracting(theirs)), only git: \(theirs.subtracting(ours))")
        #expect(theirs.count > 400)
    }

    /// Thai scalars in ascending order, so that ranges keep their meaning when each one stands for a digit.
    static let thai = Array("กคงรัี่้".unicodeScalars)
    static let digits: [Unicode.Scalar: Character] =
        Dictionary(uniqueKeysWithValues: zip(thai, "01234567").map { ($0, $1) })

    struct Style { let name: String; let names: [String]; let pieces: [String] }
    static let styles = [
        Style(name: "plain syntax with Thai names",
              names: ["a", "B", "ab", "foo", "Foo.log", "x.log", "node_modules", ".venv", "a b", "ก", "กี่ครั้ง", "ไทย", "น้ำ", "งาน"],
              pieces: ["*", "*", "**", "a", "b", "foo", "FOO", ".log", "node_modules", ".venv", "ก", "กี่", "ครั้ง", "ไทย", "น้ำ", "งาน", " ", "\\ "]),
        Style(name: "full syntax with ASCII names",
              names: ["a", "b", "C", "ab", "abc", "foo", "Foo.log", "x1", "-", "]", "[a]", "!n", "#h", "a\\b", "a b", "a "],
              pieces: ["*", "**", "***", "?", "a", "B", "c", "foo", ".log", "x", "1", "[ab]", "[!a]", "[^b-c]", "[a-f]", "[A-C]", "[C]", "[]a]", "[a-]",
                       "[[:alpha:]]", "[[:digit:]x]", "[[:upper:]]", "[[:punct:]]", "[[:no:]]", "[[:x]", "[", "[a", "]", "-", "\\", "\\a", "\\B", "\\*", "\\[", "!", "#", " ", "\\ "]),
        Style(name: "full syntax on Thai scalars",
              names: ["ก", "กี่", "ครั้ง", "ง", "กก", "คร", "x", "xก"],
              pieces: ["*", "**", "?", "ก", "ค", "ง", "ร", "ี", "่", "้", "x", "[กค]", "[!ก]", "[ก-ร]", "[^ี-้]", "[x-]"]),
    ]

    struct Case { var files: [String: String] = [:]; var paths: [(path: String, isFolder: Bool)] = [] }

    static func randomRules(_ style: Style, _ random: inout SeededRandom) -> String {
        (0..<Int.random(in: 1...6, using: &random)).map { _ -> String in
            if Int.random(in: 0..<12, using: &random) == 0 { return ["", "# note", "   ", "/", "!"].randomElement(using: &random)! }
            var line = ["", "", "", "/", "**/", "!", "!/"].randomElement(using: &random)!
            for part in 0..<Int.random(in: 1...3, using: &random) {
                if part > 0 { line += "/" }
                if Int.random(in: 0..<6, using: &random) == 0 { line += "**"; continue }
                if Int.random(in: 0..<3, using: &random) == 0 { line += style.names.randomElement(using: &random)!; continue }
                for _ in 0..<Int.random(in: 1...3, using: &random) { line += style.pieces.randomElement(using: &random)! }
            }
            line += ["", "", "/", "/**", " ", "\r"].randomElement(using: &random)!
            return line
        }.joined(separator: "\n") + (Bool.random(using: &random) ? "\n" : "")
    }

    static func randomCase(_ style: Style, _ random: inout SeededRandom) -> Case {
        var result = Case()
        result.files[""] = randomRules(style, &random)
        func fill(_ folder: String, depth: Int) {
            var used: Set<String> = []
            for _ in 0..<4 {
                let name = style.names.randomElement(using: &random)!
                guard used.insert(name.lowercased()).inserted else { continue }   // the disk ignores case
                let path = folder.isEmpty ? name : folder + "/" + name
                let isFolder = depth < 3 && Int.random(in: 0..<5, using: &random) < 3
                result.paths.append((path, isFolder))
                guard isFolder else { continue }
                if Int.random(in: 0..<5, using: &random) == 0 { result.files[path] = randomRules(style, &random) }
                fill(path, depth: depth + 1)
            }
        }
        fill("", depth: 0)
        return result
    }

    /// Before 2.54, for example on macOS 26, git also takes `ab` itself for `/ab**/*`. With random rules, that would fail now and then.
    static let gitIsOlder = (try? run("/usr/bin/git", ["--version"], environment: quiet)).map { String(decoding: $0.output, as: UTF8.self) }?
        .compare("git version 2.54", options: .numeric) == .orderedAscending

    @Test(.disabled(if: gitIsOlder, "git is older than 2.54"), arguments: styles.indices)
    func agreesOnRandomCases(style index: Int) throws {
        let style = Self.styles[index]
        let seed = ProcessInfo.processInfo.environment["FENCE_SEED"].flatMap(UInt64.init) ?? UInt64.random(in: 0...999_999)
        var random = SeededRandom(state: seed &+ UInt64(index))
        let cases = (0..<250).map { _ in Self.randomCase(style, &random) }
        // In the third style git gets a digit for every Thai scalar, because it would count bytes.
        let forGit: (String) -> String = index == 2
            ? { String(String.UnicodeScalarView($0.unicodeScalars.map { Self.digits[$0]?.unicodeScalars.first ?? $0 })) } : { $0 }

        // Every case is a folder of one repository: rule files work the same there, and one git answers for all.
        let repository = TempFolder(), copy = TempFolder()
        let git = "/usr/bin/git", quiet = Self.quiet
        #expect(try run(git, ["init", "-q", "."], in: repository.path, environment: quiet).status == 0)
        var question = Data()
        for (number, item) in cases.enumerated() {
            repository.folder("\(number)")
            copy.folder("\(number)")
            for entry in item.paths {
                if entry.isFolder {
                    repository.folder("\(number)/" + forGit(entry.path))
                    copy.folder("\(number)/" + entry.path)
                } else {
                    copy.file("\(number)/" + entry.path)
                }
                question += Data("\(number)/\(forGit(entry.path))\0".utf8)
            }
            for (folder, text) in item.files {
                repository.file("\(number)/" + (folder.isEmpty ? "" : forGit(folder) + "/") + ".gitignore", forGit(text))
                copy.file("\(number)/" + (folder.isEmpty ? "" : folder + "/") + ".icloudignore", text)
            }
        }
        let answer = try run(git, ["-c", "core.ignorecase=true", "-c", "core.excludesFile=/dev/null", "check-ignore",
                                   "--no-index", "--stdin", "-z", "-v", "-n"],
                             in: repository.path, input: question, environment: quiet)
        #expect(answer.errors == "")
        let fields = answer.output.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }

        var compared = 0, ignored = 0, differences: [String] = []
        for (number, item) in cases.enumerated() {
            var topmost: Set<String> = []   // what git ignores, without what lies in there
            for entry in item.paths {
                let theirs = fields[compared * 4] + ":" + fields[compared * 4 + 1]
                if theirs != ":", !fields[compared * 4 + 2].hasPrefix("!"), !topmost.contains(where: { entry.path.hasPrefix($0 + "/") }) {
                    topmost.insert(entry.path)
                }
                compared += 1
                let ours = decide(entry.path, isFolder: entry.isFolder, files: item.files).map {
                    "\(number)/" + ($0.file.isEmpty ? "" : forGit($0.file) + "/") + ".gitignore:\($0.rule.line)"
                } ?? ":"
                if theirs != ":" { ignored += 1 }
                if ours != theirs { differences.append("\(entry) ours=\(ours) git=\(theirs) rules=\(item.files)") }
            }
            let scan = Set(try Scan(of: copy["\(number)"]).matched.map(\.name))
            if scan != topmost { differences.append("the scan finds \(scan) git=\(topmost) rules=\(item.files)") }
        }
        print("\(style.name): seed \(seed), \(cases.count) cases, \(compared) paths, \(ignored) decided by a rule, \(differences.count) differences")
        #expect(differences.isEmpty, "seed \(seed): \(differences.prefix(5).joined(separator: "\n"))")
        #expect(ignored > compared / 10, "too few matches to prove anything")
    }
}
