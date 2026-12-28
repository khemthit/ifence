import Foundation

/// One rule in a `.icloudignore` file. The syntax and its corner cases are those of `.gitignore`,
/// checked against `git check-ignore` with `core.ignorecase=true`.
struct Rule: Hashable, Sendable {
    /// Line number in the file, starting at 1.
    let line: Int
    /// The line as written.
    let text: String
    /// Written with a leading `!`: brings back what an earlier rule matched.
    let isException: Bool
    /// Written with a trailing `/`.
    let foldersOnly: Bool
    /// Without a slash inside, a rule is compared with names at any depth. Otherwise with the path below its file.
    let nameOnly: Bool
    /// Without the signs at its ends that the three above stand for.
    let pattern: Name
    private let tokens: [Token]

    /// Reads all rules of a file. Lines that can never match anything are left out.
    static func parse(_ data: Data) -> [Rule] { lines(of: data).enumerated().compactMap { Rule(line: $0 + 1, text: $1) } }

    static let byteOrderMark = Data([0xEF, 0xBB, 0xBF])

    /// Only a line feed ends a line, as in git.
    static func lines(of data: Data) -> [String] {
        let content = data.starts(with: byteOrderMark) ? data.dropFirst(byteOrderMark.count) : data
        // Split bytes, not Characters: Swift counts "\r\n" as one Character.
        return content.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map {
            String(decoding: $0.last == UInt8(ascii: "\r") ? $0.dropLast() : $0, as: UTF8.self)
        }
    }

    private init?(line: Int, text: String) {
        var pattern = scalars(text)[...]
        guard pattern.first != "#" else { return nil }
        // Trailing spaces do not count, except for the first one if a backslash protects it.
        let end = pattern.lastIndex { $0 != " " }.map { $0 + 1 } ?? 0
        pattern = pattern.prefix(end + pattern[..<end].reversed().prefix { $0 == "\\" }.count % 2)
        isException = pattern.first == "!"
        if isException { pattern.removeFirst() }
        foldersOnly = pattern.last == "/"
        if foldersOnly { pattern.removeLast() }
        nameOnly = !pattern.contains("/")
        if pattern.first == "/" { pattern.removeFirst() }
        guard !pattern.isEmpty, let tokens = Token.parse(Array(pattern)) else { return nil }
        self.pattern = Name(pattern)
        self.tokens = tokens
        self.line = line
        self.text = text
    }

