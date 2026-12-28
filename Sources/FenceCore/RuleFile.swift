import CryptoKit
import Foundation

/// One `.icloudignore`, as it was read.
public struct RuleFile: Hashable, Sendable, Identifiable {
    public static let name = ".icloudignore"

    /// The disk ignores upper and lower case: asked for the rule file, it also finds `.iCloudIgnore`.
    static func isName(_ name: String) -> Bool { name.utf8.count == Self.name.utf8.count && name.lowercased() == Self.name }

    public enum State: Hashable, Sendable {
        case approved
        /// New, or changed since the user approved it.
        case notApproved
        case unreadable(Reason)
    }

    /// The folder it lies in. Its rules count from here down.
    public let folder: String
    public let state: State
    let content: Data
    let rules: [Rule]
    /// Covers the content and the folder. A copied project brings the approval of its rule file along, but nobody has
    /// seen what the rules do in the new place.
    let fingerprint: String
    /// Not written to disk yet.
    public let isDraft: Bool

    public var path: String { folder + "/" + Self.name }
    public var id: String { path }
    public var isReadable: Bool { state == .approved || state == .notApproved }
    var text: String { String(decoding: content, as: UTF8.self) }
    public var ruleTexts: [String] { rules.map(\.text) }
    /// For whoever approves the rules: every line as it is read, and visible.
    public var lines: [String] { Rule.lines(of: content).map(Self.visible) }

    /// Writes out what cannot be seen, such as \u{202E}, which turns the direction of writing.
    public static func visible(_ line: String) -> String {
        line.unicodeScalars.map {
            [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) && $0 != "\t"
                ? "\\u{" + String($0.value, radix: 16, uppercase: true) + "}" : String($0)
        }.joined()
    }

    /// nil when the folder has no rule file.
    public static func load(from folder: String) -> RuleFile? {
        do {
            guard let content = try read(in: folder) else { return nil }
            return try RuleFile(folder: folder, content: content)
        } catch {
            return RuleFile(folder: folder, unreadable: error as? Reason ?? .system(EIO))
        }
    }

    init(folder: String, content: Data, isDraft: Bool = false) throws {
        guard let place = try Disk.info(folder) else { throw Reason.vanished }
        self.folder = folder
        self.content = content
        self.isDraft = isDraft
        rules = Rule.parse(content)
        fingerprint = SHA256.hash(data: Data("\(place.inode)\n".utf8) + content).map { String(format: "%02x", $0) }.joined()
        let approved = isDraft ? nil : try Disk.attribute(Attribute.approved, of: folder + "/" + Self.name)
        state = approved == fingerprint ? .approved : .notApproved
    }

    private init(folder: String, unreadable reason: Reason) {
        self.folder = folder
        content = Data()
        rules = []
        fingerprint = ""
        isDraft = false
        state = .unreadable(reason)
    }

    /// What is to become of a rule file with these changes, or if there is none, of this text. nil when that is no
    /// difference, or when nobody can read what is there.
    static func draft(of file: RuleFile?, in folder: String, text: String, changes: RuleChanges) -> RuleFile? {
        var changes = changes
        if file == nil { changes.removed = [] }   // the text is not the user's own
        let content = changes.applied(to: file?.content ?? Data(text.utf8))
        guard file?.isReadable != false, content != file?.content,
              let draft = try? RuleFile(folder: folder, content: content, isDraft: true), file != nil || !draft.rules.isEmpty else { return nil }
        return draft
    }

