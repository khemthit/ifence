import Combine
import FenceCore
import Foundation

/// What the page about a folder shows, and what its button does. Nothing on disk changes before `confirm`.
///
/// A tick means: only on this Mac. The list is the `.icloudignore` of the folder, and most ticks change it.
@MainActor final class Plan: ObservableObject {
    /// One line of the list with its tick.
    struct Row: Identifiable, Equatable {
        /// What somebody else has done to the list since the user said yes to it.
        enum News { case added, gone }

        /// With everything that it matches, or has matched since the page was opened.
        let entry: Entry
        /// It is on the list, or will be.
        let isOn: Bool
        var news: News?
        /// A ready-made kind that is not on the list, and was not ticked in advance.
        var isOffer = false
        /// It is on the list, but has no effect, because another line wins over it.
        var isIdle = false

        /// What it is about stays out of iCloud: a line with its tick, or an exception that does not count while a line is about the same.
        var keepsOut = false
        var id: [String] { entry.id }
    }

    /// What the user has done to the ticks here.
    struct Ticks: Equatable {
        /// To the list of the folder itself.
        var changes = RuleChanges()
        /// What is out of iCloud and goes back, by the path.
        var back: Set<String> = []
        /// Rules that were added. They keep their place, whatever becomes of the tick.
        var typed: [String] = []
        /// Things that were chosen, by the rule for each.
        fileprivate var chosen: [Chosen] = []
        /// What was ticked in advance, and whether that was done. Kept with the ticks, because a look can be overtaken by another one.
        fileprivate var start = RuleChanges(), hasTicked = false

        fileprivate func isChosen(_ rule: String) -> Bool { chosen.contains { $0.one == rule } }

        fileprivate mutating func forget(_ rule: String) {
            changes.takeBack(rule)
            typed.removeAll { $0 == rule }
            chosen.removeAll { $0.one == rule }
        }
    }

    /// The rules for something that was chosen: for it alone, and for everything of its name.
    struct Chosen: Equatable { let one: String, all: String }

    /// A list further down with exceptions that is not there any more, and what the user has said yes to in it.
    struct Gone: Identifiable, Equatable {
        let name: String, entries: [Entry]
        var id: String { name }
    }

    /// What there is to know about something that was chosen, beyond the line for it.
    struct Inside: Equatable, Sendable {
        /// Made by tools, and still in iCloud. Perhaps only that was meant.
        let made: [Item]
        /// Other people have it too.
        let isShared: Bool

        init(of path: String, isShared: Bool) {
            self.isShared = isShared
            var kinds = RuleChanges()
            RuleSet.allCases.flatMap(\.rules).forEach { kinds.add($0) }
            made = RuleSet.isMade(path) || isFile(path) ? [] : (try? Scan(of: path, changes: kinds))?.matched.filter(\.isMade) ?? []
        }
    }

    /// Out of iCloud, and on its way back.
    struct Return: Equatable {
        let item: Item
        /// What is added to a list so that it stays there, and to which one.
        let lines: [String]
        var file: String?
    }

    /// The folder is watched already.
    let isReview: Bool
    @Published private(set) var folder: String?
    /// There is no list in the folder itself.
    @Published private(set) var lacksList = false
    /// The folder around a new one, when that is in iCloud too. A list there can keep all of this one out.
    @Published private(set) var around: Model.Place?
    /// What was chosen for a new page, because all of it should stay out: something in the folder, or the folder itself.
    @Published private(set) var whole: String?
    /// Everything that was chosen and has its tick, by its path.
    @Published private(set) var inside: [String: Inside] = [:]
    /// Why nothing can be done with the new folder: it is not in iCloud, or nothing around it could keep it out.
    @Published private(set) var isOutside = false
    @Published private(set) var isTop = false
    /// It was dragged onto the window, and that may have meant something else than to keep this out of iCloud.
    @Published private(set) var isDropped = false
    /// How many items each ready-made rule would find that is not on the list. nil until that is known, and when all are.
    @Published private(set) var found: [String: Int]?
    @Published private(set) var ticks = Ticks() { didSet { arrange() } }
    /// nil as long as nothing is known, or when the folder cannot be read.
    @Published private(set) var seen: Look? { didSet { clicked = [:]; arrange() } }
    @Published private(set) var message: String? { didSet { messages += 1 } }
    /// Why the folder cannot be read.
    @Published private(set) var failure: Reason?
    /// What the button of a watched folder has done, until the user does something else.
    @Published private(set) var result: String? { didSet { if result != nil, message != nil { message = nil } } }   // the last word counts
    @Published private(set) var isBusy = false
    /// From the button until everything is done.
    @Published private(set) var isApplying = false
    /// Could not be changed after all.
    @Published private(set) var failures: [Skipped] = []
    /// What the button has taken out of iCloud. nil before that.
    @Published private(set) var done: [Item]?
    /// How many items it has put back, and how many of the failures are about that.
    private var back = (done: 0, failed: 0)
    /// Above 0 while the page shows something new that nobody can have read yet.
    @Published private var news = 0

    /// What stays out of iCloud. No line moves when a tick changes.
    private(set) var rows: [Row] = []
    /// What stays in iCloud although a line of the list matches it. Not when it is an item below its line: there it has no tick.
    private(set) var exceptions: [Row] = []
    private var hidden: [Row] = []
    /// Out of iCloud, but no line of any list matches it now.
    private(set) var unlisted: [Item] = []

    let model: Model
    private var modelChanges: AnyCancellable?
    /// Ticks of items whose effect is not known yet.
    private var clicked: [String: Bool] = [:]
    private var turn = 0, messages = 0
    /// The rules that count, with the ticks as they are and as they were at first.
    private var on: Set<String> = [], first: Set<String> = []

