import FenceCore
import Foundation

/// What the page of a folder says.
extension Plan {
    /// How things stand, at the top of the page.
    struct Status: Equatable {
        enum Sign { case good, paused, warns }

        /// The news or the question. Without either, the name of the folder.
        var title: String
        var sign: Sign?
        /// What a glance has to find.
        var number = ""
        var words: String
    }

    var name: String { folder.map { shortened(folderName($0, among: model.folders.map(\.path))) } ?? "" }

    var status: Status {
        guard isReview else { return offer }
        guard let folder = watched else { return Status(title: name, words: "") }
        switch folder.problem {
        case .gone:
            guard let place = folder.newPlace else { return Status(title: "“\(name)” was moved or deleted", sign: .warns, words: "New items in it go to iCloud.") }
            return Status(title: newName.map { "“\(name)” is now “\($0)”" } ?? "“\(name)” is now in “\(folderName((place as NSString).deletingLastPathComponent))”", sign: .warns,
                          words: "Until you go on with it, new items in it go to iCloud.")
        case .access(let reason):
            return Status(title: "“\(name)” cannot be read", sign: .warns, words: "The reason: \(reason.text). New items in it go to iCloud until iFence can read it.")
        case .noRules:
            let isKnown = model.approvedRules[folder.path + "/" + RuleFile.name]?.isEmpty == false
            return Status(title: "The list of “\(name)” is gone", sign: .warns,
                          words: "So new items go to iCloud." + (scan == nil ? "" : isKnown ? " Below is what was on it." : " Below is a new one with the usual things."))
        case nil: break
        }
        let changed = folder.review.first { model.approvedRules[$0.path] != $0.ruleTexts }
        if let file = changed ?? folder.review.first {
            let isOwn = file.folder == folder.path, list = isOwn ? "The list of “\(name)”" : "A list in “\(name)”"
            // One further down stops only what lies around it.
            let place = isOwn ? "" : "It is the one in “\(relativePath(file.folder, in: folder.path))”. ", new = isOwn ? "new items go to iCloud." : "new items in there go to iCloud."
            if case .unreadable(let reason) = file.state { return Self.unreadable(list, place, reason, new) }
            if let gone = gone.first {
                return Status(title: "The list in “\(shortened(gone.name))” is gone", sign: .warns, words: "It had exceptions, which kept something in iCloud. Until you decide, new items go to iCloud.")
            }
            if changed == nil {
                return Status(title: "Please check \(isOwn ? "the list of" : "a list in") “\(name)” again", sign: .warns,
                              words: place + (seen == nil ? "" : "It says the same as before. Only its file has changed, so iFence asks once more. ") + "Until you decide, " + new)
            }
            return Status(title: list + " was changed", sign: .warns, words: place + "That happened in another app or on another Mac. iFence waits for you. Until you decide, " + new)
        }
        if let one = folder.renamed.first {
            return folder.renamed.count == 1
                ? Status(title: "iCloud has renamed “\(shortened(shortName(one.formerPath)))”", sign: .warns, words: "Its files are now in “\(folderName(one.path))”, where your tools do not look for them. See below.")
                : Status(title: "iCloud has renamed \(folder.renamed.count) folders", sign: .warns, words: "Their files are now in folders with a number at the end, where your tools do not look for them. See below.")
        }
        if !folder.isKnown { return Status(title: name, words: "Looking through it…") }
        let items = folder.items, number = items.isEmpty ? "" : Self.total(items), are = items.count == 1 ? ", is" : ", are"
        if model.isPaused {
            return Status(title: name, sign: .paused, number: number, words: (items.isEmpty ? "" : are + " kept out of iCloud. ") + "iFence is paused. New items go to iCloud until you resume it.")
        }
        return items.isEmpty ? Status(title: name, sign: .good, words: scan?.hasUsableRules == false ? "Nothing is on the list, so everything in here goes to iCloud." : stuck.isEmpty ? "Nothing has to stay out of iCloud yet. When something on this list turns up, iFence keeps it out." : Self.stuck)
            : Status(title: name, sign: .good, number: number, words: are + " kept out of iCloud." + (!stuck.isEmpty ? " Not everything can leave yet, see below." : keepsNewOnesOut ? " New ones stay out too." : ""))
    }