    private static func read(in folder: String) throws -> Data? {
        let path = folder + "/" + name
        guard let info = try Disk.info(path) else {
            if try Disk.info(folder + "/." + name + ".icloud") != nil { throw Reason.notDownloaded }
            return nil
        }
        guard !info.isDataless else { throw Reason.notDownloaded }
        guard info.kind == .file else { throw info.kind == .link ? Reason.link : Reason.system(EFTYPE) }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Reason(errno: errno) }
        defer { close(descriptor) }
        var content = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return content }
            guard count > 0 else { throw Reason(errno: errno) }
            content.append(contentsOf: buffer[..<count])
        }
    }

    /// Approves the content as it was read. If the file has changed meanwhile, it stays unapproved.
    func approve() throws {
        guard try Disk.attribute(Attribute.approved, of: path) != fingerprint else { return }
        try Disk.set(Attribute.approved, to: fingerprint, on: path)
    }

    /// Writes a new rule file. Never replaces one, not even one that is only in iCloud.
    public static func create(in folder: String, text: String) throws {
        guard try Disk.info(folder)?.kind == .folder else { throw Reason.notAFolder }
        guard load(from: folder) == nil else { throw Reason.system(EEXIST) }
        let path = folder + "/" + name, descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw Reason(errno: errno) }
        defer { close(descriptor) }
        do { try write(Data(text.utf8), to: descriptor) } catch {
            unlink(path)   // half a rule file, made a moment ago by nobody else
            throw error
        }
    }

    /// Writes a draft. If it only adds lines at the end, the file stays the same one, also for iCloud. Otherwise another one
    /// takes its place in one step: whoever reads it meanwhile gets the old rules or the new ones, and after a failure it is
    /// as it was. What the user did with it stays, such as tags.
    func save(over old: RuleFile?) throws {
        guard let old else { return try Self.create(in: folder, text: text) }
        try checkIsNoOtherFile()
        if content.starts(with: old.content) { return try append(content.dropFirst(old.content.count)) }
        guard access(path, W_OK) == 0, access(folder, W_OK) == 0 else { throw Reason(errno: errno) }
        let file = URL(fileURLWithPath: path), files = FileManager.default
        let temporary = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
        defer { try? files.removeItem(at: temporary) }
        let new = temporary.appendingPathComponent(Self.name)
        try content.write(to: new)
        _ = try files.replaceItemAt(file, withItemAt: new)
    }

    /// Lines without effect, because another one wins. `before`: only exceptions and lines for something that was chosen, that had an
    /// effect there, and have lost it to a line that was there as well.
    public static func overruled(in rules: [String], before: [String]?) -> Set<String> {
        func winners(_ list: [String]) -> [String: Set<String>] {
            let rules = list.flatMap { Rule.parse(Data($0.utf8)) }, exceptions = rules.indices.filter { rules[$0].isException }
            guard !exceptions.isEmpty else { return [:] }   // nothing can win over any line
            let all = rules.map(Subject.init), others = rules.indices.filter { !rules[$0].isException }
            // After a line for everything, only a folder that comes back can bring something with it.
            let end = before != nil ? nil : rules.lastIndex { $0.text == RuleChanges.everything }.flatMap { end in
                exceptions.contains { $0 > end && (rules[$0].foldersOnly || !all[$0].isPlace) } ? nil : end
            }
            return Dictionary(all.indices.filter { before == nil || all[$0].isLast }.map { index in
                let rivals = (rules[index].isException ? others : exceptions).filter { $0 > index && ($0 == end || all[$0].beats(all[index], entirely: before == nil)) }
                return (rules[index].text, Set(rivals.map { rules[$0].text }))
            }) { _, last in last }
        }
        let known = before.map(winners), there = before.map(Set.init)
        let lost = winners(rules).filter { exception, new in
            guard let known, let there else { return !new.isEmpty }
            return known[exception].map { !new.intersection(there).isSubset(of: $0) } == true
        }.keys
        guard before == nil else { return Set(lost).union(lost.filter(\.isException).map { $0 + "**" }.filter(rules.contains)) }
        var verdict = Verdict(rules)
        return Set(lost).union(verdict.rules.filter { verdict.folderOut(around: $0) != nil }.map(\.text))
    }

    /// The folder that these lines keep out as a whole although an exception is about something in it. nil when the exception can count.
    public static func folderOut(around exception: String, in rules: [String]) -> String? {
        var verdict = Verdict(rules)
        return Rule.parse(Data(exception.utf8)).first.flatMap { verdict.folderOut(around: $0) }
    }

    /// Those of some lines whose things the others keep out, such as exceptions that go: at their places, or wherever something has their name.
    public static func keptOut(_ lines: [String], by rules: [String]) -> Set<String> {
        var verdict = Verdict(rules)
        return Set(lines.filter { line in Rule.parse(Data(line.utf8)).first.map { verdict.isAllOut($0) } == true })
    }

    /// Some make one file of it and `.gitignore`. That one is not ours to change: with `!.env` in it, git would take in the
    /// passwords.
    func checkIsNoOtherFile() throws {
        if try Disk.info(path)?.hasSecondName == true { throw Reason.secondName }
    }

    /// The bytes that put lines at the end, starting on a line of their own.
    static func addition(_ lines: [String], to content: Data) -> Data {
        let needsBreak = !lines.isEmpty && content.last.map { $0 != UInt8(ascii: "\n") } ?? false
        return Data(((needsBreak ? "\n" : "") + lines.map { $0 + "\n" }.joined()).utf8)
    }

    /// Written in place. Everything that was in the file stays as it is, also when the disk is full.
    func append(_ addition: Data) throws {
        let descriptor = open(path, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Reason(errno: errno) }
        defer { close(descriptor) }
        let end = lseek(descriptor, 0, SEEK_END)
        do { try Self.write(addition, to: descriptor) } catch {
            ftruncate(descriptor, end)
            throw error
        }
    }

    private static func write(_ data: Data, to descriptor: Int32) throws {
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            guard count > 0 else { throw Reason(errno: errno) }
            rest = rest.dropFirst(count)
        }
    }
}