    init(model: Model, reviewing folder: String? = nil) {
        self.model = model
        self.folder = folder
        isReview = folder != nil
        // `isPaused` and `standing` come from there.
        modelChanges = model.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var scan: Scan? { seen?.scan }
    var returns: [Return] { seen?.returns ?? [] }
    var gone: [Gone] {
        guard let folder else { return [] }
        return (seen?.gone ?? []).map { Gone(name: relativePath(($0 as NSString).deletingLastPathComponent, in: folder), entries: Entry.list(model.approvedRules[$0] ?? [], items: [:])) }
    }
    /// What rules further up match in the folder. `ifence watch` may be at work there.
    var above: [Item] { seen?.above ?? [] }

    // MARK: The list

    private func arrange() {
        guard let seen, let folder else { return (rows, exceptions, hidden, unlisted, on, first) = ([], [], [], [], [], []) }
        let list = seen.scan.original?.ruleTexts ?? [], news = mainNews, rules = rules, now = Set(rules)
        (on, first) = (seen.inForce(rules), seen.inForce(ticks.start.rules(with: seen.scan.original)))
        let mine = ticks.typed.filter { !list.contains($0) }, gone = news.gone.filter { !(list + mine).contains($0) }
        let kinds = seen.scan.original?.isReadable == false ? [] : RuleSet.allCases.compactMap { kind -> Entry? in
            let left = kind.rules.filter { !(list + mine + gone).contains($0) }
            return left.isEmpty ? nil : Entry(rules: left, title: kind.title, words: Entry.names(left), isException: false, items: Entry.items(of: left, in: seen.known))
        }
        let inAdvance = Set(ticks.start.rules(with: nil)), offers = kinds.filter { !inAdvance.isSuperset(of: $0.rules) }
        // Such as a line for one item that has gone since. Nothing is written that the page does not show.
        let rest = now.subtracting(list + mine + gone + kinds.flatMap(\.rules)).sorted(by: >)
        // A kind falls apart when its rules do not have the same story. What was typed keeps its line whatever becomes of the tick.
        func story(_ rule: String) -> [Bool] { [on, Set(ticks.typed), Set(news.added), Set(news.gone)].map { $0.contains(rule) } }
        let entries = (Entry.list(list, items: seen.known) + kinds.filter { inAdvance.isSuperset(of: $0.rules) } + Entry.list(mine + gone + rest, items: seen.known) + offers)
            .flatMap { entry in entry.rules.count == 1 || Set(entry.rules.map(story)).count == 1 ? [entry] : entry.rules.flatMap { Entry.list([$0], items: seen.known) } }
        let exceptions = entries.filter(\.isException).filter { !$0.rules.allSatisfy(on.contains) }.compactMap(\.rules.last), stayOut = RuleFile.keptOut(exceptions, by: rules)
        let all = entries.map { entry in
            let isOn = entry.rules.allSatisfy(on.contains)
            return Row(entry: entry, isOn: isOn,
                       news: entry.rules.contains(where: news.added.contains) ? .added : entry.rules.contains(where: news.gone.contains) ? .gone : nil,
                       isOffer: offers.contains { $0.rules.contains(entry.rules[0]) }, isIdle: entry.rules.contains { now.contains($0) && !on.contains($0) },
                       keepsOut: entry.isException ? entry.rules.last.map(stayOut.contains) == true : isOn)
        }
        let shown = Set(all.flatMap(\.entry.items).map(\.path)), others = all.filter(\.entry.isException)
        /// Not when its item shows it, and neither does a new half of such a pair. But what others have added is news in any case.
        func standsAlone(_ row: Row) -> Bool {
            guard row.news == nil, let rule = row.entry.rules.last, let meaning = RuleMeaning(rule) else { return true }
            return !(meaning.kind == .at || meaning.kind == .everythingIn && !list.contains(rule)) || !shown.contains(folder + "/" + meaning.name)
        }
        rows = all.filter { !$0.entry.isException }
        (self.exceptions, hidden) = (others.filter(standsAlone), others.filter { !standsAlone($0) })
        unlisted = seen.scan.fenced.filter { $0.rule == nil && !shown.contains($0.path) }
    }

    /// The list of the folder itself as it will be.
    var rules: [String] { ticks.changes.rules(with: scan?.original) }

    /// Those further down in the folder, which win over this one. They are changed where they are.
    var lists: [RuleFile] { scan?.ruleFiles.filter { $0.folder != folder } ?? [] }

    /// What such a list says, in words.
    func entries(of file: RuleFile) -> [Entry] { Entry.list(file.ruleTexts, items: scan?.items(of: file) ?? [:]) }

    func isOut(_ item: Item) -> Bool { seen?.out.contains(item.path) == true }

    /// Whether it is out of iCloud, or will be.
    func isOn(_ item: Item) -> Bool { clicked[item.path] ?? (isOut(item) ? !ticks.back.contains(item.path) : seen?.excepted.contains(item.path) != true) }

    /// What a list further down decides, only that list can change. It can also be the one that keeps an item of this list in iCloud.
    func canSet(_ item: Item) -> Bool {
        guard let folder, !isOut(item) else { return true }
        return item.rule?.file == folder + "/" + RuleFile.name && (isOn(item) || RuleChanges.exceptions(for: item, in: folder)?.last.map(on.contains) == true)
    }

    func set(_ row: Row, isOn: Bool) {
        // The line for a folder can come along with the one for what lies in it, but nothing helps below a folder that is out.
        if isOn, let rule = row.entry.rules.last, let around = RuleFile.folderOut(around: rule.hasSuffix("/**") ? String(rule.dropLast(2)) : rule, in: rules) {
            return message = "“\(shortened(row.entry.title))” lies in “\(shortened(around))”, and that whole folder stays out of iCloud."
        }
        let line = opposite(of: row.entry)
        // When no line is about it any more, nothing would keep it out.
        if !isOn, let line, let rule = row.entry.rules.last, RuleFile.keptOut([rule], by: rules.filter { !row.entry.rules.contains($0) }).isEmpty { return add([line]) }
        change { ticks in
            unite(row, in: &ticks)
            if isOn, let line { ticks.forget(line) }
            if isOn, row.news == .gone { bringBack(row.entry.rules, in: &ticks) }
            set(row.entry.rules, isOn: isOn, in: &ticks)
        }
    }

    /// On means that they count: at their places, or else at the end as well. What has no effect at its place stays there.
    private func set(_ rules: [String], isOn: Bool, in ticks: inout Ticks) {
        guard !rules.isEmpty else { return }
        let list = scan?.original, now = ticks.changes.rules(with: list)
        if isOn { rules.filter { !now.contains($0) }.forEach { ticks.changes.set($0, isOn: true, in: list) } } else { rules.forEach { ticks.changes.takeBack($0) } }
        let idle = seen?.idle(in: ticks.changes.rules(with: list)) ?? []
        if !isOn { return rules.filter { !idle.contains($0) }.forEach { ticks.changes.set($0, isOn: false, in: list) } }
        guard !idle.isDisjoint(with: rules) else { return }
        for rule in rules {
            set(exceptions(to: rule), isOn: false, in: &ticks)
            // What lies in a folder can stay only together with it.
            for line in [rule] + (rule.isException && rule.hasSuffix("/**") ? [String(rule.dropLast(2))] : []) {
                ticks.changes.takeBack(line)
                ticks.changes.add(line)
            }
        }
    }

    /// The line that says the opposite of an exception for one place or one name.
    private func opposite(of exception: Entry) -> String? {
        guard exception.isException, let rule = exception.rules.last, [.at, .named].contains(RuleMeaning(rule)?.kind) else { return nil }
        let line = String(decoding: rule.utf8.dropFirst(), as: UTF8.self)
        return line.isException || RuleChanges.rules(in: line) != [line] ? nil : line   // without its sign, a name can begin with another one
    }

    /// For all of the name, on the list. Whoever wants it out does not want those any more.
    private func exceptions(to rule: String) -> [String] { ["", "/", "/**"].map { "!" + (rule.hasSuffix("/") ? String(rule.dropLast()) : rule) + $0 }.filter(on.contains) }

    /// What somebody else has taken off comes back at the end of the list, where it would win over what stood below it before.
    private func bringBack(_ rules: [String], in ticks: inout Ticks) {
        rules.forEach { ticks.changes.set($0, isOn: true, in: scan?.original) }
        let known = scan?.original.flatMap { model.approvedRules[$0.path] } ?? [], on = Set(ticks.changes.rules(with: scan?.original))
        known.drop { !rules.contains($0) }.filter(on.contains).forEach { ticks.changes.add($0) }
    }

    /// The items follow their line again. What was in the list before stays there.
    private func unite(_ row: Row, in ticks: inout Ticks) {
        for item in row.entry.items where !isOn(item) {
            ticks.back.remove(item.path)
            let lines = RuleChanges.exceptions(for: item, in: folder ?? "") ?? [], isNew = !lines.allSatisfy { scan?.original?.ruleTexts.contains($0) == true }
            lines.forEach { ticks.changes.takeBack($0) }
            if isNew { clicked[item.path] = true }
        }
    }

    func set(_ item: Item, isOn: Bool) {
        // How it goes back is found out by the next look.
        if isOut(item) { return change { if isOn { $0.back.remove(item.path) } else { $0.back.insert(item.path) } } }
        guard let folder, let lines = RuleChanges.exceptions(for: item, in: folder) else {
            return message = "No line can be written for the name “\(shortName(item.path))”."
        }
        change { ticks in
            if isOn || lines.allSatisfy({ scan?.original?.ruleTexts.contains($0) == true }) { set(lines, isOn: !isOn, in: &ticks) } else { lines.forEach { ticks.changes.takeBack($0); ticks.changes.add($0) } }   // at the end again, or a newer line wins
            clicked[item.path] = isOn
        }
    }

    func add(_ rules: [String]) {
        let now = self.rules, known = Set(now), new = rules.filter { rule in
            guard exceptions(to: rule).isEmpty else { return true }
            // Whoever types the name of a folder means what is on the list already.
            guard known.contains(rule), !on.contains(rule + "/") else { return !on.contains(rule + "/") }
            var changes = ticks.changes
            changes.add(rule)
            return changes.rules(with: scan?.original) != now
        }
        guard !new.isEmpty else {
            // What only has its tick here is still a question.
            let list = scan?.original?.ruleTexts ?? []
            if isReview, rules.contains(where: { !list.contains($0) && !list.contains($0 + "/") }) { return result = nil }
            result = (rules.count == 1 ? "“\(Entry.list(rules, items: [:])[0].title)”" : "All of this") + " is on the list already."
            return
        }
        change { ticks in
            for rule in new {
                if !on.contains(rule), !ticks.typed.contains(rule) { ticks.typed.append(rule) }
                set(exceptions(to: rule), isOn: false, in: &ticks)
                ticks.changes.add(rule)
            }
        }
    }

    /// See `catchUp`. A look that is under way is about other ticks, and would bring them back.
    private func change(_ edit: (inout Ticks) -> Void) {
        turn += 1
        isBusy = false
        result = nil
        var new = ticks
        edit(&new)
        ticks = new
    }

    /// Adds a line for each thing that was chosen in the folder. Returns false, and changes nothing, when that is not possible for one of them.
    @discardableResult func keepOut(_ paths: [String], isDropped: Bool = false) -> Bool {
        guard let folder else { return false }
        let left = paths.filter { ignoredItem(around: $0) == nil }, chosen = left.compactMap { path in
            RuleChanges.rule(for: path, in: folder).map { Chosen(one: $0, all: RuleChanges.rule(for: path, in: folder, isEverywhere: true) ?? $0) }
        }
        guard chosen.count == left.count, paths.allSatisfy({ overlap($0, folder) && $0.utf8.count > folder.utf8.count }) else {
            let odd = left.map { relativePath($0, in: folder) }.first { $0.contains(where: \.isNewline) }
            message = odd.map { "No line can be written for the name “\(shortened($0))”." } ?? "Choose something in “\(Model.Folder(path: folder).name)”."
            return false
        }
        if chosen.isEmpty {
            if let item = paths.first { result = "“\(shortened(relativePath(item, in: folder)))” is out of iCloud already." }
        } else {
            // What went back by an exception is out again without it. A line of its own would lose against that one.
            let back = scan?.excepted.filter { left.contains($0.path) && canSet($0) } ?? [], before = ticks
            back.forEach { set($0, isOn: true) }
            // On a new page, another line can have its tick for the same thing already. On any other page it would be out by that.
            let now = rules, new = zip(left, chosen).filter { path, line in
                !back.contains { $0.path == path } && (isReview || RuleFile.keptOut([line.one], by: now).isEmpty || RuleFile.folderOut(around: "!" + line.one, in: now) != nil)
            }.map(\.1)
            if !new.isEmpty { add(new.map(\.one)) }
            ticks.chosen += new.filter { !ticks.chosen.contains($0) }
            self.isDropped = isDropped && ticks != before
        }
        return true
    }

    /// Adds the line for all that lies in the folder, below all others. So no exception counts any more, until this line is taken off again.
    func keepAllOut() {
        if !isReview { whole = folder }   // also when it was about something in there before
        guard !takesAll else {
            // Or it is still the question.
            return result = isReview && Self.takesAll(scan?.original?.ruleTexts ?? []) ? "Everything in “\(name)” is " + (scan?.matched.isEmpty == true && !leavesSomething ? "out of iCloud" : "on the list") + " already." : nil
        }
        change { ticks in
            if !ticks.typed.contains(Self.all.one) { ticks.typed.append(Self.all.one) }
            ticks.changes.add(Self.all.one)
            if !ticks.chosen.contains(Self.all) { ticks.chosen.append(Self.all) }
        }
    }

    private static let all = Chosen(one: RuleChanges.everything, all: RuleChanges.everything)
    static func isAboutAll(_ rule: String) -> Bool { RuleMeaning(rule).map { $0.kind == .everythingIn && $0.name.isEmpty && !$0.isException } == true }
    /// Nothing in the folder is left in iCloud.
    private var takesAll: Bool { Self.takesAll(rules) }
    private static func takesAll(_ rules: [String]) -> Bool { rules.lastIndex(where: isAboutAll).map { !rules[$0...].contains(where: \.isException) } == true }

    /// The list waits for the user, and the button of the page would say yes to this as well.
    func postpone(_ paths: [String]) {
        guard scan != nil, let path = paths.first else { return }
        message = "First decide about the list. Then choose \(paths.count == 1 ? "“\(shortened((path as NSString).lastPathComponent))”" : "them") once more."
    }

    /// The folder itself, and that has to stay.
    func refuseAll() { message = Self.top(name) }
    private static func top(_ name: String) -> String { "“\(name)” itself has to stay in iCloud. What lies in it can stay out: choose that instead." }

    /// Where something that was chosen is.
    private func place(of chosen: Chosen) -> String? { RuleMeaning(chosen.one).map { $0.name.isEmpty ? folder ?? "" : (folder ?? "") + "/" + $0.name } }

    private func isTicked(_ chosen: Chosen) -> Bool { on.contains(chosen.one) || on.contains(chosen.all) }

    /// On a new page about something in the folder, all that lies around it is none of its business.
    private var onlyAbout: Set<String>? { isReview || whole == nil || whole == folder ? nil : Set(ticks.chosen.compactMap(place)) }

    /// Somebody adds the folder after something in it was chosen. That keeps its tick, beside the usual ones.
    func takeAsUsual() {
        if whole == nil { return }
        whole = nil
        change { $0.hasTicked = false }
    }

    /// Only one thing was chosen for this page, and it has seen what that means.
    var isAboutOne: Bool { ticks.chosen.count == 1 && (isUpToDate || isRefused || failure != nil) }

    /// Lines that were there before.
    var hasLists: Bool { scan?.original?.ruleTexts.isEmpty == false || lists.contains { !$0.ruleTexts.isEmpty } }

    /// More would leave iCloud than what was chosen, now or as soon as it is on this Mac, or nobody knows, because of the lists that are there already.
    var takesMore: Bool {
        guard let scan, scan.readsAllRules, scan.original?.isReadable != false else { return true }
        guard let chosen = onlyAbout, hasLists else { return false }
        return !unseen.isEmpty || (leaving.map(\.path) + stuck.map(\.path)).contains { !chosen.contains($0) }
    }

    /// Chosen folders in which tools have made something. Perhaps only that was meant, so there are two answers, and none is recommended.
    private var projects: [Chosen] { ticks.chosen.filter { isTicked($0) && place(of: $0).flatMap { inside[$0] }?.made.isEmpty == false } }
    var made: [Item] { projects.compactMap { place(of: $0).flatMap { inside[$0] } }.flatMap(\.made) }

    /// The other answer: not those folders, but the usual things, wherever they are in the folder of this page.
    func keepMadeOut() {
        let projects = projects
        change { ticks in
            projects.flatMap { [$0.one, $0.all] }.forEach { ticks.forget($0); ticks.changes.set($0, isOn: false, in: scan?.original) }   // it can be on the list already
            if !isReview, lacksList {   // as on a page where nothing was chosen
                ticks.hasTicked = false
                tickInAdvance(&ticks)
            } else {
                set(RuleSet.allCases.flatMap(\.rules).filter { !on.contains($0) }, isOn: true, in: &ticks)
            }
        }
        if ticks.chosen.isEmpty { whole = nil }
        isDropped = false
        if isReview, !hasChanges { result = "That is on the list already." + (isPaused ? " " + Self.paused : "") }
    }

    /// Something in what was chosen that is out of iCloud already.
    var outAlready: [Item] {
        let chosen = offered.map(\.path)
        return (watched?.items ?? []).filter { item in chosen.contains { $0 != item.path && $0.utf8.count < item.path.utf8.count && overlap($0, item.path) } }
    }

    /// Nobody can know which answer is the right one.
    var isUnclear: Bool { isDropped || !projects.isEmpty || !ticks.chosen.isEmpty && !outAlready.isEmpty }

    /// The page of a folder that was found again.
    func welcomeBack() { result = "Everything goes on as before." }

    /// Somebody wants to add this folder again, or one in it.
    func refer(to path: String) {
        guard let folder else { return }
        let inside = shortened((path as NSString).lastPathComponent)
        // The list can be there only for something that was kept out as a whole. Whoever adds a folder expects the usual things.
        if isCalm, ignoredItem(around: path) == nil, !RuleSet.allCases.flatMap(\.rules).contains(where: on.contains) { return keepMadeOut() }
        result = path == folder ? "“\(name)” is in iFence already."
            : ignoredItem(around: path).map { "“\(relativePath($0, in: folder))” is out of iCloud already." }
            ?? "“\(inside)” lies in “\(name)”, which is in iFence already. The ticks above count for it too. To keep all of it out of iCloud, use “Keep Something Else Out…”."
    }

    /// nil for a line that was there before, and for one that was typed.
    func chosen(for row: Row) -> Chosen? {
        let list = scan?.original?.ruleTexts ?? []
        return ticks.chosen.first { [[$0.one], [$0.all]].contains(row.entry.rules) && $0.one != $0.all && !list.contains($0.one) && !list.contains($0.all) }
    }

    func set(_ row: Row, isEverywhere: Bool) {
        guard let chosen = chosen(for: row), let old = row.entry.rules.first else { return }
        let new = isEverywhere ? chosen.all : chosen.one
        change { ticks in
            unite(row, in: &ticks)
            ticks.changes.takeBack(old)
            ticks.changes.add(new)
            ticks.typed = ticks.typed.map { $0 == old ? new : $0 }
        }
    }

    /// Rules in what somebody has typed. A path to something in the folder becomes the line for it.
    func rules(in text: String) -> [String] {
        guard let folder else { return [] }
        return text.components(separatedBy: .newlines).flatMap { line -> [String] in
            let trimmed = line.trimmingCharacters(in: .whitespaces), isQuoted = ["\"\"", "''", "“”"].contains(String(trimmed.prefix(1) + trimmed.dropFirst().suffix(1)))
            let typed = isQuoted ? String(trimmed.dropFirst().dropLast()) : trimmed
            // The whole path, or one that begins with the name of the folder.
            for path in [(typed as NSString).expandingTildeInPath, (folder as NSString).deletingLastPathComponent + "/" + typed] where typed.contains("/") {
                if let real = realPath(path), let rule = RuleChanges.rule(for: real, in: folder) { return [rule] }
            }
            return RuleChanges.rules(in: isQuoted ? typed : line)
        }
    }

    /// What is different from the list that the user said yes to last. An exception is gone as well when another line wins over it now.
    struct News: Equatable { var added: [String] = [], gone: [String] = [] }

    /// Nothing for a new folder: there, all of it is new.
    func news(in file: RuleFile) -> News { seen?.news[file.path] ?? News() }

    private var mainNews: News { scan?.original.map(news) ?? News() }

    /// Somebody else has changed the list, and the ticks are not as they were before that.
    var canUndoNews: Bool {
        let now = Set(rules), news = mainNews
        return canChange && (news.added.contains(where: now.contains) || !news.gone.allSatisfy(on.contains))
    }

    /// The button says yes to what somebody else has done to a list.
    var acceptsNews: Bool { canUndoNews || lists.contains { news(in: $0) != News() } || seen?.gone.isEmpty == false }

    /// Takes back what somebody else has done to the list of the folder. Returns whether it can be saved without another question: it is as the
    /// user has said yes to it, and by it nothing leaves iCloud or goes back there. The lists further down go on waiting for the user.
    func undoNews() async -> Bool {
        let news = mainNews
        var new = ticks
        news.added.forEach { new.changes.set($0, isOn: false, in: scan?.original) }
        bringBack(news.gone, in: &new)
        guard await look(with: new), let seen, let file = scan?.original else { return false }
        let known = model.approvedRules[file.path] ?? []
        return !seen.scan.matched.contains { $0.rule?.file == file.path } && returns.isEmpty && seen.gone.isEmpty && seen.scan.readsAllRules
            && Set(rules) == Set(known) && RuleFile.overruled(in: rules, before: known).isEmpty
    }

    // MARK: The button

    /// Also while the page looks once more: the button does that itself before it changes anything.
    var canConfirm: Bool { !isApplying && showsDecision }
    private var showsDecision: Bool { news == 0 && isUpToDate && hasDecision }
    /// The page is about the ticks as they are now.
    var isUpToDate: Bool { seen?.ticks == ticks }

    /// Ticks of the user that the button has not been used for.
    var hasChanges: Bool { done == nil && (on != first || !ticks.back.isEmpty) }

    /// What matches and is in iCloud all the same, and what nobody could look into. The watch may know more than one look does.
    var leftAlone: [Skipped] {
        let seen = scan.map { $0.skipped + $0.unreadable } ?? [], paths = Set(seen.map(\.path))
        if let chosen = onlyAbout { return (scan?.skipped ?? []) + (scan?.unreadable ?? []).filter { chosen.contains($0.path) } }
        return seen + (isReview ? watched?.skipped ?? [] : []).filter { !paths.contains($0.path) }
    }

    /// Folders that are only in iCloud, such as photos that macOS has moved out to save space. No line is about them, and nobody has to do anything.
    var unseen: [Skipped] { scan?.unread.filter { $0.reason == .notDownloaded } ?? [] }

    /// What could leave iCloud if the user did something about it. Most of it is not completely on this Mac.
    var stuck: [Skipped] { leftAlone.filter { ![.link, .ignoredByOther, .secondName].contains($0.reason) } }

    /// Not all of the folder can leave. A file with a second name never can.
    var leavesSomething: Bool { leftAlone.contains { $0.reason != .ignoredByOther } }

    /// A new folder that cannot be added, or cannot leave.
    var isRefused: Bool { !isReview && scan == nil && message != nil && failure == nil }

    /// Rules that cannot be read cannot be changed either.
    var canChange: Bool { scan != nil && scan?.original?.isReadable != false }

    /// The page of a watched folder where nothing is left to decide.
    var isOnlyInformation: Bool { isReview && scan != nil && isUpToDate && !hasDecision && !lacksList }

    private var hasDecision: Bool {
        guard let scan else { return false }
        if !isReview { return !scan.ruleFiles.isEmpty && scan.original?.isReadable != false }
        // The user can also be fine with the lists that are left further down. What only matches is the business of the watch.
        return lacksList && scan.hasUsableRules || !returns.isEmpty || scan.ruleFiles.contains { $0.state == .notApproved }
    }

    /// The user has changed a tick on the page of every day. That is a question to be answered now. While something about the
    /// folder itself is open, the ticks belong to the button of the page.
    var isAsking: Bool { isCalm && hasChanges }

    /// The user has said yes to every list of the folder as it is now.
    var isCalm: Bool {
        // The watch waits a moment before it reports a change, so what this page has seen counts as well.
        let lists = (scan?.ruleFiles.filter { !$0.isDraft } ?? []) + (scan?.original.map { [$0] } ?? [])
        return isReview && !lacksList && standing?.needsAttention == false && lists.allSatisfy { $0.state == .approved }
    }

    /// A new folder without anything that iFence knows. The user has chosen it for a reason, and is asked for that.
    var foundNothing: Bool {
        guard !isReview, lacksList, !hasChanges, above.isEmpty, let scan else { return false }
        return [scan.matched, scan.fenced, scan.excepted].allSatisfy(\.isEmpty) && leftAlone.isEmpty && scan.ruleFiles.allSatisfy(\.isDraft)
    }

    /// Lines whose tick is not as it is on the list.
    var changed: [Row] {
        (rows + exceptions + hidden).filter { $0.isOn != $0.entry.rules.allSatisfy(first.contains) }
    }

    /// What a new page is about, as long as it has its tick.
    var chosen: [Row] { whole == nil ? [] : changed.filter { $0.isOn && !$0.entry.isException } }

    /// All that lies in the folder would stay out, and that is new.
    var isAboutAll: Bool { takesAll && (!isReview || changed.contains { $0.isOn && $0.entry.rules.contains(where: Self.isAboutAll) }) }

    /// Those that a question is about when nothing changes in iCloud now: what stays out, or else what comes off the list, or else what stays in iCloud.
    var decisive: [Row] {
        let rows = changed
        return [rows.filter(\.keepsOut), rows.filter { !$0.isOn }].first { !$0.isEmpty } ?? rows
    }

    /// Lines that the user has just ticked.
    var tickedRules: [String] { changed.filter { $0.isOn && !$0.entry.isException }.flatMap(\.entry.rules) }
    /// Those of all lists in the folder. Before the first look, as the user has said yes to them.
    var allRules: [String] { scan?.ruleFiles.flatMap(\.ruleTexts) ?? model.approvedRules.filter { file, _ in folder.map { overlap($0, file) } == true }.flatMap(\.value) }
    var keepsNewOnesOut: Bool { Self.isAboutMany(allRules) }
    /// Whether anything can go to iCloud while iFence is not open, or could leave it. What has its mark stays out in any case, and so does all that lies in it.
    var hasToRun: Bool { !stuck.isEmpty || keepsNewOnesOut || Self.isMadeAgain(allRules) || Self.isAboutFiles(allRules) }
    /// More than certain places, where there is something already.
    static func isAboutMany(_ rules: [String]) -> Bool { rules.contains { !$0.isException && RuleMeaning($0)?.kind != .at } }
    /// A tool can put a new one in such a place.
    static func isMadeAgain(_ rules: [String]) -> Bool { rules.contains { !$0.isException && RuleSet.isMade(RuleMeaning($0)?.name ?? "") } }
    /// Many apps write a new file when they save, and that one has no mark.
    static func isAboutFiles(_ rules: [String]) -> Bool { rules.contains { !$0.isException && RuleMeaning($0)?.kind == .at && RuleMeaning($0)?.isFolder == false } }

    /// What is still in iCloud of the lines that were ticked just now.
    private var wanted: [Item] { changed.filter { $0.isOn && !$0.entry.isException }.flatMap(\.entry.items).filter { !isOut($0) } }

    /// What a question about more than one is about: all that would leave iCloud, and what the user has taken out of that again.
    var offered: [Item] {
        let new = wanted, known = Set(new.map(\.path))
        return new + leaving.filter { !known.contains($0.path) }
    }

    /// What the button takes out of iCloud. A question is only about its own tick: what the list matches in any case is the business of the
    /// watch, and while iFence is paused, that of Resume.
    var leaving: [Item] {
        guard let seen else { return [] }
        guard isCalm else { return seen.scan.matched }
        let wanted = Set(wanted.map(\.path))
        return seen.scan.matched.filter { !seen.due.contains($0.path) || wanted.contains($0.path) }
    }

    /// What the button does, in its own words.
    var action: String {
        let out = leaving.count, back = returns.count, accept = acceptsNews ? "Accept and " : ""
        if out > 0, back > 0 { return "Remove \(count(out, "Item")), Put \(back) Back" }
        if out > 0 { return accept + "Remove \(count(out, "Item")) from iCloud" }
        if back > 0 { return accept + "Put \(count(back, "Item")) Back in iCloud" }
        if !isReview { return chosen.isEmpty ? "Add Folder" : "Keep Out of iCloud" }
        if isAsking, let row = decisive.first { return row.keepsOut ? "Keep Out of iCloud" : row.isOn ? "Keep in iCloud" : "Take Off the List" }
        let isNew = scan?.ruleFiles.contains(where: \.isDraft) == true
        if lacksList { return isNew ? "Use This List" : "Use the Other Lists" }
        if acceptsNews { return "Accept the Changes" }
        return hasDecision && !isNew ? "Use This List" : "Save"
    }

    var isPaused: Bool { model.isPaused }

    /// What the app knows about the folder. nil as long as it is not added.
    var watched: Model.Folder? { model.folders.first { $0.path == folder } }

    /// The part of it that matters for the ticks, or for a new folder, the one that is in its way. Sizes change all the time.
    var standing: Model.Folder? {
        guard let folder else { return nil }
        return model.folders.first { isReview ? $0.path == folder : $0.problem != .gone && overlap($0.path, folder) }.map { Model.Folder(path: $0.path, review: $0.review, problem: $0.problem) }
    }

    /// Takes a new folder from the open panel or from Finder. `whole`: something in it that should stay out, or the folder itself for all that
    /// lies in it. Then nothing else is ticked.
    func choose(_ chosen: String, whole: String? = nil) async {
        (folder, self.whole, ticks.hasTicked) = (chosen, whole, whole != nil)   // at once, because Finder can bring more for this page at any time
        if whole == chosen { keepAllOut() }
        let odd = whole.flatMap { $0 == chosen || keepOut([$0]) ? nil : $0 }
        isBusy = true
        guard let path = try? await offMain({ realPath(chosen) }) else { return (folder, message, isBusy) = (nil, "This folder was not found, or there is no access to it.", false) }
        folder = path
        around = await model.place(around: path)
        await look()
        if let odd { keepOut([odd]) }   // says why not, which the look has taken away
    }

    /// Takes every tick back to where it was.
    func reset() async {
        (isDropped, result) = (false, nil)
        (clicked, inside) = ([:], [:])
        if !lacksList { ticks = Ticks() }   // at once: the next click may come before the look is done
        await look(with: Ticks())
    }

    /// Looks when a tick was changed. For a folder that is gone there is nothing to look at.
    func catchUp() async { if !isUpToDate, !isBusy, standing?.problem != .gone { await look() } }

    /// Finds out what the ticks would do now. Others than those on the page take their place when that is known, so that nothing
    /// flickers. Returns false when a newer look has taken over.
    @discardableResult func look(with new: Ticks? = nil) async -> Bool {
        guard let folder else { return false }
        turn += 1
        let turn = turn, messages = messages
        isBusy = true
        // Every time, because another window may have added a folder around this one or in it.
        let isTop = whole == folder ? await model.isTop(folder) : false, refusal = isReview ? nil : await model.rejection(of: folder)
        if !isReview, let rejection = refusal ?? (isTop ? Self.top(name) : nil) {
            let isOutside = await model.isOutside(folder)
            guard turn == self.turn else { return false }
            (self.isOutside, self.isTop) = (isOutside, refusal == nil)
            seen = nil
            failure = nil
            lacksList = false
            message = rejection
            isBusy = false
            return true
        }
        do {
            var ticks = new ?? ticks
            if !ticks.hasTicked, !isReview || standing?.problem == .noRules {
                let list = try await offMain { RuleFile.load(from: folder) }
                guard turn == self.turn else { return false }
                if list == nil, tickInAdvance(&ticks), seen == nil { self.ticks = ticks }   // at once, or something that is chosen meanwhile would take their place
            }
            let known = new == nil ? seen?.known ?? [:] : [:], due = seen?.due ?? [], isShared = model.isShared
            let unknown = ticks.chosen.compactMap(place(of:)).filter { inside[$0] == nil }
            async let news = offMain { Dictionary(unknown.map { ($0, Inside(of: $0, isShared: isShared($0))) }) { first, _ in first } }
            let look = try await offMain { [ticks, lists = isReview ? model.approvedRules : nil] in try Look(at: folder, ticks: ticks, known: known, due: due, lists: lists) }
            let more = (try? await news) ?? [:]
            guard turn == self.turn else { return false }
            if onlyAbout?.isEmpty == false, look.ticks.chosen.isEmpty, let refusal = look.refusal {   // nothing is left of what the page is about
                (seen, failure, lacksList, message, isBusy) = (nil, nil, false, refusal, false)
                return true
            }
            inside.merge(more) { $1 }
            // A review is about the lists that are there, unless the main one went missing or none is left. What was ticked for a
            // missing one stays on the page in any case.
            let lacksList = look.scan.original == nil
                && (!isReview || standing?.problem == .noRules || self.lacksList && ticks.changes != RuleChanges() || look.scan.ruleFiles.allSatisfy(\.isDraft))
            ticks = look.ticks
            if lacksList, tickInAdvance(&ticks) { return await self.look(with: ticks) }
            self.ticks = ticks
            self.lacksList = lacksList
            if seen?.scan.original?.ruleTexts != look.scan.original?.ruleTexts { found = nil }
            seen = look
            if found == nil { lookForMore(in: folder) }
            message = look.refusal ?? (messages == self.messages ? nil : message)   // what was said meanwhile is about something else
            if !hasChanges { isDropped = false }
            failure = nil
        } catch {
            guard turn == self.turn else { return false }
            seen = nil
            failure = error as? Reason ?? .system(EIO)
            message = "iFence cannot read this folder: \(failure!.text)."
        }
        isBusy = false
        return true
    }

    /// Finds out how much there is of the kinds that are not on the list. The page does not wait for it.
    private func lookForMore(in folder: String) {
        let list = scan?.original?.ruleTexts
        guard whole == nil, rows.contains(where: { !$0.isOn && $0.entry.items.isEmpty }) else { return }   // see `FolderPage.lists`
        Task {
            guard let found = try? await offMain({ try RuleSet.found(in: folder) }), self.folder == folder, list == scan?.original?.ruleTexts else { return }
            self.found = found
        }
    }

    /// Nobody has to know what their projects are made of, or will be: the ready-made rules are all ticked. A list that went missing
    /// is offered as it was. Only once: what the user takes away stays away. Returns whether a tick has changed.
    @discardableResult private func tickInAdvance(_ ticks: inout Ticks) -> Bool {
        guard !ticks.hasTicked, let folder else { return false }
        ticks.hasTicked = true
        let former = model.approvedRules[folder + "/" + RuleFile.name] ?? []
        let kinds = RuleSet.allCases.filter { former.isEmpty || $0.rules.allSatisfy(former.contains) }.flatMap(\.rules)
        for rule in former + kinds {
            ticks.changes.add(rule)
            ticks.start.add(rule)
        }
        ticks.typed += former.filter { !kinds.contains($0) }
        return true
    }

    /// For a page that is open while things change.
    func follow() async {
        if isApplying || done != nil { return }
        if isReview, standing.map({ $0.problem == .gone }) ?? true {   // nothing of it is true any more
            turn += 1
            (seen, message, failure, result, isBusy, ticks) = (nil, nil, nil, nil, false, Ticks())
        } else if seen != nil || !isBusy {   // or a long look would begin anew each time the user comes back, and never end
            _ = await lookAgain()
            if let folder { lookForMore(in: folder) }
        }
    }

    /// Returns whether the page still shows what it showed before. If not, the button waits a second: a click may be on
    /// its way, or be the second one of a double click, and nobody has read the new list yet.
    private func lookAgain() async -> Bool {
        let shown = isUpToDate ? scan?.ruleFiles : nil, before = effect, lacked = lacksList, note = message
        guard await look(), let scan else { return false }
        if let shown {
            let isAboutRules = scan.ruleFiles != shown || lacksList != lacked
            let isNew = lacksList || seen?.gone.isEmpty == false || !scan.ruleFiles.allSatisfy { model.approvedRules[$0.path] == $0.ruleTexts }
            if !isAboutRules, effect == before {
                message = message ?? note
                return true
            }
            // A list that was approved elsewhere meanwhile leaves nothing to check.
            if hasDecision || !isReview {
                message = isAboutRules && !isNew ? "The list was saved again in the meantime. Please check it."
                    : "The \(isAboutRules ? "list was changed" : "items have changed") in the meantime. Please check it again."
            }
        } else if note == nil {
            return false   // the first look at these ticks, which is no news. After a message, the list was away
        }
        news += 1
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            news -= 1
        }
        return false
    }

