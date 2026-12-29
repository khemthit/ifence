import AppKit
import FenceCore
import Testing
@testable import FenceApp

/// Settings in memory, in the form that macOS would write. The real ones live in another program: on a busy Mac, what was just set can still read as before.
final class Settings: UserDefaults {
    private var kept: [String: Data] = [:]
    override func object(forKey name: String) -> Any? { kept[name].map { try! PropertyListSerialization.propertyList(from: $0, format: nil) } }
    override func set(_ value: Any?, forKey name: String) {
        kept[name] = value.map { try! PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
    }
}

/// The app without its windows, on a temporary folder. Settings, iCloud check and notifications are stand-ins.
@MainActor final class World {
    let temp = TempFolder()
    var notices: [Notice] = []
    var defaults: UserDefaults = Settings()
    private(set) var model: Model!
    /// Only after `launch`: the notifications of macOS that it listens to reach every one of them, in all tests.
    private(set) var app: AppDelegate!

    init() { makeModel() }

    private func makeModel() {
        model = Model(defaults: defaults, isInICloud: { !$0.hasSuffix("/Outside") },
                      notify: { [weak self] in self?.notices.append($0) })
    }

    /// Stands for quitting and opening again: nothing but the settings and the disk is left. No window comes to the screen.
    func launch(byUser: Bool = false, with folders: [String] = []) {
        makeModel()
        app = AppDelegate(model: model)
        app.windows.bringToFront = { _ in }
        app.isStartedAtLogin = { !byUser }
        if !folders.isEmpty { app.application(.shared, open: folders.map { URL(fileURLWithPath: temp[$0], isDirectory: true) }) }
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    }

    func folder(_ name: String) -> Model.Folder? { model.folders.first { $0.path == temp[name] } }

    /// Goes through the add folder screen with an existing rule file.
    func add(_ name: String, rules: String = "node_modules/\n") async throws {
        temp.file(name + "/.icloudignore", rules)
        let plan = Plan(model: model)
        await plan.choose(temp[name])
        try #require(await plan.confirm())
    }
}

extension Plan {
    /// The titles of the lines that have a tick.
    var ticked: [String] { rows.filter(\.isOn).map(\.entry.title) }

    /// A click on the tick of the line with this title.
    func click(_ title: String) throws {
        let row = try #require((rows + exceptions).first { $0.entry.title == title }, "\(title) is not in \(rows.map(\.entry.title))")
        set(row, isOn: !row.isOn)
    }
}

extension TempFolder {
    /// Takes a while to look at: many rules for many folders.
    func slowFolder(_ name: String) {
        file(name + "/.icloudignore", (0..<300).map { "*x\($0)*y/\n" }.joined())
        for number in 0..<60 { folder("\(name)/\(number)") }
    }
}

/// For something that is only there for a moment. It can also have passed, so this does not go on for ever.
@MainActor func glimpse(_ isThere: () -> Bool) async -> Bool {
    let end = Date() + 20
    while Date() < end {
        if isThere() { return true }
        await Task.yield()
    }
    return false
}

/// Counts its own looks and not the time: hundreds of tests share the main thread, and whoever has to wait there gets more of it.
@MainActor func wait(_ seconds: Double = 30, until isDone: () -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 50) {
        if isDone() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return isDone()
}

/// Keeps what a watch reports to.
private final class Opened: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: (@Sendable (FolderWatch.Event) -> Void)?
    var handler: (@Sendable (FolderWatch.Event) -> Void)? {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }
}

@MainActor @Suite struct ModelTests {
    let world = World()
    private var temp: TempFolder { world.temp }
    private var model: Model { world.model }

    // MARK: add folder

    @Test func confirmingWritesTheRulesFencesAndWatches() async throws {
        temp.folder("Projects/app/node_modules"); temp.folder("Projects/app/.venv")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        try plan.click("Python packages and caches")
        await plan.look()
        #expect(await plan.confirm())
        #expect(temp.isFenced("Projects/app/node_modules") && temp.isUntouched("Projects/app/.venv"))
        let text = try String(contentsOfFile: temp["Projects/.icloudignore"], encoding: .utf8)
        #expect(text.contains("node_modules/\n.next/\n") && !text.contains(".venv"))
        #expect(model.folders.map(\.path) == [temp["Projects"]])
        temp.folder("Projects/later/node_modules")
        try #require(await wait(5) { temp.isFenced("Projects/later/node_modules") })
        try #require(await wait { model.itemCount == 2 })
        #expect(world.notices.isEmpty)   // never for a successful fence
    }