    private static let stuck = "Nothing can leave iCloud yet, see below. iFence keeps it out as soon as it can."

    /// For a folder that was not moved, but only has another name now.
    var newName: String? {
        guard let folder, let place = watched?.newPlace, (place as NSString).deletingLastPathComponent == (folder as NSString).deletingLastPathComponent else { return nil }
        return shortened(folderName(place))
    }

    /// Only the user may download it.
    private static func unreadable(_ list: String, _ place: String, _ reason: Reason, _ new: String) -> Status {
        Status(title: list + " cannot be read", sign: .warns, words: place + "The reason: \(reason.text). Until it can be read, " + new
            + (reason == .notDownloaded ? " Press Command-Shift-Period in Finder to see the file .icloudignore, then Control-click it and choose Download Now." : ""))
    }

    /// The same for a folder that is not added yet.
    private var offer: Status {
        guard let scan else {
            let about = failure != nil ? "cannot be read" : isOutside ? "is not in iCloud" : isTop ? "has to stay in iCloud" : whole == nil ? "cannot be added" : "cannot leave iCloud now"
            let name = whole.map { shortened(folderName($0)) } ?? name
            return message.map { Status(title: name.isEmpty ? "Add Folder" : "“\(name)” \(about)", sign: isOutside ? .good : .warns, words: $0) }
                ?? Status(title: name.isEmpty ? "Looking…" : "Looking " + (whole.map { "at “\(shortened(folderName($0)))”" } ?? "through “\(name)”") + "…", words: "Nothing changes while iFence looks.")
        }
        if let file = scan.original, case .unreadable(let reason) = file.state { return Self.unreadable("The list of “\(name)”", "", reason, "new items go to iCloud.") }
        let items = scan.matched, ready = RuleSet.allCases.flatMap(\.rules), chosen = chosen
        if foundNothing { return Status(title: "Nothing in “\(name)” has to leave iCloud", words: "iFence looked for \(Entry.names(ready.dropLast())) and \(Entry.names(ready.suffix(1))). What would you like to do?") }
        if !items.isEmpty {
            let isMade = items.allSatisfy(\.isMade), own = scan.root + "/" + RuleFile.name
            let isThere = items.allSatisfy { $0.rule?.file != own || scan.original?.ruleTexts.contains($0.rule?.text ?? "") == true }
            let rest = !stuck.isEmpty ? "Not everything can leave yet, see below." : isAboutAll ? leavesSomething ? "Not everything can leave, see below." : "Only the empty folder stays in iCloud." : isMade ? "Your own files keep syncing." : "Everything else keeps syncing."
            if isAboutAll { return Status(title: question(aboutAllOf: name), number: Self.total(items), words: ". " + rest) }
            if items.count == 1, chosen.count < 2, whole == nil || chosen.contains(where: { $0.entry.items.contains { $0.path == items[0].path } }) {
                let about = isMade ? "It was made by a tool, which can make it again. " : isThere ? "It is on the list that this folder already has. " : ""
                return Status(title: "Keep “\(shortened(items[0].name))” out of iCloud?", number: sizeText(items.size), words: ", in “\(name)”. " + about + rest)
            }
            let about = isMade ? " were made by tools, which can make them again. " : isThere ? " are on the list that this folder already has. " : ". "
            return Status(title: "Keep these out of iCloud?", number: Self.total(items), words: ", in “\(name)”" + about + rest)
        }
        if let row = chosen.first {
            return Status(title: isAboutAll ? question(aboutAllOf: name) : chosen.count == 1 ? "Keep “\(shortened(row.entry.title))” out of iCloud?" : "Keep these out of iCloud?",
                          words: stuck.count > 1 ? Self.stuck : stuck.isEmpty ? !leavesSomething ? "There is nothing in it yet. When something turns up, iFence keeps it out."
                              : isAboutAll ? "What is in it cannot leave iCloud, see below. When something else turns up, iFence keeps it out." : "It cannot leave iCloud, see below." : "It cannot leave yet, see below. iFence keeps it out as soon as it can.")
        }
        if !above.isEmpty { return Status(title: "Add “\(name)”?", number: Self.total(above), words: ", \(above.count == 1 ? "is" : "are") on a list further up, see below.") }
        if !stuck.isEmpty { return Status(title: "Add “\(name)”?", words: Self.stuck) }
        return Status(title: "Add “\(name)”?", words: canConfirm || scan.hasUsableRules ? "Nothing in here has to leave iCloud now. When something on this list turns up, iFence keeps it out."
            : "Tick what should stay out of iCloud.")
    }

