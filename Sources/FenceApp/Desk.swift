import Combine
import FenceCore
import Foundation

/// What the window is showing: a page for each watched folder, and for each one that is about to be added. It ends with the window.
@MainActor final class Desk: ObservableObject {
    /// Keeps its page until the user has read what was done.
    private struct Draft {
        let path: String
        let plan: Plan
        /// Where it was before it was moved.
        let former: String?
    }

    /// What somebody means with a folder or a file that arrives here.
    enum Wish {
        /// iFence should look after it.
        case add
        /// All of it should stay out of iCloud, as the entry in Finder says.
        case keepOut
        /// Dragged onto the window. Whoever does that with something in a watched folder may want either.
        case unknown
    }

    @Published private var selected: String?
    /// The watched folder that the user came from.
    private var last: String?
    @Published private var drafts: [Draft] = []
    /// They stay, so that no tick is lost while the user looks at another folder.
    private var pages: [String: Plan] = [:]
    private let model: Model
    private var changes: AnyCancellable?
    /// How many times `open` is at work.
    private var openings = 0

    init(model: Model) {
        self.model = model
        changes = model.$folders.sink { [weak self] folders in
            guard let self else { return }
            pages = pages.filter { page in folders.contains { $0.path == page.key } }
            objectWillChange.send()
        }
    }

    /// The watched folders, and then the new ones.
    var paths: [String] {
        let watched = model.folders.map(\.path)
        return watched + drafts.map(\.path).filter { !watched.contains($0) }
    }

    /// nil only without any folder.
    var selection: String? {
        get { selected.flatMap { paths.contains($0) ? $0 : nil } ?? paths.first }
        set { (last, selected) = (selection.flatMap { isNew($0) ? nil : $0 } ?? last, newValue) }
    }

    /// Not added yet, or a moment ago.
    func isNew(_ path: String) -> Bool { drafts.contains { $0.path == path } }

    /// The next one that waits for its button, or for an answer.
    var waiting: String? { drafts.first { $0.plan.done == nil }?.path ?? paths.first { pages[$0]?.isAsking == true } }

    func page(of path: String) -> Plan {
        if let page = drafts.first(where: { $0.path == path })?.plan ?? pages[path] { return page }
        let page = Plan(model: model, reviewing: path)
        pages[path] = page
        return page
    }

    private func isWatched(_ path: String) -> Bool { model.folders.contains { $0.path == path && $0.problem != .gone } }

    /// The page of a folder, as soon as it can take something new. What it says about the last click is on its list as well.
    private func ready(_ path: String) async -> Plan {
        let last = page(of: path)
        for await isApplying in last.$isApplying.values where !isApplying { break }
        if !isWatched(path) { return last }   // it still waits for its button
        if isNew(path) { drafts.removeAll { $0.path == path } } else if last.done != nil { await last.goOn() }
        let page = page(of: path)
        if page.seen == nil { await page.look() }
        return page
    }

    /// A notification or the menu leads there. Both are about how things are now, and not about what was done before.
    func show(_ path: String) async {
        selection = path
        if paths.contains(path), page(of: path).done != nil { _ = await ready(path) }
    }

    /// Nothing happens to these yet.
    func open(_ chosen: [String], insteadOf former: String? = nil, as wish: Wish = .add) async {
        openings += 1
        defer { openings -= 1 }
        var first: String?, wanted: [String: [String]] = [:]   // what should stay out of iCloud: all that lies in one folder is one question
        func show(_ folder: String) { if first == nil { (first, selection) = (folder, folder) } }   // at once: it says that it is looking
        var all = (try? await offMain { chosen.map { realPath($0) ?? $0 } }) ?? chosen
        if wish != .add { all = all.map(Self.made(around:)) }
        if wish == .keepOut {
            // Where Finder shows below a folder what lies in it, somebody can have selected both. And of two folders around them, the outer one can take both.
            all = all.filter { one in !all.contains { lies(one, in: $0) } }.sorted { ($0 as NSString).pathComponents.count < ($1 as NSString).pathComponents.count }
        }
        for path in all.enumerated().filter({ !all.prefix($0).contains($1) }).map(\.1) {
            // What is being added right now decides where this belongs.
            for plan in drafts.map(\.plan) { for await isApplying in plan.$isApplying.values where !isApplying { break } }
            if let folder = model.folders.first(where: { $0.problem != .gone && ($0.path == path || lies(path, in: $0.path)) })?.path {
                show(folder)
                let page = await ready(folder)
                if wish == .keepOut || wish == .unknown && path != folder { wanted[folder, default: []].append(path) } else { page.refer(to: path) }
                if let former, let place = model.folders.first(where: { $0.path == former })?.newPlace, lies(place, in: folder) {
                    model.stopWatching(former)   // it lies in there now
                }
            } else {
                let (folder, whole) = await folder(for: path, as: wish)
                show(folder)
                // One question about it is enough, also when the last one was about something in it, and what was refused before may be possible now.
                drafts.removeAll { $0.path == folder ? $0.plan.isRefused || wish != .keepOut && $0.plan.whole == folder && $0.plan.done == nil : wish == .keepOut && $0.plan.done == nil && !$0.plan.isApplying && ($0.path == path || lies($0.path, in: path)) }
                let isKnown = isNew(folder)
                // On a page that is about the folder, the usual things have their ticks, and this is one of them.
                let isUsual = wish != .keepOut && RuleSet.isMade(path)
                if let whole, isKnown || isUsual { wanted[folder, default: []].append(whole) }
                if isKnown {
                    if whole == nil { page(of: folder).takeAsUsual() }
                    continue
                }
                let plan = Plan(model: model)
                drafts.append(Draft(path: folder, plan: plan, former: former))
                await plan.choose(folder, whole: isUsual ? nil : whole)
                let canHaveList = (try? await offMain { !isFile(path) }) == true && !RuleSet.isMade(path)
                guard drafts.contains(where: { $0.plan === plan }) else { continue }   // the user has closed it while it was looking
                // A list that is there already can take along what nobody has clicked on, or cannot be read. On its own page, only this one leaves.
                // But when more was chosen for this one meanwhile, or is on its way, both are one question.
                if wish == .keepOut, folder != path, canHaveList, openings == 1, plan.isAboutOne, plan.takesMore {
                    let own = Plan(model: model), isShown = selection == folder
                    drafts.removeAll { $0.plan === plan }
                    drafts.append(Draft(path: path, plan: own, former: nil))
                    if first == folder { first = path }
                    if isShown { selection = path }
                    await own.choose(path, whole: path)
                }
                guard let former else { continue }
                if await isAsBefore(plan, former) { await confirm(plan) }
                if plan.done?.isEmpty == true, plan.failures.isEmpty {
                    close(folder)
                    page(of: folder).welcomeBack()
                } else if plan.done == nil, isWatched(folder) {
                    close(folder)   // iFence has seen in the meantime that it is there again
                }
            }
        }
        for (folder, paths) in wanted {
            let page = await ready(folder), isDropped = wish == .unknown
            if page.isReview, !page.isCalm { page.postpone(paths) } else if paths.contains(folder) { if await model.isTop(folder) { page.refuseAll() } else { page.keepAllOut() } } else if !page.keepOut(paths, isDropped: isDropped) {
                let odd = paths.filter { !page.keepOut([$0], isDropped: isDropped) }   // the others all the same
                await page.catchUp()
                odd.forEach { page.keepOut([$0]) }   // says why not, which the look for the others has taken away
            }
        }
    }