/// What a list says about places, whatever is there. A folder decides about all that lies in it.
private struct Verdict {
    let rules: [Rule]
    /// Many lines can be about the same folder.
    private var folders: [[Name]: Bool] = [:]

    init(_ lines: [String]) { rules = lines.flatMap { Rule.parse(Data($0.utf8)) } }

    private mutating func isOut(_ names: [Name], isFolder: Bool = true) -> Bool {
        if isFolder, let known = folders[names] { return known }
        let isOut = names.count > 1 && isOut(Array(names.dropLast())) || lastMatch(names, isFolder: isFolder, rules: [rules])?.rule.isException == false
        if isFolder { folders[names] = isOut }
        return isOut
    }

    /// See `RuleFile.folderOut`.
    mutating func folderOut(around exception: Rule) -> String? {
        guard exception.isException, let meaning = RuleMeaning(exception.text), [.at, .everythingIn].contains(meaning.kind), !meaning.name.isEmpty else { return nil }
        let names = pieces(of: meaning.name)
        for end in names.indices.dropLast(meaning.kind == .at ? 1 : 0) where isOut(names[...end].map(foldedName)) { return names[...end].joined(separator: "/") }
        return nil
    }

    /// Whether everything that a line is about is out.
    mutating func isAllOut(_ line: Rule) -> Bool {
        let meaning = RuleMeaning(line.text), name = meaning.map { $0.name.isEmpty ? [] : pieces(of: $0.name).map(foldedName) } ?? [], any = [foldedName("\u{1}")], examples: [[Name]]
        switch meaning?.kind {
        case .at: examples = [name]
        case .named: examples = [any + name, any + any + name]
        case .everythingIn: examples = [name + any]
        // Nobody knows what a pattern can be about. But two that are the same are about the same.
        default: return rules.last { $0.pattern == line.pattern && (line.foldersOnly || !$0.foldersOnly) }?.isException == false
        }
        for names in examples where !isOut(names) || !line.foldersOnly && !isOut(names, isFolder: false) { return false }
        return true
    }
}

/// What the user adds to the rules of a folder and takes away. Kept rule by rule and not as a text, so that it still fits
/// when somebody else changes the file before it is saved.
public struct RuleChanges: Hashable, Sendable {
    private var added: [String] = []
    var removed: Set<String> = []

    public init() {}

    /// All that lies in a folder. Not `*`, which is also about what lies deeper: one folder can be an exception from this, and what other
    /// lines keep out in there stays out.
    public static let everything = "/*"

    /// The rules in what somebody has typed or pasted. The rest could never match anything.
    public static func rules(in text: String) -> [String] {
        text.components(separatedBy: .newlines).flatMap { line in
            let rule = line.trimmingCharacters(in: .whitespaces)
            return Rule.parse(Data((rule.hasSuffix("\\") ? String(line.drop(while: \.isWhitespace)) : rule).utf8))   // it protects the space behind it
        }.map(\.text)
    }

    /// A rule for something in the folder that was chosen and not typed, or for everything of its name. nil when there is none.
    public static func rule(for path: String, in folder: String, isEverywhere: Bool = false) -> String? {
        guard let below = names(of: path, below: folder), let last = below.last, let info = try? Disk.info(path) else { return nil }
        let isFolder = info.kind == .folder, pattern = isEverywhere ? Rule.pattern(for: [last]) : "/" + Rule.pattern(for: below)
        let text = (["!", "#"].contains(pattern.unicodeScalars.first) ? "\\" : "") + pattern + (isFolder ? "/" : "")
        // Whatever is odd about the name, it has to work.
        let rules = Rule.parse(Data(text.utf8))
        return rules.map(\.text) == [text] && lastMatch(below.map(foldedName), isFolder: isFolder, rules: [rules]) != nil ? text : nil
    }