    /// What the button would do. Sizes grow all the time.
    private var effect: [[String]] { [leaving.map(\.path), above.map(\.path)] + returns.map { [$0.item.path] + $0.lines } }

    /// Does what the page shows. Returns false if nothing was done. `isUndo`: see `undoNews`.
    func confirm(isUndo: Bool = false) async -> Bool {
        guard canConfirm, let folder else { return false }
        isApplying = true
        model.changes += 1
        defer { (isApplying, model.changes) = (false, model.changes - 1) }
        // The list may be old, and the button has to do exactly what it says.
        guard await lookAgain(), showsDecision, let scan = isUndo ? scan?.withoutListsFurtherDown : scan else { return false }
        isBusy = true
        message = nil
        do {
            let returns = returns, leaving = isUndo ? [] : leaving
            let (stuck, left) = try await offMain {
                (try scan.apply(to: leaving).skipped, SyncAgain.letGo(of: returns.map(\.item), in: folder, adding: Dictionary(uniqueKeysWithValues: returns.map { ($0.item.path, $0.lines) })))
            }
            (failures, back) = (stuck + left, (returns.count - left.count, left.count))
            isBusy = false
            let stayed = Set(failures.map(\.path)), out = leaving.filter { !stayed.contains($0.path) }
            model.approved(scan, isFineWithoutMain: lacksList, without: seen?.gone ?? [], out: out, back: returns.map(\.item.path).filter { !stayed.contains($0) }, failures: failures)
            if !isReview { model.add(folder) }
            done = out
            if isReview, failures.isEmpty {   // the page itself shows what has become of it
                let summary = summary
                await goOn()
                result = summary
            }
            return true
        } catch is RulesChanged {
            isBusy = false
            _ = await lookAgain()
        } catch {
            isBusy = false
            message = "The list could not be saved" + ((error as? Reason).map { ": \($0.text)." } ?? ". " + error.localizedDescription)
        }
        return false
    }