    /// Dragged onto the window. Returns whether there is something to do with it.
    func drop(_ urls: [URL]) -> Bool {
        let paths = urls.filter(\.isFileURL).map(\.path)
        if !paths.isEmpty { Task { await open(paths, as: .unknown) } }
        return !paths.isEmpty
    }

    /// The page that something belongs on, and what should stay out as a whole. A folder that is added keeps syncing itself. So a file, what a
    /// tool has made, or all of a folder belongs on the page of the folder around it. Where that cannot be added, all that lies in it can stay out.
    private func folder(for path: String, as wish: Wish) async -> (path: String, whole: String?) {
        let isFile = (try? await offMain { isFile(path) }) == true, isOne = isFile || RuleSet.isMade(path)
        guard isOne || wish == .keepOut else { return (path, nil) }
        let isOutside = await model.isOutside(path), isTop = await model.isTop(path)
        if !isOutside, isOne || !isTop {
            // Pages that wait for their button count as well, or one of the two folders could not be added after the other.
            let waiting = drafts.filter { $0.plan.done == nil && !$0.plan.isRefused }.map(\.path)
            if let folder = waiting.first(where: { lies(path, in: $0) }) { return (folder, path) }
            // No line can be written for some names.
            if let around = await model.place(around: path), around.isFree, isOne || waiting.allSatisfy({ overlap($0, path) || !overlap($0, around.path) }),
               isOne || RuleChanges.rule(for: path, in: around.path) != nil { return (around.path, path) }
        }
        return (path, isOne && wish != .keepOut ? nil : path)
    }

    /// What a tool has made is one thing, so whoever chooses something in it means all of it.
    private static func made(around path: String) -> String {
        let names = (path as NSString).pathComponents
        return names.indices.dropLast().first { RuleSet.isMade(names[$0]) }.map { NSString.path(withComponents: Array(names[...$0])) } ?? path
    }

    /// Whether nothing is left to ask about a folder that was moved: it is that one, with all the lists that the user has said yes to,
    /// and nothing would leave iCloud now.
    private func isAsBefore(_ plan: Plan, _ former: String) async -> Bool {
        guard let scan = plan.scan, plan.canConfirm, !plan.lacksList, scan.matched.isEmpty, plan.above.isEmpty, model.isSame(scan.root, as: former) else { return false }
        let known = Dictionary(uniqueKeysWithValues: model.approvedRules.filter { overlap(former, $0.key) }.map { (scan.root + $0.key.dropFirst(former.count), $0.value) })
        // A list that has kept something in iCloud has to be there still. One of them may lie in something that is out.
        let areThere = try? await offMain { known.allSatisfy { file, rules in !rules.contains(where: \.isException) || fileNumber(of: file) != nil } }
        return areThere == true && scan.ruleFiles.allSatisfy { known[$0.path] == $0.ruleTexts }
    }

    /// The user has chosen the wrong one.
    func replace(_ path: String, with chosen: [String]) async {
        let former = drafts.first { $0.path == path }?.former
        close(path)
        await open(chosen, insteadOf: former)
    }

    /// The button of a page.
    func confirm(_ plan: Plan) async {
        guard await plan.confirm(), let former = drafts.first(where: { $0.plan === plan })?.former, former != plan.folder else { return }
        model.stopWatching(former)
    }

    /// Takes back what somebody else has done to the list. What follows from it for iCloud, the page asks first.
    func undo(_ plan: Plan) async { if await plan.undoNews() { _ = await plan.confirm(isUndo: true) } }

    /// The user does not want to add it after all, or has read what was done.
    func close(_ path: String) {
        drafts.removeAll { $0.path == path }
        if !paths.contains(path) { selection = drafts.first?.path ?? last }
    }
}

private func lies(_ path: String, in folder: String) -> Bool { overlap(path, folder) && folder.utf8.count < path.utf8.count }