    /// The pattern that means exactly these names, whatever characters are in them.
    static func pattern(for names: [String]) -> String {
        let pattern = names.map { $0.replacingOccurrences(of: #"[\\*?\[]"#, with: #"\\$0"#, options: .regularExpression) }.joined(separator: "/")
        return pattern.hasSuffix(" ") ? pattern.dropLast() + "\\ " : pattern   // a space at the end does not count otherwise
    }

    /// Follows all ways to read the pattern at once, one character after the other.
    /// The time is bounded by pattern length × text length, whatever the pattern looks like.
    func matches(_ text: Name) -> Bool {
        var active = [Bool](repeating: false, count: tokens.count + 1)
        enter(0, &active)
        for character in text {
            var next = [Bool](repeating: false, count: tokens.count + 1)
            for index in tokens.indices where active[index] {
                switch tokens[index] {
                case .literal(let expected): if character == expected { enter(index + 1, &next) }
                case .any: if character != "/" { enter(index + 1, &next) }
                case .set(let set): if character != "/", set.contains(character) { enter(index + 1, &next) }
                case .star: if character != "/" { enter(index, &next) }
                case .anything: enter(index, &next)
                case .folders:
                    next[index] = true
                    if character == "/" { enter(index + 1, &next) }
                }
            }
            active = next
        }
        return active[tokens.count]
    }

    /// Marks a position, and the ones behind it that can be reached without reading a character. Those behind a
    /// position that is marked already are marked as well.
    private func enter(_ index: Int, _ positions: inout [Bool]) {
        var index = index
        positions[index] = true
        while index < tokens.count, tokens[index].canBeEmpty, !positions[index + 1] {
            index += 1
            positions[index] = true
        }
    }
}

public extension String {
    /// Whether a line of a list is an exception. For `Character`, a Thai vowel at the start of the name melts into the sign before it.
    var isException: Bool { utf8.first == UInt8(ascii: "!") }
}

/// A rule and what it is about, to compare it with others. To find that out takes longer than the comparison.
struct Subject {
    let rule: Rule
    /// The names on the way to one of the places that it is about. nil when that takes a guess.
    let example: [Name]?
    /// That is the only one.
    let isPlace: Bool
    /// The folder that something lies in does not matter.
    private let isAnywhere: Bool

    init(_ rule: Rule) {
        let meaning = RuleMeaning(rule.text)
        self.rule = rule
        isPlace = meaning?.kind == .at
        isAnywhere = rule.nameOnly || meaning?.kind == .named   // `**/name`
        example = meaning.flatMap { [.at, .named].contains($0.kind) ? pieces(of: $0.name).map(foldedName) : nil }
    }

    /// It has to stand below all others to count: an exception, or a rule for something that was chosen.
    var isLast: Bool { rule.isException || isPlace || rule.text == RuleChanges.everything }

    /// Whether it may decide about something that another one is about, when it stands below that one. `entirely`: it certainly does, about all of it.
    func beats(_ other: Subject, entirely: Bool = false) -> Bool {
        guard rule.isException != other.rule.isException else { return false }
        func matches(_ rule: Rule, _ place: [Name]) -> Bool { lastMatch(place, isFolder: true, rules: [[rule]]) != nil }
        if entirely {
            if rule.text == RuleChanges.everything { return other.isPlace && other.example?.count == 1 }   // what lies deeper can come back together with its folder
            guard isAnywhere || other.isPlace, other.rule.foldersOnly || !rule.foldersOnly else { return false }
            guard let place = other.example else { return rule.pattern == other.rule.pattern }
            return example.map { isAnywhere ? $0.last == place.last : $0 == place } ?? matches(rule, place)   // two names are quicker to compare
        }
        if isPlace, let example { return matches(other.rule, example) }
        guard let example = other.example, isAnywhere || other.isPlace else { return true }
        return matches(rule, example)
    }
}

/// A name prepared for comparison: composed Unicode (NFC), as scalars and never as `Character`, because Thai
/// vowels and tone marks would melt into their consonant. ASCII letters are lower case, as git folds them.
typealias Name = [Unicode.Scalar]

func foldedName(_ name: String) -> Name { scalars(name).map(lowercase) }

/// The last rule that matches the item at the end of `names`. Deeper files beat shallower ones, later lines earlier
/// ones. `rules[n]` are the rules of the folder that contains `names[n]`. The caller judges the folders above first:
/// once a folder matches, nothing below it can be brought back.
func lastMatch(_ names: [Name], isFolder: Bool, rules: [[Rule]]) -> (level: Int, rule: Rule)? {
    for level in rules.indices.reversed() where !rules[level].isEmpty {
        let path = Name(names[level...].joined(separator: ["/"]))
        for rule in rules[level].reversed() where isFolder || !rule.foldersOnly {
            if rule.matches(rule.nameOnly ? names[names.count - 1] : path) { return (level, rule) }
        }
    }
    return nil
}

// MARK: - Patterns

private enum Token: Hashable, Sendable {
    case literal(Unicode.Scalar)
    case any            // ?
    case set(Set)       // [a-z]
    case star           // *   anything within one name
    case anything       // **  at the end, or before an escaped slash
    case folders        // **/ no folder, or any number of them

    var canBeEmpty: Bool { self == .star || self == .anything || self == .folders }

    /// nil for a pattern that git accepts but never matches, such as an unclosed `[`.
    static func parse(_ pattern: Name) -> [Token]? {
        var tokens: [Token] = [], index = 0
        while index < pattern.count {
            switch pattern[index] {
            case "\\":
                guard index + 1 < pattern.count else { return nil }
                tokens.append(.literal(pattern[index + 1]))   // not folded: git never matches `\A` when ignoring case
                index += 2
            case "?":
                tokens.append(.any)
                index += 1
            case "[":
                guard let (set, end) = Set.parse(pattern, from: index + 1) else { return nil }
                tokens.append(.set(set))
                index = end
            case "*":
                let start = index
                while index < pattern.count, pattern[index] == "*" { index += 1 }
                // Two or more stars cross folders only when they stand alone between slashes.
                let rest = pattern[index...]
                guard index - start > 1, start == 0 || pattern[start - 1] == "/" else { tokens.append(.star); continue }
                if rest.first == "/" {
                    tokens.append(.folders)
                    index += 1
                } else {
                    tokens.append(rest.isEmpty || rest.starts(with: ["\\", "/"]) ? .anything : .star)
                }
            default:
                tokens.append(.literal(lowercase(pattern[index])))
                index += 1
            }
        }
        return tokens
    }

    struct Set: Hashable, Sendable {
        private var isNegated = false
        private var ranges: [ClosedRange<Unicode.Scalar>] = []
        private var classes: [String] = []

        func contains(_ character: Unicode.Scalar) -> Bool {
            // The text is lower case already, so a range also gets the upper case letter. A single upper case
            // letter does not: git has the same gap (`[A]x` never matches when ignoring case).
            let upper = character.isLowercaseLetter ? Unicode.Scalar(character.value - 32)! : character
            let found = ranges.contains { $0.contains(character) || ($0.lowerBound < $0.upperBound && $0.contains(upper)) }
                || classes.contains { Self.classes[$0]!(character) }
            return found != isNegated
        }

        /// Reads the set that starts behind `[`. Returns it with the position behind `]`.
        static func parse(_ pattern: Name, from start: Int) -> (Set, Int)? {
            var set = Set(), index = start
            var rangeStart: Unicode.Scalar?
            if index < pattern.count, pattern[index] == "!" || pattern[index] == "^" {
                set.isNegated = true
                index += 1
            }
            let first = index
            while index < pattern.count {
                var character = pattern[index]
                if character == "]", index > first { return (set, index + 1) }
                if character == "-", let low = rangeStart, index + 1 < pattern.count, pattern[index + 1] != "]" {
                    index += pattern[index + 1] == "\\" ? 2 : 1
                    guard index < pattern.count else { return nil }
                    if low <= pattern[index] { set.ranges.append(low...pattern[index]) }
                    rangeStart = nil
                } else if character == "[", index + 1 < pattern.count, pattern[index + 1] == ":",
                          let end = pattern[(index + 2)...].firstIndex(of: "]"), end > index + 2, pattern[end - 1] == ":" {
                    let name = String(String.UnicodeScalarView(pattern[(index + 2)..<(end - 1)]))
                    guard Self.classes[name] != nil else { return nil }
                    set.classes.append(name)
                    rangeStart = nil
                    index = end
                } else {
                    if character == "\\" {
                        index += 1
                        guard index < pattern.count else { return nil }
                        character = pattern[index]
                    }
                    set.ranges.append(character...character)
                    rangeStart = character
                }
                index += 1
            }
            return nil
        }

        /// `[:alpha:]` and its relatives, ASCII only. Letters arrive in lower case.
        private static let classes: [String: @Sendable (Unicode.Scalar) -> Bool] = [
            "alnum": { $0.isLowercaseLetter || $0.isDigit },
            "alpha": { $0.isLowercaseLetter },
            "blank": { $0 == " " || $0 == "\t" },
            "cntrl": { $0.value < 32 || $0.value == 127 },
            "digit": { $0.isDigit },
            "graph": { ("!"..."~").contains($0) },
            "lower": { $0.isLowercaseLetter },
            "print": { (" "..."~").contains($0) },
            "punct": { ("!"..."~").contains($0) && !$0.isLowercaseLetter && !$0.isDigit },
            "space": { [" ", "\t", "\n", "\r"].contains($0) },   // fewer than in C
            "upper": { $0.isLowercaseLetter },
            "xdigit": { $0.isDigit || ("a"..."f").contains($0) },
        ]
    }
}

// MARK: - Characters

private func scalars(_ text: String) -> [Unicode.Scalar] {
    Array(text.precomposedStringWithCanonicalMapping.unicodeScalars)
}

private func lowercase(_ character: Unicode.Scalar) -> Unicode.Scalar {
    ("A"..."Z").contains(character) ? Unicode.Scalar(character.value + 32)! : character
}

private extension Unicode.Scalar {
    var isLowercaseLetter: Bool { ("a"..."z").contains(self) }
    var isDigit: Bool { ("0"..."9").contains(self) }
}