    /// Lets an item go on syncing, although a rule matches it. nil when it does not lie in the folder, or no line fits its name.
    public static func exceptions(for item: Item, in folder: String) -> [String]? {
        guard let below = names(of: item.path, below: folder), !below.isEmpty else { return nil }
        let rules = exceptions(for: below, isFolder: item.isFolder, to: item.rule)
        return Rule.parse(Data(rules.joined(separator: "\n").utf8)).map(\.text) == rules ? rules : nil   // a name can have a line break
    }

    /// The first one is for what lies in a folder: node_modules often contains more folders of that name. `match`: what they are about.
    static func exceptions(for names: [String], isFolder: Bool, to match: Match? = nil) -> [String] {
        let rule = "!/" + Rule.pattern(for: names), isAlone = match?.text == everything && !RuleSet.isMade(names.last ?? "")
        return !isFolder ? [rule] : isAlone ? [rule + "/"] : [rule + "/**", rule + "/"]
    }

    public mutating func add(_ rule: String) {
        removed.remove(rule)
        if !added.contains(rule) { added.append(rule) }
    }

    /// Whether all of this counts in a file already.
    func isInForce(in file: RuleFile) -> Bool { new(in: file.rules).isEmpty }

    /// The opposite of `add`.
    public mutating func takeBack(_ rule: String) { added.removeAll { $0 == rule } }

    /// Takes a rule away, or brings it back to its place in the file.
    public mutating func set(_ rule: String, isOn: Bool, in file: RuleFile?) {
        let isThere = file?.ruleTexts.contains(rule) == true
        takeBack(rule)
        if isOn { removed.remove(rule) }
        if isThere, !isOn { removed.insert(rule) } else if !isThere, isOn { added.append(rule) }
    }

    /// The rules of a file as they will be.
    public func rules(with file: RuleFile?) -> [String] { Rule.parse(applied(to: file?.content ?? Data())).map(\.text) }

    /// Every other line stays as it is, to the byte.
    func applied(to content: Data) -> Data {
        let mark = content.starts(with: Rule.byteOrderMark) ? Rule.byteOrderMark : Data(), lineFeed = UInt8(ascii: "\n"), rules = Rule.parse(content)
        // With their line feeds, which only the last one lacks.
        var lines = content.dropFirst(mark.count).split(separator: lineFeed, omittingEmptySubsequences: false).map { $0 + [lineFeed] }
        lines[lines.count - 1].removeLast()
        for rule in rules where removed.contains(rule.text) { lines[rule.line - 1] = Data() }
        let left = rules.filter { !removed.contains($0.text) }, new = new(in: left), index = Self.place(for: new.filter { !$0.isLast }, in: left)
        let place = index == left.count ? lines.count : index > 0 ? left[index - 1].line : left[0].line - 1
        var text = Data(lines[..<place].joined())
        text += RuleFile.addition(new.filter { !$0.isLast }.map(\.rule.text), to: text)
        text += Data(lines[place...].joined())
        return mark + text + RuleFile.addition(new.filter(\.isLast).map(\.rule.text), to: text)
    }

    /// The number of rules above new ones. All of them, because the last rule wins, but not the exceptions at the end: those
    /// of Sync Again have to stay in force. New exceptions go below them, and so does what was chosen after something was put back.
    /// An exception that takes all of a new one, such as `!*/`, would leave it without effect.
    private static func place(for new: [Subject], in rules: [Rule]) -> Int {
        let start = rules.lastIndex { rule in
            let one = Subject(rule)
            return !one.isLast || new.contains { one.beats($0, entirely: true) }
        }.map { $0 + 1 } ?? 0
        return rules[start...].firstIndex(where: \.isException) ?? rules.count
    }

    /// Also a rule that is there already, but above others that win over it.
    private func new(in rules: [Rule]) -> [Subject] {
        let all = added.flatMap { Rule.parse(Data($0.utf8)) }.map(Subject.init)
        func isMissing(_ one: Subject, in list: [Rule]) -> Bool {
            guard let index = list.lastIndex(where: { $0.text == one.rule.text }) else { return true }
            return list[index...].contains { $0.isException != one.rule.isException && Subject($0).beats(one, entirely: !one.isLast) }
        }
        var new = all.filter { !$0.isLast && isMissing($0, in: rules) }, list = rules
        list.insert(contentsOf: new.map(\.rule), at: Self.place(for: new, in: rules))
        for one in all where one.isLast && isMissing(one, in: list) {
            new.append(one)
            list.append(one.rule)
        }
        return new
    }
}

/// What a rule is about, for whoever does not know the syntax.
public struct RuleMeaning: Hashable, Sendable {
    public enum Kind: Sendable {
        /// Everything with this name, or with such a name, wherever it is.
        case named, beginning, ending, containing
        /// One place below the folder of the rule, or all that is in there. An empty name is the folder itself.
        case at, everythingIn
    }