    @Test func usesAnExistingRuleFileAsItIs() async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.folder("Projects/dist"); temp.folder("Projects/node_modules")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        #expect(!plan.lacksList && plan.scan?.matched.map(\.name) == ["dist"])
        #expect(await plan.confirm())
        #expect(try String(contentsOfFile: temp["Projects/.icloudignore"], encoding: .utf8) == "dist/\n")
        #expect(temp.isFenced("Projects/dist") && temp.isUntouched("Projects/node_modules"))
    }

    /// What the look under way finds is old by then.
    @Test func looksAgainWhenSomethingHappenedMeanwhile() async throws {
        temp.slowFolder("Projects")
        world.defaults.set([temp["Projects"]], forKey: "folders"); world.defaults.set(true, forKey: "paused")   // no watch that would tell
        world.launch()
        for number in 0..<100 {
            temp.fence("Projects/new\(number)", at: "2026-01-01T00:00:00Z")
            model.refresh()
            try await Task.sleep(nanoseconds: 3_000_000)
        }
        try #require(await wait { model.itemCount == 100 })
    }

    @Test func pressingTheButtonTwiceDoesItOnce() async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.folder("Projects/dist")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        let first = Task { await plan.confirm() }, second = Task { await plan.confirm() }
        #expect(await !second.value)   // and the first one goes on
        #expect(await first.value)
    }

    /// The window looks again by itself whenever something changes, which can be just before the click or just after it.
    @Test(arguments: [true, false]) func aClickCountsWhileTheWindowLooksAgain(isBefore: Bool) async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.folder("Projects/dist")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        var isDone = false
        let look = { await plan.follow() }, click = { isDone = await plan.confirm() }
        let first = Task { isBefore ? await look() : await click() }, second = Task { isBefore ? await click() : await look() }
        await first.value; await second.value
        #expect(isDone)
        #expect(temp.isFenced("Projects/dist") && plan.message == nil && !plan.isBusy)
    }

    @Test func rejectsFoldersThatCannotBeWatched() async throws {
        temp.folder("Outside"); temp.folder("Projects/sub"); temp.folder("Fenced/sub")
        #expect(await model.rejection(of: temp["Outside"])?.contains("not in iCloud") == true)
        try await world.add("Projects")
        #expect(await model.rejection(of: temp["Projects"]) == "“Projects” is in iFence already.")
        // Once a folder is watched, the next clicks in Finder are on something in it.
        #expect(await model.rejection(of: temp["Projects/sub"])
            == "“sub” lies in “Projects”, which is in iFence already.")
        temp.fence("Projects/done", at: "2026-01-01T00:00:00Z")
        #expect(await model.rejection(of: temp["Projects/done"]) == "“done” is out of iCloud already, with everything in it.")
        #expect(await model.rejection(of: temp.path)?.contains("contains") == true)
        #expect(setxattr(temp["Fenced"], "com.apple.fileprovider.ignore#P", "1", 1, 0, XATTR_NOFOLLOW) == 0)
        #expect(await model.rejection(of: temp["Fenced/sub"])?.contains("out of iCloud") == true)
        temp.folder("Fine/node_modules")
        #expect(await model.rejection(of: temp["Fine"]) == nil)
        // In Finder, a click on what should stay out of iCloud is the obvious one, but a folder that is added keeps syncing.
        #expect(await model.rejection(of: temp["Fine/node_modules"])?.contains("keep “node_modules” out of iCloud, add the folder around it") == true)

        let plan = Plan(model: model), gone = Plan(model: model)
        await plan.choose(temp["Outside"])
        #expect(plan.message?.contains("not in iCloud") == true && plan.scan == nil && plan.rows.isEmpty && !plan.canConfirm)
        #expect(await !plan.confirm())
        await gone.choose(temp["Gone"])
        #expect(gone.message?.contains("not found") == true && gone.folder == nil && !gone.canConfirm && !gone.isBusy)
    }

    /// From Finder, a window can be opened for every folder. Until the button is pressed, another one may have added a folder around it or in it.
    @Test(arguments: [("Projects", "Projects/app"), ("Projects/app", "Projects"), ("Projects", "Projects")])
    func nothingIsWatchedTwice(first: String, second: String) async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.file("Projects/app/.icloudignore", "dist/\n"); temp.folder("Projects/app/dist")
        let one = Plan(model: model), other = Plan(model: model)
        await one.choose(temp[first]); await other.choose(temp[second])
        #expect(one.canConfirm && other.canConfirm)
        #expect(await one.confirm())
        #expect(await !other.confirm())
        #expect(other.message?.contains("already") == true)
        #expect(other.scan == nil && !other.canConfirm && model.folders.map(\.path) == [temp[first]])

        model.stopWatching(temp[first])
        await other.follow()
        #expect(other.folder == temp[second] && other.message?.contains("already") != true && other.scan != nil)
        try #require(await wait { other.canConfirm })   // the list is new, so the button waits
        #expect(await other.confirm() && model.folders.map(\.path) == [temp[second]])
    }

    /// The buttons of two windows were pressed at the same time, so neither saw the other folder. The second name begins with a
    /// Thai vowel, which Swift takes for a part of the slash before it.
    @Test(arguments: ["Projects/app", "Projects/\u{0E34}app"], [true, false])
    func theFolderAroundTheOtherOneWins(inner: String, isLast: Bool) async throws {
        temp.file("Projects/.icloudignore", "/app/\n"); temp.file(inner + "/.icloudignore", "dist/\n"); temp.folder(inner + "/dist"); temp.folder("Projects-2")
        for name in (isLast ? ["Projects", inner] : [inner, "Projects"]) + ["Projects-2"] { model.add(temp[name]) }
        #expect(model.folders.map(\.path) == [temp["Projects"], temp["Projects-2"]])
        #expect(world.defaults.stringArray(forKey: "folders") == model.folders.map(\.path))
    }

    /// Only names, no look at the disk.
    @Test func callsICloudDriveByItsName() {
        #expect(Model.Folder(path: iCloudDrive).name == "iCloud Drive" && Model.Folder(path: iCloudDrive + "/Projects").name == "Projects")
    }

    @Test func saysWhatIsWrongWhenTheButtonComesTooLate() async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.folder("Projects/dist")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        rename(temp["Projects"], temp["Moved"])
        #expect(await !plan.confirm())
        #expect(plan.message == "iFence cannot read this folder: not there any more." && plan.failure == .vanished && plan.scan == nil)
    }

    @Test func showsTheNewEffectWhenRulesChangeBeforeTheButton() async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.folder("Projects/dist"); temp.folder("Projects/src")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        temp.file("Projects/.icloudignore", "dist/\nsrc/\n")
        var second: Task<Bool, Never>?   // of a double click, when the new list has just appeared
        let click = plan.$seen.dropFirst().first().sink { _ in second = Task { await plan.confirm() } }
        #expect(await !plan.confirm())
        click.cancel()
        #expect(await second?.value == false)
        #expect(temp.isUntouched("Projects/dist") && temp.isUntouched("Projects/src") && model.folders.isEmpty)
        #expect(plan.message?.contains("changed in the meantime") == true && plan.scan?.matched.count == 2)   // the user sees the new list first
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm())
        #expect(temp.isFenced("Projects/src"))
    }

    @Test func aLookThatWorksTakesTheMessageBack() async throws {
        temp.folder("Projects/node_modules")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        chmod(temp["Projects"], 0)
        defer { chmod(temp["Projects"], 0o700) }
        await plan.look()
        #expect(plan.message?.contains("cannot read this folder") == true && plan.failure != nil && !plan.canConfirm && plan.rows.isEmpty)
        chmod(temp["Projects"], 0o700)
        await plan.follow()
        #expect(plan.message == nil && plan.scan?.matched.count == 1 && !plan.canConfirm)   // a click may be on its way since before
        try #require(await wait { plan.canConfirm })
    }

    /// Only what others change is news.
    @Test func aTickIsNoChangeInTheMeantime() async throws {
        temp.folder("Projects/node_modules")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        try plan.click("Python packages and caches")
        let look = Task { await plan.look() }, back = Task { await plan.follow() }   // the user also switches to another window and back
        _ = await look.value; await back.value
        #expect(plan.message == nil && plan.canConfirm)
    }

    /// The button must not do more than it says, nor less.
    @Test func itemsThatCameMeanwhileAreShownFirst() async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.folder("Projects/a/dist")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        temp.folder("Projects/b/dist")
        let start = Date(), click = Task { await plan.confirm() }
        try #require(await wait { plan.scan?.matched.count == 2 })
        await plan.follow()   // the user also switches to another window and back
        #expect(plan.message?.contains("items have changed in the meantime") == true && plan.action == "Remove 2 Items from iCloud")
        await plan.look()              // and changes a tick
        #expect(await !click.value && !plan.isApplying)   // so Cancel works
        guard Date().timeIntervalSince(start) < 0.9 else { return }   // the Mac was busy with something else, and the wait may be over
        #expect(!plan.canConfirm)   // nobody has read the new list yet
        #expect(await !plan.confirm())
        try #require(await wait { plan.canConfirm })
        #expect(temp.isUntouched("Projects/a/dist") && temp.isUntouched("Projects/b/dist") && model.folders.isEmpty)
        temp.file("Projects/a/dist/.x.icloud")
        #expect(await !plan.confirm())
        #expect(plan.action == "Remove 1 Item from iCloud" && plan.scan?.skipped.map(\.name) == ["a/dist"])
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm())
        #expect(temp.isUntouched("Projects/a/dist") && temp.isFenced("Projects/b/dist") && plan.message == nil)
    }

    // MARK: while watching

    @Test func changedRulesNotifyOnceAndWaitForApproval() async throws {
        try await world.add("Projects")
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n")
        try #require(await wait { model.state == .attention && world.notices.count == 1 })
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\nother/\n")
        temp.folder("Projects/dist"); temp.folder("Projects/node_modules")
        try await Task.sleep(nanoseconds: 2_800_000_000)   // the watcher reports the second change after two seconds
        #expect(temp.isUntouched("Projects/dist") && temp.isUntouched("Projects/node_modules"))
        #expect(world.notices.count == 1 && world.notices.first?.folder == temp["Projects"])
        // The approval is also gone after `ifence undo`, or when an editor writes the same rules into a new file.
        #expect(world.notices.first?.body == "New items there go to iCloud until you decide in iFence.")

        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        #expect(plan.scan?.matched.map(\.name) == ["dist", "node_modules"])
        #expect(await plan.confirm())
        #expect(temp.isFenced("Projects/dist") && temp.isFenced("Projects/node_modules"))
        try #require(await wait { model.state == .normal })
        temp.file("Projects/.icloudignore", "node_modules/\n")
        try #require(await wait { world.notices.count == 2 })
    }

    /// The mark on a rule file tells that somebody approved it, but not what it said then.
    @Test func knowsWhichRulesAreNew() async throws {
        temp.file("Projects/web/.icloudignore", "a/\n")
        try await world.add("Projects", rules: "node_modules/\ndist/\n")
        world.launch()
        temp.file("Projects/.icloudignore", "# mine\nnode_modules/\n*.zip\n"); temp.file("Projects/api/.icloudignore", "b/\n")
        try #require(await wait { world.folder("Projects")?.review.count == 2 })
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        let files = try #require(plan.scan?.ruleFiles)
        func news(_ name: String) throws -> Plan.News { plan.news(in: try #require(files.first { $0.path == temp[name + "/.icloudignore"] })) }
        #expect(try news("Projects") == Plan.News(added: ["*.zip"], gone: ["dist/"]) && news("Projects/web") == Plan.News())
        #expect(try news("Projects/api") == Plan.News(added: ["b/"]))   // nobody has ever seen that one
        #expect(await plan.confirm())
        await plan.look()
        #expect(plan.scan?.ruleFiles.allSatisfy { plan.news(in: $0) == Plan.News() } == true)
        model.stopWatching(temp["Projects"])
        for key in ["approved", "numbers"] { #expect(world.defaults.dictionary(forKey: key)?.isEmpty != false, "\(key)") }   // nothing is kept about folders of the past
    }

    /// Nothing would be fenced any more, while everything looks fine.
    @Test func aFolderWithoutRulesNeedsAttention() async throws {
        try await world.add("Projects")
        unlink(temp["Projects/.icloudignore"])
        try #require(await wait { model.state == .attention && world.notices.count == 1 })
        #expect(world.notices.first?.title == "The list of “Projects” is gone")
        #expect(world.notices.first?.body == "New items in it go to iCloud. Open iFence to choose again what stays out.")
        model.setPaused(true); model.setPaused(false)
        try await Task.sleep(nanoseconds: 1_600_000_000)   // the new watch tells the same, the app does not repeat it
        #expect(world.notices.count == 1)
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        #expect(plan.lacksList && plan.ticked == ["node_modules"] && !plan.isOnlyInformation)   // as it was
        for isOn in [false, true] {   // without any tick there is nothing to save, but the page does not look as if all were fine
            try plan.click("node_modules")
            await plan.look()
            #expect(plan.canConfirm == isOn && !plan.isOnlyInformation)
        }
        #expect(await plan.confirm())
        try #require(await wait(1) { model.state == .normal })   // at once, before the watcher has told
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") })
        #expect(world.notices.count == 1 && model.folders.count == 1)
    }

    /// While iFence is paused, nothing tells the app that the rules are gone.
    @Test func aPageWithoutAnyRulesOffersSome() async throws {
        model.setPaused(true)
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        unlink(temp["Projects/.icloudignore"])
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        #expect(world.folder("Projects")?.problem == nil && plan.lacksList && plan.ticked == ["node_modules"] && plan.canConfirm)
    }

    /// Rules further down do not make up for the main ones. Whoever wants it that way says so once.
    @Test func missingMainRulesNeedAttentionUntilTheUserAcceptsIt() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") })   // so the watch has seen the main rules
        unlink(temp["Projects/.icloudignore"])
        try #require(await wait { world.notices.map(\.title) == ["The list of “Projects” is gone"] && model.state == .attention })
        #expect(world.notices.first?.body == "Only the lists further down still count. Open iFence to choose again what stays out.")
        temp.file("Projects/web/.icloudignore", "dist/\nother/\n")
        try #require(await wait { world.notices.map(\.title) == ["The list of “Projects” is gone", "A list in “Projects” was changed"] })
        temp.file("Projects/web/.icloudignore", "dist/\n")   // as it was approved
        try #require(await wait { world.folder("Projects")?.review.isEmpty == true })
        #expect(world.folder("Projects")?.problem == .noRules)
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        #expect(plan.lacksList && plan.canConfirm && plan.action == "Use This List")
        try plan.click("node_modules")
        await plan.look()
        #expect(plan.lacksList && plan.canConfirm && plan.action == "Use the Other Lists")
        #expect(await plan.confirm())
        try #require(await wait { model.state == .normal })
        temp.file("Projects/web/.icloudignore", "dist/\nother/\n")
        try #require(await wait { world.notices.map(\.title) == ["The list of “Projects” is gone", "A list in “Projects” was changed", "A list in “Projects” was changed"] })
        #expect(world.folder("Projects")?.problem == nil)
        unlink(temp["Projects/web/.icloudignore"])   // so there is nothing left that would fence anything
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        try #require(await wait { world.notices.count == 4 && world.notices.last?.title == "The list of “Projects” is gone" })
    }

    /// The notification opens the review, which must not say that all is well until the app has looked for itself.
    @Test func missingRulesNeedAttentionAtOnce() async throws {
        let opened = Opened()
        model.open = { opened.handler = $1; return try FolderWatch(root: $0) { _ in } }
        temp.slowFolder("Projects/web")
        try await world.add("Projects")
        try #require(await wait { opened.handler != nil && world.folder("Projects")?.isKnown == true })
        unlink(temp["Projects/.icloudignore"])
        opened.handler?(.rules(waiting: [], missing: .main))
        try #require(await wait { world.notices.map(\.title) == ["The list of “Projects” is gone"] })
        #expect(world.folder("Projects")?.problem == .noRules)
    }

    /// The app takes a moment to see for itself what a watch has told. A window that has looked before says nothing of it.
    @Test func missingMainRulesAreNotAcceptedUnseen() async throws {
        let opened = Opened()
        model.open = { opened.handler = $1; return try FolderWatch(root: $0) { _ in } }   // tells only what this test says
        temp.slowFolder("Projects/web")
        try await world.add("Projects")
        try #require(await wait { opened.handler != nil && world.folder("Projects")?.isKnown == true })
        unlink(temp["Projects/.icloudignore"]); unlink(temp["Projects/web/.icloudignore"]); temp.slowFolder("Projects/web")
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        try #require(plan.canConfirm && !plan.lacksList)
        model.refresh()
        opened.handler?(.rules(waiting: plan.scan!.ruleFiles, missing: .main))
        try #require(await wait { !world.notices.isEmpty })
        _ = await plan.confirm()
        try #require(await wait(5) { world.folder("Projects")?.problem == .noRules })
    }

    /// What the watch has seen can be older than the yes of the user, who would hear that the list was changed, or is gone, right after that.
    @Test(arguments: [nil, .main, .all] as [FolderWatch.Missing?]) func aLateReportDoesNotTakeTheYesBack(missing: FolderWatch.Missing?) async throws {
        let opened = Opened()
        model.open = { opened.handler = $1; return try FolderWatch(root: $0) { _ in } }   // tells only what this test says
        temp.slowFolder("Projects/web")
        try await world.add("Projects")
        try #require(await wait { opened.handler != nil && world.folder("Projects")?.isKnown == true })
        if missing != nil { unlink(temp["Projects/.icloudignore"]) } else { temp.file("Projects/.icloudignore", "dist/\nout/\n") }
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        let report = FolderWatch.Event.rules(waiting: plan.scan!.ruleFiles.filter { $0.state == .notApproved }, missing: missing)
        opened.handler?(report)
        try #require(await wait { world.notices.count == 1 && model.state == .attention })
        await plan.follow()
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm())
        try #require(await wait { model.state == .normal })
        opened.handler?(report)
        #expect(await !wait(1) { model.state == .attention || world.notices.count > 1 })
    }

    /// What the button is about to write stays on the screen.
    @Test func ticksStayThroughAPause() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") })   // so the watch has seen the main rules
        rename(temp["Projects/web/.icloudignore"], temp["Projects/web/..icloudignore.icloud"]); unlink(temp["Projects/.icloudignore"])
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        try plan.click("node_modules")
        await plan.look()
        #expect(plan.lacksList && !plan.canConfirm)   // nobody can be fine with rules that cannot be read
        try plan.click("Python packages and caches")
        await plan.look()
        #expect(plan.canConfirm)
        let notices = world.notices
        model.setPaused(true); model.setPaused(false)
        try await Task.sleep(nanoseconds: 2_500_000_000)   // until the new watch, too, has said what it knows
        #expect(world.folder("Projects")?.problem == .noRules && world.notices == notices)
        await plan.follow()
        #expect(plan.lacksList && plan.ticked == ["Python packages and caches"] && plan.canConfirm && plan.message == nil)
    }

    /// The next look takes seconds in a big folder. Until then, the menu has to know what the button has just done. Nothing here waits, so none has been.
    @Test func whatTheButtonHasDoneCountsAtOnce() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/dist")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        temp.file("Projects/.icloudignore", "dist/\n"); temp.file("Projects/a/.icloudignore", "x/\n"); temp.file("Projects/b/.icloudignore", "y/\n"); temp.evict("Projects/b/.icloudignore")
        try #require(await wait { world.folder("Projects")?.review.count == 3 })
        let scan = try Scan(of: temp["Projects"])
        model.approved(scan, isFineWithoutMain: false, out: scan.matched, back: [temp["Projects/node_modules"]])
        #expect(world.folder("Projects")?.items.map(\.name) == ["dist"])
        #expect(world.folder("Projects")?.review.map(\.path) == [temp["Projects/b/.icloudignore"]])   // nobody has read that one
        unlink(temp["Projects/.icloudignore"])
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        temp.file("Projects/.icloudignore", "dist/\n")
        model.approved(try Scan(of: temp["Projects"]), isFineWithoutMain: false)
        #expect(world.folder("Projects")?.problem == nil)
    }

    /// Somebody can say yes to a list with `ifence` as well.
    @Test func aReviewWithNothingLeftToDecideAsksForNothing() async throws {
        try await world.add("Projects")
        temp.folder("Projects/dist"); temp.file("Projects/.icloudignore", "node_modules/\ndist/\n")
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        #expect(plan.canConfirm && plan.action == "Accept and Remove 1 Item from iCloud")
        _ = try Scan(of: temp["Projects"]).apply()
        await plan.follow()
        #expect(plan.isOnlyInformation && plan.message == nil)
    }

    /// As after a change of branch, when the only rules lie in a project.
    @Test func rulesThatComeBackAreNotMissing() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        for title in plan.ticked { try plan.click(title) }
        await plan.look()
        try #require(await plan.confirm())
        rename(temp["Projects/web/.icloudignore"], temp["kept"])
        try #require(await wait { world.folder("Projects")?.problem == .noRules && world.notices.count == 1 })
        rename(temp["kept"], temp["Projects/web/.icloudignore"])
        try #require(await wait { model.state == .normal })
        #expect(world.notices.count == 1)
    }

    /// While the app is paused, no watch tells it.
    @Test func mainRulesThatComeBackDuringAPauseAreNotMissing() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") })   // so the watch has seen the main rules
        rename(temp["Projects/.icloudignore"], temp["kept"])
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        model.setPaused(true)
        rename(temp["kept"], temp["Projects/.icloudignore"])
        model.refresh()   // as when the menu opens
        try #require(await wait { world.folder("Projects")?.problem == nil })
    }

    /// A click on Done may be on its way when the button becomes Approve Rules.
    @Test func aDecisionThatComesUpWaitsASecond() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") })
        unlink(temp["Projects/.icloudignore"])
        let plan = Plan(model: model, reviewing: temp["Projects"])   // before the watch has told anything
        await plan.look()
        #expect(plan.isOnlyInformation)
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        #expect(plan.isOnlyInformation && !plan.canConfirm)          // the window has not looked again yet
        await plan.follow()
        #expect(plan.lacksList && !plan.canConfirm && plan.message?.contains("list was changed in the meantime") == true)
        try #require(await wait { plan.canConfirm })
    }

    /// Moving a folder is an everyday thing. Nobody should have to look for it.
    @Test func aMovedFolderIsFoundAgain() async throws {
        temp.folder("Archive"); temp.folder("Outside"); temp.folder(".Trash")
        for name in ["Projects", "Work", "Old", "Shop"] { try await world.add(name) }
        try #require(await wait { model.folders.allSatisfy(\.isKnown) })
        func place(of name: String) -> String? { world.folder(name)?.newPlace }
        rename(temp["Projects"], temp["Archive/Projects 2026"])
        try #require(await wait { place(of: "Projects") != nil })
        #expect(place(of: "Projects") == temp["Archive/Projects 2026"] && model.state == .attention)
        // Also when that happened while the app was not open. Not in the Trash, though, and not where iCloud is not.
        rename(temp["Work"], temp["Archive/Work"]); rename(temp["Old"], temp[".Trash/\u{0E34}Old"]); rename(temp["Shop"], temp["Outside"])
        world.launch()
        let model = world.model!
        try #require(await wait { model.folders.allSatisfy { $0.problem == .gone } && world.folder("Work")?.newPlace != nil && world.folder("Projects")?.newPlace != nil })
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(place(of: "Work") == temp["Archive/Work"] && place(of: "Old") == nil && place(of: "Shop") == nil)
    }

    @Test func approvingOneFileDoesNotRepeatWhatWasSaidAboutAnother() async throws {
        temp.file("Projects/sub/.icloudignore", "a/\n")
        try await world.add("Projects")
        rename(temp["Projects/sub/.icloudignore"], temp["Projects/sub/..icloudignore.icloud"])
        try #require(await wait { world.notices.map(\.title) == ["A list in “Projects” cannot be read"] })
        temp.file("Projects/.icloudignore", "dist/\n")
        try #require(await wait { world.notices.map(\.title) == ["A list in “Projects” cannot be read", "The list of “Projects” was changed"] })
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        #expect(await plan.confirm())
        try await Task.sleep(nanoseconds: 2_800_000_000)
        #expect(world.notices.count == 2)
    }

    /// Nothing is left to do for the user, so nobody has to be called.
    @Test func whatWasLeftAloneIsShownWithoutANotification() async throws {
        try await world.add("Projects")
        temp.file("Projects/a/node_modules/.x.icloud"); temp.folder("Projects/closed"); chmod(temp["Projects/closed"], 0)
        defer { chmod(temp["Projects/closed"], 0o700) }
        temp.folder("held"); temp.folder("Projects/b")
        try #require(run("/bin/chmod", ["+a", "everyone deny writeextattr", temp["held"]]).status == 0)   // shows only when somebody tries
        rename(temp["held"], temp["Projects/b/node_modules"])
        try #require(await wait { world.folder("Projects")?.skipped.map(\.name) == ["a/node_modules", "closed", "b/node_modules"] })
        #expect(world.folder("Projects")?.skipped.map(\.reason) == [.notDownloaded, .noPermission, .noPermission])
        #expect(world.notices.isEmpty && model.state == .normal)
    }

    @Test func itemsWithoutAMatchingRuleAreShownAndStayFenced() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        temp.file("Projects/.icloudignore", "dist/\n")
        try #require(await wait { model.state == .attention })
        let plan = Plan(model: model, reviewing: temp["Projects"])
        await plan.look()
        #expect(await plan.confirm())
        try #require(await wait { world.folder("Projects")?.items.map(\.rule) == [nil] })
        #expect(temp.isFenced("Projects/node_modules"))
    }

    /// The user has to act, because nothing else gives the folder its name back. iFence itself renames nothing.
    @Test func aFolderThatICloudRenamesIsReportedOnce() async throws {
        for name in ["a", "b"] { temp.file("Projects/\(name)/node_modules/x", "12345") }
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 2 })
        temp.bounce("Projects/a/node_modules", to: 2, mark: "2026-01-01T10:05:00Z")
        model.refresh()
        try #require(await wait { model.state == .attention && world.folder("Projects")?.trouble == "iCloud renamed a folder" })
        #expect(world.notices == [Notice(folder: temp["Projects"], title: "iCloud has renamed “a/node_modules”", body: "Its files are now in “node_modules 2”. Open iFence to see what helps.")])
        // Once more, as long as iCloud is at it. That is no news.
        temp.bounce("Projects/a/node_modules", to: 3, mark: "2026-01-01T10:06:00Z")
        model.refresh()
        try #require(await wait { model.itemCount == 4 })
        #expect(world.notices.count == 1 && temp.isFenced("Projects/a/node_modules 2"))
        temp.bounce("Projects/b/node_modules", to: 2, mark: "2026-01-01T10:07:00Z")
        model.refresh()
        try #require(await wait { world.notices.count == 2 && world.folder("Projects")?.trouble == "iCloud renamed 2 folders" })
        #expect(world.notices.last?.title == "iCloud has renamed “b/node_modules”")
        // The user puts it right in Finder.
        for name in ["a", "b"] { rmdir(temp["Projects/\(name)/node_modules"]); rename(temp["Projects/\(name)/node_modules 2"], temp["Projects/\(name)/node_modules"]) }
        model.refresh()
        try #require(await wait { model.state == .normal })
        #expect(world.notices.count == 2)
        // Later, it is news again.
        temp.bounce("Projects/a/node_modules", to: 2, mark: "2026-01-01T10:08:00Z")
        model.refresh()
        #expect(await wait { world.notices.count == 3 && model.state == .attention })
    }

    @Test func manyFoldersThatICloudRenamesAreOneNotification() async throws {
        for name in ["a", "b"] { temp.file("Projects/\(name)/node_modules/x", "12345") }
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 2 })
        model.setPaused(true)
        for name in ["a", "b"] { temp.bounce("Projects/\(name)/node_modules", to: 2) }
        model.refresh()
        try #require(await wait { !world.notices.isEmpty })
        #expect(world.notices.map(\.title) == ["iCloud has renamed 2 folders in “Projects”"] && world.notices[0].body == "Their files are now in folders with a number at the end. Open iFence to see what helps.")
    }

    /// A list that waits for a yes lets new items go to iCloud, so that comes first.
    @Test func aChangedListIsSaidBeforeARenamedFolder() async throws {
        temp.file("Projects/node_modules/x", "12345")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        temp.bounce("Projects/node_modules", to: 2, mark: "2026-01-01T10:05:00Z")
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n")
        try #require(await wait { world.folder("Projects")?.renamed.count == 1 && world.folder("Projects")?.review.count == 1 })
        #expect(world.folder("Projects")?.trouble == "Its list was changed")
    }

    /// Renamed once more, and then back to where it was. Nobody has to show iFence anything for that.
    @Test func aFolderThatIsBackGoesOn() async throws {
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        rename(temp["Projects"], temp["Second"])
        try #require(await wait { world.folder("Projects")?.newPlace == temp["Second"] })
        rename(temp["Second"], temp["Third"])
        model.refresh()
        #expect(await wait(5) { world.folder("Projects")?.newPlace == temp["Third"] })
        temp.folder("Projects")   // another one
        model.refresh()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(world.folder("Projects")?.problem == .gone)
        rmdir(temp["Projects"]); rename(temp["Third"], temp["Projects"])
        model.refresh()
        try #require(await wait(5) { model.state == .normal && world.folder("Projects")?.isKnown == true })
        temp.folder("Projects/node_modules")
        #expect(await wait { temp.isFenced("Projects/node_modules") } && world.notices.count == 1)
    }

    /// The Mac still finds it under the old name, but the changes in it are reported under the new one.
    @Test func anotherSpellingIsANewName() async throws {
        try await world.add("App")
        try #require(await wait { world.folder("App")?.isKnown == true })
        rename(temp["App"], temp["app"])
        try #require(await wait { world.folder("App")?.newPlace?.hasSuffix("/app") == true })
        for _ in 0..<3 {
            model.refresh()
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        #expect(world.folder("App")?.problem == .gone && world.notices.count == 1)
    }

    /// While iFence is paused, nobody tells that another one lies there now. It is not the one to look for.
    @Test func aMovedFolderIsNotTakenForTheOneInItsPlace() async throws {
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        model.setPaused(true)
        rename(temp["Projects"], temp["Moved"]); temp.file("Projects/.icloudignore", "dist/\n")
        model.refresh()
        try #require(await wait { world.folder("Projects")?.review.isEmpty == false })
        unlink(temp["Projects/.icloudignore"]); rmdir(temp["Projects"])
        model.refresh()
        #expect(await wait(5) { world.folder("Projects")?.newPlace == temp["Moved"] })
    }

    /// The folder around the place where it was is another matter.
    @Test func aMovedFolderIsNotForgottenForTheOneAroundItsOldPlace() async throws {
        temp.folder("Archive")
        for name in ["Work/One", "Work/Two"] { try await world.add(name) }
        try #require(await wait { model.folders.allSatisfy(\.isKnown) })
        rename(temp["Work/One"], temp["Archive/One"]); try FileManager.default.removeItem(atPath: temp["Work/Two"])
        try #require(await wait { model.folders.allSatisfy { $0.problem == .gone } && world.folder("Work/One")?.newPlace != nil })
        try await world.add("Work")
        #expect(model.folders.map(\.path) == [temp["Work/One"], temp["Work"]])   // the other one was deleted
        try await world.add("Archive")   // this one covers its new place
        #expect(model.folders.map(\.path) == [temp["Work"], temp["Archive"]])
    }

    /// Its list would lie where no app shows it, and nobody knows whether iCloud keeps to it there.
    @Test func whatLiesAroundTheDocumentsOfAnApp() async throws {
        for name in ["Library/Mobile Documents/iCloud~app/Documents", "Library/Mobile Documents/com~apple~CloudDocs/Shop"] { temp.folder(name) }
        #expect(await model.place(around: temp["Library/Mobile Documents/iCloud~app/Documents"]) == nil)
        #expect(await model.place(around: temp["Library/Mobile Documents/com~apple~CloudDocs/Shop"])?.path == temp["Library/Mobile Documents/com~apple~CloudDocs"])
    }

    /// A list further down with exceptions, or the one of the folder itself. What goes while nobody watches counts as if it went now.
    @Test(arguments: [true, false]) func aListThatGoesWhileNobodyWatches(restarts: Bool) async throws {
        temp.file("Projects/web/.icloudignore", "!node_modules/\n"); temp.folder("Projects/web/node_modules"); temp.file("Work/web/.icloudignore", "dist/\n")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { model.folders.allSatisfy(\.isKnown) })
        func goOn() {
            if restarts { world.defaults.set(false, forKey: "paused"); world.launch() } else { model.setPaused(false) }
        }
        model.setPaused(true)
        unlink(temp["Projects/web/.icloudignore"]); unlink(temp["Work/.icloudignore"])
        goOn()
        try #require(await wait { world.folder("Projects")?.review.isEmpty == false && world.folder("Work")?.problem == .noRules })
        #expect(temp.isUntouched("Projects/web/node_modules"))
        // The user is fine with both, and is not asked again after that.
        for name in ["Projects", "Work"] {
            let plan = Plan(model: world.model, reviewing: temp[name])
            await plan.look()
            if name == "Work" { try plan.click("node_modules"); await plan.look() }
            #expect(await plan.confirm())
        }
        #expect(await wait { temp.isFenced("Projects/web/node_modules") && world.model.state == .normal })
        model.setPaused(true)
        goOn()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        #expect(world.model.state == .normal && world.model.folders.allSatisfy(\.isKnown))
    }

    @Test func aMovedFolderIsReportedAndTheOthersGoOn() async throws {
        try await world.add("One"); try await world.add("Two")
        rename(temp["One"], temp["Moved"])
        try #require(await wait { world.folder("One")?.problem == .gone && model.state == .attention })
        #expect(world.notices.map(\.folder) == [temp["One"]])
        temp.folder("Two/node_modules"); temp.folder("Moved/node_modules")
        try #require(await wait { temp.isFenced("Two/node_modules") })
        #expect(temp.isUntouched("Moved/node_modules"))
        model.stopWatching(temp["One"])
        #expect(model.folders.map(\.path) == [temp["Two"]] && model.state == .normal)
    }

    /// The notification says to add it again, so nothing may refuse that.
    @Test func aFolderThatCameBackCanBeAddedAgain() async throws {
        try await world.add("Work/One")
        rename(temp["Work/One"], temp["Moved"])
        try #require(await wait { world.folder("Work/One")?.problem == .gone })
        #expect(await model.rejection(of: temp["Work"]) == nil)     // it does not contain a watched folder any more
        rename(temp["Moved"], temp["Work/One"])
        let desk = Desk(model: model)
        await desk.open([temp["Work/One"]])
        if desk.isNew(temp["Work/One"]) { await desk.confirm(desk.page(of: temp["Work/One"])) }   // or iFence has seen by itself that it is there again
        #expect(model.folders.map(\.path) == [temp["Work/One"]] && model.state == .normal)
        temp.folder("Work/One/node_modules")
        try #require(await wait { temp.isFenced("Work/One/node_modules") })
    }

    /// Moved away, and then the folder around its old place was added. When it is back there, that one looks after it.
    @Test func aFolderThatComesBackIntoAWatchedOneLeavesTheList() async throws {
        temp.folder("Work/Shop/node_modules")
        try await world.add("Work/Shop")
        try #require(await wait { temp.isFenced("Work/Shop/node_modules") })
        rename(temp["Work/Shop"], temp["Shop"])
        try #require(await wait { world.folder("Work/Shop")?.newPlace == temp["Shop"] })
        try await world.add("Work")
        #expect(model.folders.map(\.path) == [temp["Work/Shop"], temp["Work"]])
        rename(temp["Shop"], temp["Work/Shop"])
        model.refresh()
        try #require(await wait { model.folders.map(\.path) == [temp["Work"]] })
        #expect(await wait { model.itemCount == 1 && model.state == .normal })
    }

    /// The window of a new folder names the watched one that is in the way, and has to notice when that one goes.
    @Test func aNewFolderFollowsTheOneInItsWay() async throws {
        for name in ["Work/One", "Work/Two"] { try await world.add(name) }
        rename(temp["Work/One"], temp["Moved"])
        try #require(await wait { world.folder("Work/One")?.problem == .gone })
        let plan = Plan(model: model)
        await plan.choose(temp["Work"])
        #expect(plan.message?.contains("contains “Two”") == true && plan.standing?.path == temp["Work/Two"])
        model.stopWatching(temp["Work/Two"])
        #expect(plan.standing == nil)
    }

    @Test func aFolderItMayNotReadIsReportedAndCanBeTriedAgain() async throws {
        try await world.add("Projects")
        chmod(temp["Projects"], 0)
        defer { chmod(temp["Projects"], 0o700) }
        model.rescan()
        try #require(await wait { world.folder("Projects")?.problem == .access(.noPermission) })
        #expect(world.notices.count == 1 && model.state == .attention)
        chmod(temp["Projects"], 0o700); temp.folder("Projects/node_modules")
        model.rescan()
        try #require(await wait { world.folder("Projects")?.problem == nil && temp.isFenced("Projects/node_modules") })
    }

    /// The watcher tells that it may not look, while an earlier look of the app still says the opposite.
    @Test func looksItselfWhenTheWatcherCannotRead() async throws {
        let opened = Opened()
        model.open = { opened.handler = $1; return try FolderWatch(root: $0, handler: $1) }
        try await world.add("Projects")
        try #require(await wait { opened.handler != nil && world.folder("Projects")?.isKnown == true })
        opened.handler?(.access(.noPermission))
        try #require(await wait { world.notices.count == 1 })
        try #require(await wait(5) { model.state == .normal })
    }

    /// macOS can refuse to tell about changes in a folder that can be read all the same.
    @Test func saysOnlyOnceThatItCannotWatch() async throws {
        let open = model.open
        model.open = { _, _ in throw Reason.system(EIO) }
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.problem == .access(.system(EIO)) })
        for _ in 0..<3 {
            model.refresh()
            try await Task.sleep(nanoseconds: 200_000_000)
            #expect(model.state == .attention)
        }
        #expect(world.notices.count == 1)
        model.setPaused(true)   // then nobody has to watch, so reading is enough
        model.refresh()
        try #require(await wait { world.folder("Projects")?.problem == nil })
        model.setPaused(false)
        try #require(await wait { model.state == .attention })
        model.open = open
        model.refresh()
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") && model.state == .normal })
    }

    /// A change that came while it could not look is found by looking everywhere again.
    @Test func aRescanReachesTheWatchThatRuns() async throws {
        try await world.add("Outer/Projects")
        let inside = open(temp["Outer/Projects"], O_RDONLY)
        defer { close(inside); chmod(temp["Outer"], 0o700) }
        try await Task.sleep(nanoseconds: 500_000_000)
        chmod(temp["Outer"], 0)
        mkdirat(inside, "node_modules", 0o755)
        try #require(await wait { world.folder("Outer/Projects")?.problem == .access(.noPermission) })
        try await Task.sleep(nanoseconds: 500_000_000)
        chmod(temp["Outer"], 0o700)
        model.rescan()
        try #require(await wait(5) { temp.isFenced("Outer/Projects/node_modules") && model.state == .normal })
    }

    /// Granting access in System Settings causes no event. Opening the menu looks again, and that has to be enough.
    @Test func lookingAgainAlsoWakesTheWatcher() async throws {
        try await world.add("Outer/Projects")
        model.setPaused(true)
        chmod(temp["Outer"], 0)
        defer { chmod(temp["Outer"], 0o700) }
        model.setPaused(false)   // watching cannot even start
        try #require(await wait { world.folder("Outer/Projects")?.problem == .access(.noPermission) })
        try await Task.sleep(nanoseconds: 300_000_000)   // until it has given up
        chmod(temp["Outer"], 0o700); temp.folder("Outer/Projects/node_modules")
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(temp.isUntouched("Outer/Projects/node_modules") && model.state == .attention)
        model.refresh()
        try #require(await wait(5) { temp.isFenced("Outer/Projects/node_modules") && model.state == .normal })
    }

    @Test func rulesThatAreOnlyInICloudAreNotCalledChanged() async throws {
        try await world.add("Projects")
        rename(temp["Projects/.icloudignore"], temp["Projects/..icloudignore.icloud"])
        try #require(await wait { world.notices.count == 1 })
        #expect(world.notices.first?.title == "The list of “Projects” cannot be read" && world.notices.first?.body == "New items there go to iCloud. Open iFence to see why.")
        // They were changed on another Mac. Now that they are here, there is something else to do.
        unlink(temp["Projects/..icloudignore.icloud"]); temp.file("Projects/.icloudignore", "dist/\n")
        try #require(await wait { world.notices.map(\.title) == ["The list of “Projects” cannot be read", "The list of “Projects” was changed"] })
    }

    /// The menu may be open. Others have reported that on macOS 26 it draws itself anew each time, and in the end stops answering.
    @Test func lookingAgainWithoutNewsChangesNothing() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        unlink(temp["Work/.icloudignore"])
        try #require(await wait { model.itemCount == 1 && world.folder("Work")?.problem == .noRules })
        var changes = 0
        let counting = model.objectWillChange.sink { changes += 1 }
        defer { counting.cancel() }
        try await Task.sleep(nanoseconds: 1_500_000_000)   // after a second, the watch tells what it knows about the rules
        model.rescan()
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(changes == 0)
        temp.file("Projects/node_modules/a", "12345")
        model.refresh()
        try #require(await wait { model.size == 5 } && changes == 1)
    }

    @Test func launchingCatchesWhatHappenedMeanwhile() async throws {
        try await world.add("Projects")
        model.setPaused(true)   // stops the first run
        temp.folder("Projects/node_modules")
        world.defaults.set(false, forKey: "paused")
        world.launch()
        #expect(model.folders.map(\.path) == [temp["Projects"]])
        try #require(await wait(5) { temp.isFenced("Projects/node_modules") })
        try #require(await wait { model.itemCount == 1 && model.recent.map(\.name) == ["node_modules"] })
    }

    /// macOS allows an app 256 open files, and a watched folder takes about a dozen.
    @Test func thereIsRoomForManyFolders() {
        var files = rlimit()
        getrlimit(RLIMIT_NOFILE, &files)
        files.rlim_cur = min(files.rlim_cur, 5_000)   // some terminals allow more by themselves, and the other tests need fewer
        setrlimit(RLIMIT_NOFILE, &files)
        world.launch()
        getrlimit(RLIMIT_NOFILE, &files)
        #expect(files.rlim_cur == min(files.rlim_max, 10_240))
    }

    @Test func pausedMeansNothingIsFenced() async throws {
        try await world.add("Projects")
        model.setPaused(true)
        #expect(model.state == .paused)
        temp.folder("Projects/node_modules")
        model.rescan()   // the Mac wakes up
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(temp.isUntouched("Projects/node_modules"))
        world.launch()
        #expect(model.isPaused)
        model.setPaused(false)
        try #require(await wait { temp.isFenced("Projects/node_modules") && model.state == .normal })
    }

    /// macOS may ask for permission as soon as a folder is touched. The app has to stay usable until the user answers.
    @Test func aSlowStartBlocksNothingAndCanBeCalledOff() async throws {
        try await world.add("Projects"); try await world.add("Work")
        model.setPaused(true)
        temp.folder("Projects/node_modules"); temp.folder("Work/node_modules")
        let gate = DispatchSemaphore(value: 0)
        model.open = { path, handler in
            #expect(!Thread.isMainThread)
            gate.wait()
            let watch = try FolderWatch(root: path, handler: handler)
            usleep(300_000)         // the model hears of it only now
            return watch
        }
        model.setPaused(false)      // returns although nothing has started yet
        model.stopWatching(temp["Projects"])
        gate.signal(); gate.signal()
        try #require(await wait(5) { temp.isFenced("Work/node_modules") })
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(temp.isUntouched("Projects/node_modules"))

        temp.folder("Work/again/node_modules")
        model.setPaused(true); model.setPaused(false); model.setPaused(true)
        gate.signal()
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(temp.isUntouched("Work/again/node_modules"))
        temp.folder("Work/more/node_modules")
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(temp.isUntouched("Work/more/node_modules"))
    }

    @Test func whatAnEndedWatchStillSaysDoesNotCount() async throws {
        let ended = Opened(), open = model.open
        model.open = { ended.handler = $1; return try open($0, $1) }
        try await world.add("Projects")
        try #require(await wait { ended.handler != nil })
        model.setPaused(true)
        model.open = open
        model.setPaused(false)
        ended.handler?(.gone)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(model.state == .normal && world.notices.isEmpty)
    }

    @Test func stoppingAFolderLeavesItsItemsFenced() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        model.stopWatching(temp["Projects"])
        temp.folder("Projects/later/node_modules")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(temp.isFenced("Projects/node_modules") && temp.isUntouched("Projects/later/node_modules"))
        world.launch()
        #expect(model.folders.isEmpty)
    }

    @Test func syncAgainHoldsWhileTheAppWatches() async throws {
        temp.folder("Projects/app3/node_modules/x/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        let item = try #require(world.folder("Projects")?.items.first)
        try SyncAgain(item, in: temp["Projects"]).perform()
        model.refresh()
        temp.folder("Projects/app4/node_modules")
        try #require(await wait { temp.isFenced("Projects/app4/node_modules") })
        try await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(temp.isUntouched("Projects/app3/node_modules") && temp.isUntouched("Projects/app3/node_modules/x/node_modules"))
        try #require(await wait { model.recent.map(\.name) == ["app4/node_modules"] })
        #expect(world.notices.isEmpty)
    }

    /// In the real settings, where another program finds them, as the next start does.
    @Test func storesOnlyFoldersAndSettings() async throws {
        world.defaults = UserDefaults(suiteName: temp["settings"])!
        world.launch()
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        temp.folder("Projects/later/node_modules")
        try #require(await wait { model.itemCount == 2 })
        model.setPaused(true)
        var stored: [String: Any] = [:]
        #expect(await wait {
            let output = try? run("/usr/bin/defaults", ["export", temp["settings"], "-"]).output
            stored = output.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any] ?? [:]
            return stored["folders"] as? [String] == [temp["Projects"]] && stored["paused"] as? Bool == true
        })
        #expect(Set(stored.keys) == ["folders", "paused", "approved", "numbers"])
    }
}