    /// What the button has done.
    var summary: String {
        let done = done ?? [], are = done.count == 1 ? "is" : "are", stuck = failures.count - back.failed
        var words = done.isEmpty ? [] : ["\(Self.total(done)), \(are) out of iCloud now." + (done.allSatisfy(\.isMade) ? "" : " Finder still shows \(done.count == 1 ? "it" : "them") in “\(name)”, and that is the only copy.")]
        if back.done > 0 { words.append("\(count(back.done, "item")) \(back.done == 1 ? "goes" : "go") back to iCloud. This can take a while.") }
        if failures.contains(where: { $0.path.hasSuffix("/" + RuleFile.name) }) {
            words.append("iFence could not write to the list, so it does not count yet. See in Finder whether it is locked, and then say yes to it here again.")
        } else if stuck > 0 {
            let isOne = stuck == 1, them = words.isEmpty ? isOne ? "It is" : "They are" : isOne ? "The other one is" : "The others are"
            words.append("\(them) tried again when " + (model.isPaused ? "you resume iFence." : "something changes in \(isOne ? "it" : "them")."))
        }
        if back.failed > 0 { words.append("What could not go back is still out of iCloud. To try again, take its tick away.") }
        if !words.isEmpty { return words.joined(separator: " ") }
        return isReview ? "Saved." : "Nothing has left iCloud. " + (model.isPaused ? Self.paused : "When something on the list turns up, iFence keeps it out.")
    }