    private func question(aboutAllOf name: String) -> String { "Keep everything in “\(name)” out of iCloud?" }

    /// An item of this folder. Most share their own name, so the folder around them has to help.
    private func short(_ item: Item) -> String { shortened((item.name as NSString).pathComponents.suffix(2).joined(separator: "/")) }

    /// Below the question: what the user may not expect.
    var notes: [String] {
        let offered = offered, out = outAlready, isOne = offered.count == 1
        var notes: [String] = []
        if isDropped { notes.append("iFence looks after “\(name)” already. This would take all of \(isOne ? "“\((offered[0].path as NSString).lastPathComponent)”" : "these") out of iCloud.") }
        if !out.isEmpty { notes.append("\(Self.total(out)), \(out.count == 1 ? "is" : "are") out of iCloud already in there. This takes the rest out too, also your own files.") }
        return notes
    }

    /// The other answer, beside the one for all that was chosen.
    var alternative: (title: String, words: String)? {
        let made = made, kinds = RuleSet.allCases.flatMap(\.rules).filter { rule in made.contains { ($0.path as NSString).lastPathComponent + "/" == rule } }
        guard !made.isEmpty else { return nil }
        return ("Only what tools have made should stay out",
                "\(Entry.names(kinds)): \(sizeText(made.size)). Your own files keep syncing." + (isAboutAll ? "" : " iFence then looks for the same in all of “\(name)”."))
    }

    /// Above the button that answers it.
    var question: String {
        let back = returns.map(\.item), offered = offered
        if let item = back.first, offered.isEmpty { return back.count == 1 ? "Put “\(short(item))” back in iCloud?" : "Put these back in iCloud?" }
        if !back.isEmpty { return "Do both?" }
        if isAboutAll { return question(aboutAllOf: name) }
        if let item = offered.first { return offered.count == 1 ? "Keep “\(short(item))” out of iCloud?" : "Keep these out of iCloud?" }
        let rows = decisive, ready = RuleSet.allCases.flatMap(\.rules)
        let all = rows.flatMap { row in row.entry.rules.allSatisfy(ready.contains) ? row.entry.rules.map { Entry.names([$0]) } : [row.entry.title] }
        let names = all.enumerated().filter { !all.prefix($0).contains($1) }.map { "“\($1)”" }.joined(separator: " and ")   // a line can come together with its exception
        return rows.first?.keepsOut == true ? "Keep \(names) out of iCloud?" : rows.first?.isOn == true ? "Keep \(names) in iCloud?" : "Take \(names) off the list?"
    }