    public let kind: Kind
    public let name: String
    public let isFolder: Bool
    public let isException: Bool

    init(_ kind: Kind, _ name: String, isFolder: Bool = false, isException: Bool = false) {
        (self.kind, self.name, self.isFolder, self.isException) = (kind, name, isFolder, isException)
    }

    /// nil when it takes more than a few words, and for what matches nothing.
    public init?(_ text: String) {
        guard let rule = Rule.parse(Data(text.utf8)).first else { return nil }
        var pattern = rule.pattern[...], kind = rule.nameOnly ? Kind.named : .at
        func drop(_ signs: Name) -> Bool {   // at the end
            guard pattern.reversed().starts(with: signs.reversed()) else { return false }
            pattern.removeLast(signs.count)
            return true
        }
        if pattern.starts(with: ["*", "*", "/"]), !pattern.dropFirst(3).contains("/") { (pattern, kind) = (pattern.dropFirst(3), .named) }
        // `*` ends at the next slash. What lies deeper goes along with its folder, but nothing comes back with it.
        let isDeep = pattern.suffix(2) == ["*", "*"] || !rule.isException || kind == .named
        if isDeep, [["*"], ["*", "*"]].contains(pattern) {
            if rule.foldersOnly { return nil }
            self.init(.everythingIn, "", isException: rule.isException)
            return
        } else if kind == .at {
            if isDeep, drop(["/", "*", "*"]) || drop(["/", "*"]) { kind = .everythingIn }
        } else {
            let isOpen = pattern.first == "*", ends = pattern.count > 1 && pattern.last == "*" && pattern.dropLast().reversed().prefix { $0 == "\\" }.count % 2 == 0
            if isOpen { pattern.removeFirst() }
            if ends { pattern.removeLast() }
            kind = isOpen && ends ? .containing : isOpen ? .ending : ends ? .beginning : .named
        }
        guard let name = Self.plain(pattern), !name.isEmpty, !(rule.foldersOnly && kind == .everythingIn) else { return nil }
        if [.named, .at, .everythingIn].contains(kind), pieces(of: name).contains(where: { ["", ".", ".."].contains($0) }) { return nil }   // no name is like that
        self.init(kind, name, isFolder: rule.foldersOnly, isException: rule.isException)
    }

    /// Without the backslashes that protect a sign. nil when there is one that means something.
    private static func plain(_ pattern: Name.SubSequence) -> String? {
        var name = String.UnicodeScalarView(), rest = pattern
        while let sign = rest.popFirst() {
            if sign == "\\" {
                guard let next = rest.popFirst(), !("A"..."Z").contains(next) else { return nil }   // those never match
                name.append(next)
            } else if ["*", "?", "["].contains(sign) { return nil } else { name.append(sign) }
        }
        return String(name)
    }
}

/// Ready-made rules to start with.
public enum RuleSet: String, CaseIterable, Sendable {
    case node = "Node", python = "Python", terraform = "Terraform"

    public var rules: [String] {
        switch self {
        case .node: return ["node_modules/", ".next/"]
        case .python: return [".venv/", "__pycache__/"]
        case .terraform: return [".terraform/"]
        }
    }

    /// Whether a folder has one of these names, such as `node_modules`.
    public static func isMade(_ path: String) -> Bool { allCases.flatMap(\.rules).contains((path as NSString).lastPathComponent + "/") }

    /// How many items each of these rules would find in a folder that does not have it yet. Quick, because nobody measures them.
    public static func found(in folder: String) throws -> [String: Int] {
        let file = RuleFile.load(from: folder), rules = allCases.flatMap(\.rules).filter { file?.ruleTexts.contains($0) != true }
        var changes = RuleChanges()
        rules.forEach { changes.add($0) }
        let walker = try Walker(root: folder, draft: .draft(of: file, in: folder, text: "", changes: changes))
        walker.search(walker.top)
        let items = walker.scan.ruleFiles.first { $0.folder == folder }.map(walker.scan.items) ?? [:]
        return items.filter { rules.contains($0.key) && !$0.value.isEmpty }.mapValues(\.count)
    }

    /// The content of a new rule file.
    public static func text(for sets: [RuleSet]) -> String {
        "# What matches stays on this Mac and does not sync to iCloud. Same syntax as .gitignore.\n"
            + sets.map { "\n# \($0.rawValue)\n" + $0.rules.joined(separator: "\n") + "\n" }.joined()
    }
}