    /// Back to the page of a watched folder, when the user has read what was done.
    func goOn() async {
        done = nil
        failures = []
        await reset()
    }
}

extension Scan {
    /// Folders that nobody could look into. Not those that are only in iCloud: see `Plan.unseen`.
    var unreadable: [Skipped] { unread.filter { $0.reason != .notDownloaded } }
}

/// One look at the disk, off the main thread.
struct Look: Sendable {
    let scan: Scan
    /// What it was about. Those that nothing can come of are gone.
    private(set) var ticks: Plan.Ticks
    /// What each rule matches, or has matched before its tick was taken away.
    private(set) var known: [String: [Item]]
    /// By their paths.
    let out: Set<String>, excepted: Set<String>
    let above: [Item]
    /// Lists further down with exceptions that the user has said yes to, and that are not there any more. Nothing keeps those things in iCloud now.
    let gone: [String]
    /// What somebody else has done to each list, by its path.
    let news: [String: Plan.News]
    /// What the list of the folder said when the user said yes to it. nil when it still counts, and for a new folder.
    private let former: [String]?
    /// Something on that list has no effect, or will have none with the ticks.
    private let canBeIdle: Bool
    /// What matches without any tick.
    let due: Set<String>
    private(set) var returns: [Plan.Return] = []
    /// Why something that the user wanted cannot be done.
    private(set) var refusal: String?