    /// What the button does, beside it. The first line is the one that counts.
    var consequence: [String] {
        guard let scan, scan.original?.isReadable != false, !foundNothing else { return [] }
        let out = isAsking ? leaving : leaving + above, back = returns.map(\.item), them = out.count == 1 ? "it" : "them"
        var first: [String] = [], more: [String] = []
        if !out.isEmpty {
            // No tool can make the rest again.
            let isShared = inside.contains { path, inside in inside.isShared && out.contains { $0.path == path || overlap($0.path, path) } }
            first.append("Files stay on this Mac but disappear from iCloud and your other devices." + (out.allSatisfy(\.isMade) ? "" : " This Mac then has the only copy.")
                + (isShared ? " The people you share \(them) with lose \(them) too." : ""))
            if isAboutAll {
                more.append((!leavesSomething && isAsking ? "Only the empty folder stays in iCloud. Do not delete it" : "Do not delete the folder itself") + " on another device: what is in it on this Mac could go with it.")
            }
            more.append(isShared ? "You can put \(them) back at any time, but may have to share \(them) again." : "People you share the folder with lose \(them) too. You can put \(them) back at any time.")
        }
        if let item = back.first {
            first.append(back.count == 1 ? "iCloud uploads “\(short(item))” again, and your other devices get it."
                : "iCloud uploads \(back.count) items again, \(sizeText(back.size)), and your other devices get them.")
            let whole = returns.filter { $0.lines.contains { $0.hasSuffix("/**") } && !RuleSet.isMade($0.item.path) }
            if let one = whole.first?.item {
                more.append("Everything in \(whole.count == 1 ? "“\(short(one))”" : "them") goes along, also node_modules and the like. iFence keeps nothing out in there from then on.")
            } else if back.contains(where: { $0.isFolder && !$0.isMade }), rules.contains(where: { !Self.isAboutAll($0) && Self.isAboutMany([$0]) }) {
                more.append(model.isPaused ? Self.paused : "What another line on the list keeps out stays out, in there too, as long as iFence is open.")
            }
        }
        if isAsking {
            let rows = decisive, lines = rows.flatMap(\.entry.rules), isWanted = rows.first?.keepsOut == true, stuck = newlySkipped
            let isCertain = lines.allSatisfy { [.at, .everythingIn].contains(RuleMeaning($0)?.kind) }
            if first.isEmpty, isWanted, let left = stuck.first {
                first.append("“\(shortName(left.path))”" + (stuck.count > 1 ? " and \(stuck.count - 1) more" : "") + " cannot leave iCloud yet: \(left.reason.text)."
                    + (left.reason == .notDownloaded ? " Choose Download Now in Finder, and iFence keeps \(stuck.count > 1 ? "them" : "it") out then." : ""))
            } else if first.isEmpty, !isWanted, rows.first?.isOn == true {
                let places = Set(lines.compactMap { RuleMeaning($0)?.name }), isThere = isCertain && places.isSubset(of: scan.excepted.map(\.name))
                first.append("Nothing changes in iCloud now" + (scan.isOutAlready(lines) ? ". What is out already stays out until you take its tick away."
                    : isThere ? ", and \(rows.count == 1 ? "it stays" : "they stay") there." : ". New ones stay there."))
            } else if first.isEmpty {
                // Another list can keep some of it out. And what loses its exception, which was made on another Mac, can still be out on this one.
                let isThere = rows.contains { !$0.entry.items.isEmpty } || scan.isOutAlready(lines), next = isThere ? isCertain ? "it is made again" : "another one turns up" : "it turns up"
                first.append(!isWanted ? "Nothing goes back to iCloud now. New ones go to iCloud, unless another line keeps them out."
                    : (scan.hasNothing(for: lines) ? "There is nothing like this here yet." : "Nothing leaves iCloud now.")
                        + (model.isPaused ? " " + Self.paused : " When \(next), it stays on this Mac only, as long as iFence is open."))
            } else if let later = later(tickedRules) {
                more.append(later)
            } else if !back.isEmpty, Self.isAboutMany(changed.filter { !$0.isOn }.flatMap(\.entry.rules)) {
                more.append("New ones go to iCloud too.")
            }
            if !offered.isEmpty, let left = stuck.first {
                more.append(stuck.count == 1 ? "“\(shortName(left.path))” cannot leave yet: \(left.reason.text)." : "\(stuck.count) more cannot leave yet. They are on the list, below “Still in iCloud”.")
            }
            return [first.joined(separator: " ")] + more
        }
        if first.isEmpty { first.append("Nothing leaves iCloud now.") }
        if scan.hasUsableRules, scan.readsAllRules, let later = later(allRules) { more.append(later) }
        // The button of a new folder says yes to them as well, and they stand at the end of the page.
        let further = isReview ? [] : lists.filter { !$0.ruleTexts.isEmpty }.map { relativePath($0.folder, in: scan.root) }
        if let one = further.first {
            more.append(further.count == 1 ? "The list in “\(one)” counts as well, see above." : "The lists in “\(one)” and \(count(further.count - 1, "other folder")) count as well, see above.")
        }
        return [first.joined(separator: " ")] + more
    }