    /// `known`, `due`: from the look before. `lists`: those that the user has said yes to, with their rules. nil for a new folder.
    init(at folder: String, ticks: Plan.Ticks, known: [String: [Item]], due: Set<String>, lists: [String: [String]]?) throws {
        var ticks = ticks, scan = try Scan(of: folder, draft: RuleSet.text(for: []), changes: ticks.changes)
        // A line for one thing that is there has to do something, or the question would promise what the button cannot do.
        let items = scan.matched + scan.fenced, own = folder + "/" + RuleFile.name
        let found = Set(items.filter { $0.rule?.file == own }.map(\.path) + (scan.skipped + scan.unread).map(\.path))
        for rule in ticks.changes.rules(with: scan.original) where !rule.isException && scan.original?.ruleTexts.contains(rule) != true {
            guard let meaning = RuleMeaning(rule), meaning.kind == .at, case let path = folder + "/" + meaning.name, !found.contains(path) else { continue }
            guard let real = realPath(path) else {
                // What was typed can be about something to come. But what was chosen was there.
                if ticks.isChosen(rule) {
                    refusal = "“\(shortened(meaning.name))” is not there any more. It was renamed, moved or deleted."
                    ticks.forget(rule)
                }
                continue
            }
            guard !found.contains(real), !(meaning.isFolder && isFile(real)) else { continue }
            let around = items.first { real.utf8.starts(with: ($0.path + "/").utf8) }.map { "leaves iCloud together with “\(shortened($0.name))”." }
            let itself = items.first { $0.path == real }.map { $0.rule.map { "is on the list in “\(relativePath(($0.file as NSString).deletingLastPathComponent, in: folder))” already." } ?? "is out of iCloud already." }
            refusal = "“\(shortened(meaning.name))” " + (around ?? itself ?? "stays in iCloud because of an exception on a list.")
            ticks.forget(rule)
        }
        if refusal != nil { scan = try Scan(of: folder, draft: RuleSet.text(for: []), changes: ticks.changes) }
        (self.scan, self.ticks) = (scan, ticks)
        above = matchedFromAbove(folder, draft: scan.ruleFiles.first(where: \.isDraft))
        gone = (lists ?? [:]).filter { file, rules in
            let place = (file as NSString).deletingLastPathComponent
            return place != folder && overlap(folder, place) && rules.contains(where: \.isException) && fileNumber(of: place) != nil && RuleFile.load(from: place) == nil
        }.keys.sorted()
        let main = scan.original.map { [$0] } ?? [], changed = (main + scan.ruleFiles.filter { $0.folder != folder }).filter { $0.state == .notApproved }
        news = lists.map { lists in
            Dictionary(uniqueKeysWithValues: changed.map { file in
                let known = lists[file.path] ?? [], there = Set(known), now = file.ruleTexts, left = Set(now).subtracting(RuleFile.overruled(in: now, before: known))
                return (file.path, Plan.News(added: now.filter { !there.contains($0) }, gone: known.filter { !left.contains($0) }))
            })
        } ?? [:]
        former = changed.first { $0.folder == folder }.flatMap { lists?[$0.path] }
        canBeIdle = ![scan.original?.ruleTexts ?? [], ticks.changes.rules(with: scan.original)].allSatisfy { [former] in Self.idle($0, former).isEmpty }
        self.due = ticks.changes == RuleChanges() ? Set(scan.matched.map(\.path)) : due
        out = Set(scan.fenced.map(\.path))
        excepted = Set(scan.excepted.map(\.path))
        self.ticks.back.formIntersection(out)   // the others are gone, or in iCloud again
        let list = Set(scan.original?.ruleTexts ?? []), on = Set(ticks.changes.rules(with: scan.original))
        let hits = scan.ruleFiles.first { $0.folder == folder }.map(scan.items) ?? [:], hit = Set((scan.matched + scan.fenced + scan.excepted).filter { $0.rule != nil }.map(\.path))
        // A line without its tick keeps its items. But what is out and stays out is none of its business when it is not on the list.
        self.known = hits
        for (rule, items) in known where !on.contains(rule) { self.known[rule] = items.filter { !hit.contains($0.path) && (list.contains(rule) || !out.contains($0.path)) } }
        // Whoever takes a line off the list wants its items back.
        let followers = Set(known.filter { list.contains($0.key) && !on.contains($0.key) }.values.joined().map(\.path))
        for item in scan.fenced {
            let isChosen = ticks.back.contains(item.path)
            guard isChosen || item.rule == nil && followers.contains(item.path) else { continue }
            // It needs no line when none matches it any more. But an exception for a folder alone is not one for what lies in it.
            guard isChosen || scan.outDespiteException.contains(item.path) else { returns.append(Plan.Return(item: item, lines: [])); continue }
            do {
                let action = try SyncAgain(item, in: folder, after: scan)
                returns.append(Plan.Return(item: item, lines: action.lines, file: action.ruleFile))
            } catch {
                self.ticks.back.remove(item.path)
                if error as? Reason != .vanished { refusal = "“\(shortName(item.path))” cannot go back to iCloud now. " + Self.words(for: error) }
            }
        }
    }

    /// Lines without any effect, because another one wins.
    func idle(in rules: [String]) -> Set<String> { Self.idle(rules, former) }

    /// The rules of the list that count: all but those.
    func inForce(_ rules: [String]) -> Set<String> { canBeIdle ? Set(rules).subtracting(Self.idle(rules, former)) : Set(rules) }   // for a long list, that takes a while

    private static func idle(_ rules: [String], _ former: [String]?) -> Set<String> {
        RuleFile.overruled(in: rules, before: nil).union(former.map { RuleFile.overruled(in: rules, before: $0) } ?? [])
    }

    private static func words(for error: Error) -> String {
        switch error {
        case Reason.secondName: return "The list also has another name (hard link), such as .gitignore. A line for it would change both."
        default: return "The reason: \((error as? Reason)?.text ?? error.localizedDescription)."
        }
    }
}