    /// What these lines do from now on. Only the mark on a folder does it without iFence, for all that lies in there.
    private func later(_ rules: [String]) -> String? {
        let lines = rules.filter { !$0.isException }, it = lines.count == 1 ? "it" : "them", open = ", as long as iFence is open."
        if lines.isEmpty { return nil }
        if Self.isAboutMany(lines) || Self.isMadeAgain(lines) || Self.isAboutFiles(lines) {
            if model.isPaused { return Self.paused }
            if lines.contains(where: Self.isAboutAll) { return "What is put into it later, on any device, leaves iCloud too" + open + " It can be in iCloud for a moment." }
            return (Self.isAboutMany(lines) ? "New ones stay" : Self.isMadeAgain(lines) ? "When a tool makes \(it) again, \(lines.count == 1 ? "it stays" : "they stay")" : "When an app saves \(it) anew, \(lines.count == 1 ? "it stays" : "they stay")") + " out too" + open
        }
        // What could not leave has no mark yet.
        return !(isAsking ? newlySkipped : stuck).isEmpty ? nil : "What you put into \(it) later stays out too. If \(lines.count == 1 ? "it is" : "they are") deleted and made again, the new \(lines.count == 1 ? "one stays" : "ones stay") out only while iFence is open."
    }

    /// What the changed ticks match as well, but cannot take out of iCloud.
    private var newlySkipped: [Skipped] {
        let known = Set((watched?.skipped ?? []).map(\.path))
        return scan?.skipped.filter { !known.contains($0.path) && $0.reason != .ignoredByOther } ?? []
    }

    static let paused = "iFence is paused. New ones go to iCloud until you resume it."

    /// See `unseen`.
    var unseenWords: String? {
        whole != nil && !hasLists ? nil : unseen.first.map { unseen.count == 1 ? "iFence has not looked into “\(shortened($0.name))”, which is only in iCloud. It does as soon as it is on this Mac."
            : "iFence has not looked into \(unseen.count) folders that are only in iCloud. It does as soon as they are on this Mac." }
    }

    /// What stands below the title of a line.
    func words(for row: Row) -> String {
        if row.isIdle { return "another line on the list wins over it" }
        guard row.entry.isException else { return row.entry.words }
        guard row.isOn else { return "no exception any more" }
        let meaning = row.entry.rules.last.flatMap(RuleMeaning.init), place = meaning?.name
        // Whoever puts something back on another Mac has not done it on this one.
        if unlisted.contains(where: { $0.name == place }) { return "on this Mac still out of iCloud, see below" }
        let number = meaning?.kind == .named ? unlisted.filter { ($0.name as NSString).lastPathComponent == place }.count : 0
        if number > 0 { return "\(number) of them \(number == 1 ? "is" : "are") still out of iCloud, see below" }
        let below = Set(lists.map(\.path)), isOut = scan.map { ($0.matched + $0.fenced).contains { $0.name == place && $0.rule.map { below.contains($0.file) } == true } } == true
            && !returns.contains { $0.item.name == place }
        return isOut ? "a list further down wins over it" : row.entry.words
    }

    /// Where an item lies, and why its tick cannot be changed here.
    func help(for item: Item) -> String {
        let list = canSet(item) ? nil : lists.last { list in
            item.rule?.file == list.path || RuleChanges.exceptions(for: item, in: list.folder)?.last.map(list.ruleTexts.contains) == true
        }
        return shownPath(item.path) + (list.map { "\nThe list in “\(relativePath($0.folder, in: folder ?? ""))” decides about it." } ?? "")
    }

    /// How it is done, for whoever wants to know: in words, and as it is written on the disk.
    var addition: (words: String, lines: String)? {
        func file(_ lines: [String], in list: String = RuleFile.name) -> String { "In the file \(list):\n" + lines.map(RuleFile.visible).joined(separator: "\n") }
        let written = Dictionary(grouping: returns.filter { !$0.lines.isEmpty }) { relativePath($0.file ?? "", in: folder ?? "") }, files = written.keys.sorted()
        if !files.isEmpty {
            let isOne = written.values.joined().count == 1, names = files.map { $0 == RuleFile.name ? name : ($0 as NSString).deletingLastPathComponent }
            let lists = names.count == 1 ? "the list in “\(names[0])”" : names.count == 2 ? "the lists in “\(names[0])” and “\(names[1])”" : "\(names.count) lists"
            return ("So that \(isOne ? "it stays there, iFence adds an exception" : "they stay there, iFence adds exceptions") to \(lists).",
                    files.map { file(written[$0]!.flatMap(\.lines), in: $0) }.joined(separator: "\n\n"))
        }
        guard let scan, scan.original?.isReadable != false, !isReview || lacksList else { return nil }
        let isSaved = Set(rules) != Set(scan.original?.ruleTexts ?? []) || scan.ruleFiles.contains(where: \.isDraft)
        return ("Nothing is moved or renamed." + (isSaved ? " iFence saves the list in “\(name)”." : ""),
                "What stays out gets a mark that macOS knows: com.apple.fileprovider.ignore#P" + (isSaved ? "\n" + file(rules) : ""))
    }

    /// How much there is of a line, at its end. What is still to come stands below a heading that says so.
    func amount(of row: Row) -> String {
        let items = row.entry.items
        if !items.isEmpty { return sizeText((row.isOn ? items.filter(isOn) : items).size) }
        let number = row.entry.rules.compactMap { found?[$0] }.reduce(0, +)
        return number > 0 ? "\(number) here" : ""
    }

    /// The headline after the button: what has left iCloud, or else what could not.
    var outcome: String {
        let done = done ?? [], stuck = stuck
        if !failures.isEmpty { return count(failures.count, "item") + " could not be changed" }
        if let item = done.first { return done.count == 1 ? "“\(short(item))”, \(sizeText(item.size)), is out of iCloud" : Self.total(done) + ", are out of iCloud" }
        if let left = stuck.first { return stuck.count == 1 ? "“\(shortened(left.name))” is still in iCloud" : "\(stuck.count) items are still in iCloud" }
        return "“\(name)” is added"
    }

    /// Where it is now. People have deleted what they took for the copy in iCloud.
    var whereabouts: String {
        let done = done ?? [], isOne = done.count == 1, away = " On iCloud.com and\nyour other devices \(isOne ? "it disappears" : "they disappear") after a while."
        if done.isEmpty { return stuckWords ?? summary }
        return (done.allSatisfy(\.isMade) ? "\(isOne ? "It is" : "They are") still on this Mac, in the same place." : "Finder still shows \(isOne ? "it" : "them") in “\(name)”, and that is the only copy now.") + away
    }

    /// What is on the list, but has not left.
    var stuckWords: String? {
        let stuck = isAboutAll ? leftAlone.filter { ![.link, .ignoredByOther].contains($0.reason) } : stuck, isOne = stuck.count == 1
        guard let left = stuck.first else { return nil }
        let subject = done?.isEmpty == true ? isOne ? "It is" : "They are" : isOne ? "“\(shortened(left.name))” is still in iCloud. It is" : "\(stuck.count) more are still in iCloud. They are"
        return stuck.allSatisfy { $0.reason == .notDownloaded }
            ? "\(subject) not completely on this Mac. Choose Download Now in Finder, and iFence takes \(isOne ? "it" : "them") out then, as long as it is open."
            : "\(subject) left alone for now: \(left.reason.text). iFence tries again when something changes."
    }

    /// `5 items, 1.45 GB`
    static func total(_ items: [Item]) -> String { count(items.count, "item") + ", " + sizeText(items.size) }
}
