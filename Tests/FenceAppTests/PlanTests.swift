import Combine
import FenceCore
import Foundation
import Testing
@testable import FenceApp

/// The page of a folder without its looks: which lines have a tick, what the button would do, and what is on disk afterwards.
@MainActor @Suite struct PlanTests {
    let world = World()
    private var temp: TempFolder { world.temp }
    private var model: Model { world.model }
    private var list: String? { try? String(contentsOfFile: temp["Projects/.icloudignore"], encoding: .utf8) }

    private func newFolder(_ name: String = "Projects") async -> Plan {
        let plan = Plan(model: model)
        await plan.choose(temp[name])
        return plan
    }

    private func page(_ name: String = "Projects") async -> Plan {
        let plan = Plan(model: model, reviewing: temp[name])
        await plan.look()
        return plan
    }

    private func item(_ name: String, in plan: Plan) throws -> Item {
        let items = (plan.rows + plan.exceptions).flatMap(\.entry.items) + plan.unlisted + plan.lists.flatMap(plan.entries).flatMap(\.items)
        return try #require(items.first { $0.name == name }, "\(name) is not in \(items.map(\.name))")
    }

    // MARK: ticks

    /// Nobody has to know what their projects are made of, or will be. Nothing happens before the button.
    @Test func allKindsAreTickedInAdvance() async throws {
        temp.folder("Projects/app/node_modules"); temp.folder("Projects/api/__pycache__"); temp.folder("Empty/src"); temp.file("Own/.icloudignore", "dist/\n"); temp.folder("Own/node_modules")
        let before = temp.snapshot(changeTimes: true), plan = await newFolder(), kinds = ["Web packages and build files", "Python packages and caches", "Terraform plug-ins"]
        #expect(plan.rows.map(\.entry.title) == kinds && plan.ticked == kinds && plan.action == "Remove 2 Items from iCloud" && plan.canConfirm)
        try plan.click("Web packages and build files")
        await plan.look()
        await plan.follow()
        #expect(plan.ticked == Array(kinds.dropFirst()) && plan.action == "Remove 1 Item from iCloud")   // what the user took away stays away
        let empty = await newFolder("Empty"), own = await newFolder("Own")
        #expect(empty.ticked == kinds && empty.action == "Add Folder" && empty.canConfirm)
        #expect(own.rows.map(\.entry.title) == ["dist"] + kinds && own.ticked == ["dist"] && temp.snapshot(changeTimes: true) == before)
    }

    /// The page looks again, for example because its window comes to the front, while it finds out that the list is gone.
    @Test func whatIsTickedInAdvanceIsNotLostWithALook() async throws {
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        model.setPaused(true)   // nobody tells the page
        unlink(temp["Projects/.icloudignore"])
        let plan = Plan(model: model, reviewing: temp["Projects"])
        var looks = 0, other: Task<Void, Never>?
        let watching = plan.$isBusy.sink { isBusy in
            looks += isBusy ? 1 : 0
            if looks == 2, other == nil { other = Task { await plan.look() } }
        }
        await plan.look()
        await other?.value
        #expect(looks > 2 && plan.lacksList && plan.ticked == ["node_modules"])
        withExtendedLifetime(watching) {}
    }

    /// The first look can take a while, and nobody has to wait for its end.
    @Test func whatIsChosenDuringTheFirstLookJoinsTheRest() async throws {
        temp.folder("Projects/build")
        let plan = Plan(model: model)
        var isChosen = false
        let watching = plan.$ticks.sink { ticks in
            guard ticks.changes != RuleChanges(), !isChosen else { return }
            isChosen = true
            Task { plan.keepOut([temp["Projects/build"]]) }
        }
        await plan.choose(temp["Projects"])
        #expect(plan.seen == nil && !plan.isBusy)   // that look was about other ticks
        await plan.catchUp()
        #expect(plan.ticked == ["Web packages and build files", "Python packages and caches", "Terraform plug-ins", "build"] && plan.action == "Remove 1 Item from iCloud")
        withExtendedLifetime(watching) {}
    }

    /// Whoever has a list without them may wonder whether they should be on it.
    @Test func aKindThatIsNotOnTheListSaysHowManyThereAre() async throws {
        temp.file("Projects/.icloudignore", "dist/\n.terraform/\n"); temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules"); temp.folder("Projects/b/.next")
        let plan = await newFolder()
        try #require(await wait { plan.found != nil })
        #expect(plan.rows.map(plan.amount) == ["", "", "3 here", ""])
        try plan.click("Web packages and build files")
        await plan.look()
        #expect(plan.rows.map(plan.amount)[2] == "0 bytes" && plan.action == "Remove 3 Items from iCloud")
        #expect(await plan.confirm())
        // Somebody takes them off the list again while the page is open, and once more before it is opened.
        let later = await page()
        #expect(later.rows.map(later.amount)[2] == "0 bytes")
        try #require(await wait { later.found != nil })
        temp.file("Projects/.icloudignore", ".terraform/\n"); temp.folder("Projects/c/node_modules")   // the old number is wrong now
        try #require(await wait { model.state == .attention })
        await later.follow()
        try #require(await wait { later.found != nil })
        #expect(later.rows.map(\.entry.title) == ["Terraform plug-ins", "dist", "Web packages and build files", "Python packages and caches"] && later.amount(of: later.rows[2]) == "4 here" && later.unlisted.count == 3)
        let another = await page()
        try #require(await wait { another.found != nil })
        #expect(another.amount(of: another.rows[2]) == "4 here")
        temp.folder("Projects/d/node_modules")   // while the user was at another window
        await another.follow()
        #expect(await wait { another.amount(of: another.rows[2]) == "5 here" })
    }

    /// Somebody else has taken a line off, and its things are still here. Or has added one for something that another list keeps out.
    @Test func nobodyIsToldThatThereIsNone() async throws {
        temp.folder("Projects/a/dist"); temp.folder("Projects/b/build"); temp.file("Projects/b/.icloudignore", "build/\n")
        try await world.add("Projects", rules: "dist/\n")
        try #require(await wait { model.itemCount == 2 })
        temp.file("Projects/.icloudignore", "build/\n*.tmp\n")
        try #require(await wait { model.state == .attention })
        let plan = await page()
        #expect(plan.rows.prefix(3).map { [$0.entry.title, plan.amount(of: $0)] } == [["build", ""], ["*.tmp", ""], ["dist", ""]])
        #expect(plan.unlisted.map(\.name) == ["a/dist"])
    }

    /// It keeps something in iCloud. What is out already comes back only with its own tick.
    @Test func anExceptionPutsNothingBack() async throws {
        temp.folder("Projects/a/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        let plan = await page()
        plan.add(["!/a/node_modules/"])
        await plan.look()
        #expect(plan.question == "Keep “a/node_modules” in iCloud?" && plan.action == "Keep in iCloud" && plan.returns.isEmpty)
        #expect(plan.consequence == ["Nothing changes in iCloud now. What is out already stays out until you take its tick away."])
        await plan.reset()
        plan.add(["!/b/node_modules/"])   // there is none
        await plan.look()
        #expect(plan.consequence == ["Nothing changes in iCloud now. New ones stay there."])
    }

    /// An exception for a name or a pattern is about more than what is there now.
    @Test func anExceptionForManyIsAboutNewOnesToo() async throws {
        temp.folder("Projects/dist")
        try await world.add("Projects", rules: "di*/\n!/dist/\n")
        let plan = await page()
        for (line, title) in [("!dist", "dist"), ("!*.m?", "!*.m?")] {   // the second one is shown as it is written
            plan.add([line])
            await plan.look()
            #expect(plan.question == "Keep “\(title)” in iCloud?" && plan.consequence == ["Nothing changes in iCloud now. New ones stay there."], "\(title)")
            await plan.reset()
        }
    }

    /// It is out because it is no folder, and not because of another list.
    @Test func anExceptionForFoldersIsNotAboutAFile() async throws {
        temp.file("Projects/out")
        try await world.add("Projects", rules: "out\n!out/\n")
        try #require(await wait { model.itemCount == 1 })
        let plan = await page()
        #expect(plan.exceptions.map(plan.words) == ["every folder with this name stays in iCloud"])
    }

    /// Also when one of them takes the place of an exception.
    @Test func aQuestionNamesAllThatWasTyped() async throws {
        try await world.add("Projects", rules: "node_modules/\n!dist/\n")
        let plan = await page()
        plan.add(["dist/", "build/"])
        await plan.look()
        #expect(plan.question == "Keep “dist” and “build” out of iCloud?" && plan.action == "Keep Out of iCloud")
    }

    /// The second click of a double click must not hit another line.
    @Test func noLineMovesWhenATickChanges() async throws {
        for folder in ["a/node_modules", "b/.venv", "c/dist", "c/build"] { temp.folder("Projects/" + folder) }
        temp.file("Projects/.icloudignore", "dist/\n.venv/\n__pycache__/\n")
        let plan = await newFolder()
        plan.add(["build/"]); plan.add(["build/", "dist/"])   // twice is once
        let titles = ["dist", "Python packages and caches", "build", "Web packages and build files", "Terraform plug-ins"]
        #expect(plan.rows.map(\.entry.title) == titles)
        for title in titles + titles.reversed() {
            try plan.click(title)
            #expect(plan.rows.map(\.entry.title) == titles)   // at once
            await plan.look()
            #expect(plan.rows.map(\.entry.title) == titles)   // and when its effect is known
        }
        #expect(plan.ticked == ["dist", "Python packages and caches", "build"] && plan.action == "Remove 3 Items from iCloud")
        #expect(plan.rows.map { $0.entry.items.map(\.name) } == [["c/dist"], ["b/.venv"], ["c/build"], ["a/node_modules"], []])   // each has kept what it is about
    }

    /// One wrong item among many must not spoil the rest.
    @Test func oneItemCanStayInICloud() async throws {
        temp.folder("Projects/app/node_modules/x/node_modules"); temp.file("Projects/app/node_modules/a", "12345"); temp.file("Projects/web/node_modules/a", "123")
        let plan = await newFolder(), item = try item("app/node_modules", in: plan)
        #expect(plan.canSet(item) && plan.isOn(item) && plan.amount(of: plan.rows[0]) == "8 bytes")
        plan.set(item, isOn: false)
        #expect(!plan.isOn(item) && !plan.canConfirm)   // until its effect is known
        await plan.look()
        #expect(plan.rows.first?.entry.items.map(\.name) == ["app/node_modules", "web/node_modules"] && plan.action == "Remove 1 Item from iCloud")
        #expect(plan.amount(of: plan.rows[0]) == "3 bytes")   // what stays in iCloud does not count
        plan.set(item, isOn: true)
        #expect(plan.isOn(item))
        await plan.look()
        #expect(plan.isOn(item) && plan.action == "Remove 2 Items from iCloud" && plan.exceptions.isEmpty)
        plan.set(item, isOn: false)
        await plan.look()
        #expect(!plan.isOn(item))
        #expect(await plan.confirm())
        #expect(list?.hasSuffix(".terraform/\n!/app/node_modules/**\n!/app/node_modules/\n") == true)
        #expect(temp.isUntouched("Projects/app/node_modules") && temp.isUntouched("Projects/app/node_modules/x/node_modules") && temp.isFenced("Projects/web/node_modules"))

        // It is still there, and has no tick.
        let later = await page()
        #expect(later.rows.first?.entry.items.map(\.name) == ["app/node_modules", "web/node_modules"] && !later.isOn(item) && later.exceptions.isEmpty && later.isOnlyInformation)
        for _ in 0..<2 {
            later.set(item, isOn: true)
            await later.look()
            #expect(later.isOn(item) && later.action == "Remove 1 Item from iCloud" && later.scan?.matched.map(\.name) == ["app/node_modules"])
            later.set(item, isOn: false)
            await later.look()
            #expect(!later.isOn(item) && later.isOnlyInformation)   // as if nothing had happened
        }
        later.set(item, isOn: true)
        await later.look()
        #expect(await later.confirm() && temp.isFenced("Projects/app/node_modules") && list?.contains("!") == false && later.isOn(item))
    }

    /// Whoever changes their mind leaves the list as it was.
    @Test func anExceptionGoesBackToItsPlace() async throws {
        temp.folder("Projects/a/node_modules")
        try await world.add("Projects", rules: "node_modules/\n!/a/node_modules/**\n!/a/node_modules/\ndist/\n")
        let plan = await page(), before = plan.rules
        for isOn in [true, false] {
            plan.set(try item("a/node_modules", in: plan), isOn: isOn)
            await plan.look()
            #expect((plan.rules == before) == !isOn && plan.hasChanges == isOn)
        }
    }

    /// An exception above the line that wins has no effect, so the item has its tick all the same.
    @Test func anExceptionThatDoesNotWorkIsWrittenAgain() async throws {
        temp.folder("Projects/a/dist")
        temp.file("Projects/.icloudignore", "!/a/dist/\ndist/\n")
        let plan = await newFolder(), item = try item("a/dist", in: plan)
        #expect(plan.isOn(item) && plan.scan?.matched.count == 1)
        plan.set(item, isOn: false)
        await plan.look()
        #expect(!plan.isOn(item) && plan.scan?.matched.isEmpty == true)
        #expect(await plan.confirm() && list == "!/a/dist/\ndist/\n!/a/dist/**\n!/a/dist/\n" && temp.isUntouched("Projects/a/dist"))
    }

    /// Wherever a line stands and whatever has happened before: it has the tick that the user gave it, and so has an item.
    @Test func aTickIsWhatTheUserMadeOfIt() async throws {
        temp.folder("Projects/a/dist"); temp.folder("Projects/b/lib/x/lib")
        func line(_ rule: String, in plan: Plan) throws -> Plan.Row { try #require((plan.rows + plan.exceptions).first { $0.entry.rules.contains(rule) }) }
        // An exception had won over this line. It was chosen again, and now it goes.
        temp.file("Projects/.icloudignore", "/a/dist/\n!/a/dist/**\n!/a/dist/\n")
        var plan = await newFolder()
        #expect(plan.keepOut([temp["Projects/a/dist"]]))
        await plan.look()
        #expect(try line("/a/dist/", in: plan).isOn && plan.scan?.matched.map(\.name) == ["a/dist"])
        plan.set(try line("/a/dist/", in: plan), isOn: false)
        await plan.look()
        #expect(plan.scan?.matched.isEmpty == true && plan.rules.isEmpty)
        // One of the two lines of an exception was there, above what was typed since.
        temp.file("Projects/.icloudignore", "!/a/dist/\n")
        plan = await newFolder()
        try plan.click("a/dist")
        plan.add(["dist/"])
        await plan.look()
        plan.set(try item("a/dist", in: plan), isOn: false)
        await plan.look()
        #expect(try !plan.isOn(item("a/dist", in: plan)) && plan.scan?.matched.isEmpty == true)
        #expect(plan.exceptions.isEmpty)   // the item says it already, also for the new one of the two lines
        // Both were there, above a line for many. Together they count again, also for what lies deeper.
        temp.file("Projects/.icloudignore", "!/b/lib/**\n!/b/lib/\ndist/\n")
        plan = await newFolder()
        try plan.click("b/lib")
        plan.add(["lib/"])
        await plan.look()
        plan.set(try item("b/lib", in: plan), isOn: false)
        await plan.look()
        #expect(plan.scan?.matched.map(\.name) == ["a/dist"] && plan.rules.suffix(3) == ["lib/", "!/b/lib/**", "!/b/lib/"])
        // Two lines for the same thing. Once more round, and all is as it was.
        temp.file("Projects/.icloudignore", "dist/\n/a/dist/\n")
        plan = await newFolder()
        plan.set(try line("/a/dist/", in: plan), isOn: false)
        await plan.look()
        plan.set(try item("a/dist", in: plan), isOn: false)
        await plan.look()
        plan.set(try line("/a/dist/", in: plan), isOn: true)
        await plan.look()
        #expect(try line("/a/dist/", in: plan).isOn && plan.scan?.matched.map(\.name) == ["a/dist"] && plan.rules == ["dist/", "/a/dist/"])
        // Half an exception, written by hand. It counts only together with the other half.
        temp.file("Projects/.icloudignore", "!/a/dist/**\n")
        plan = await newFolder()
        plan.add(["dist/"])
        await plan.look()
        #expect(try !line("!/a/dist/**", in: plan).isOn && plan.scan?.matched.map(\.name) == ["a/dist"])
        plan.set(try line("!/a/dist/**", in: plan), isOn: true)
        await plan.look()
        #expect(try line("!/a/dist/**", in: plan).isOn && plan.scan?.matched.isEmpty == true)
        // Somebody else has taken a line off that had no effect even before.
        try await world.add("Projects", rules: "/a/dist/\n!/a/dist/\n")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        temp.file("Projects/.icloudignore", "!/a/dist/\n")
        try #require(await wait { model.state == .attention })
        plan = await page()
        #expect(try line("/a/dist/", in: plan).news == .gone && !line("/a/dist/", in: plan).isOn)
        plan.set(try line("/a/dist/", in: plan), isOn: true)
        await plan.look()
        #expect(try line("/a/dist/", in: plan).isOn && plan.scan?.matched.map(\.name) == ["a/dist"])
    }

    /// Those that are not about one item below a line, and what nobody can find there any more.
    @Test func otherExceptionsAreListedApart() async throws {
        temp.folder("Projects/a/node_modules"); temp.file("Projects/keep.log"); temp.file("Projects/b.log")
        temp.file("Projects/.icloudignore", "node_modules/\n*.log\n!keep.log\n!/a/node_modules/**\n!/a/node_modules/\n!/gone/node_modules/**\n!/gone/node_modules/\n")
        let plan = await newFolder()
        #expect(plan.exceptions.map(\.entry.title) == ["keep.log", "gone/node_modules"] && plan.exceptions.allSatisfy(\.isOn))
        #expect(try !plan.isOn(item("a/node_modules", in: plan)) && plan.action == "Remove 1 Item from iCloud")
        try plan.click("keep.log")
        await plan.look()
        #expect(plan.exceptions.map(\.isOn) == [false, true] && plan.action == "Remove 2 Items from iCloud")
        #expect(await plan.confirm() && list == "node_modules/\n*.log\n!/a/node_modules/**\n!/a/node_modules/\n!/gone/node_modules/**\n!/gone/node_modules/\n")
    }

    /// The tick of an item is about it alone, the one of its line about all of them.
    @Test func theLineDecidesAboutAllItsItems() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules")
        let plan = await newFolder()
        for kind in ["Python packages and caches", "Terraform plug-ins"] { try plan.click(kind) }
        let before = plan.ticks, one = try item("a/node_modules", in: plan)
        plan.set(one, isOn: false)
        try plan.click("Web packages and build files")
        #expect(plan.isOn(one))
        await plan.look()
        #expect(plan.rules.isEmpty && plan.ticks.back.isEmpty && plan.ticked.isEmpty && !plan.canConfirm && plan.scan?.matched.isEmpty == true)
        try plan.click("Web packages and build files")
        await plan.look()
        #expect(plan.ticks == before && plan.isOn(one) && plan.action == "Remove 2 Items from iCloud")
        // The same for what is out already.
        #expect(await plan.confirm())
        let later = await page()
        later.set(one, isOn: false)
        try later.click("Web packages and build files"); try later.click("Web packages and build files")
        #expect(later.ticks == Plan.Ticks() && later.isOn(one))
    }

    /// A name with a line break would become two lines, and the second one a rule of its own.
    @Test func aNameThatFitsInNoLineIsRefused() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/a\n*/node_modules")
        let plan = await newFolder(), item = try item("a\n*/node_modules", in: plan), before = plan.ticks
        plan.set(item, isOn: false)
        #expect(plan.isOn(item) && plan.ticks == before && plan.message?.hasPrefix("No line can be written for the name") == true && plan.canConfirm)
    }

    /// The page starts a look after each click, and the last click counts.
    @Test func aClickDuringALookIsNotLost() async throws {
        for number in 0..<60 { temp.folder("Projects/\(number)/node_modules") }
        temp.file("Projects/.icloudignore", (0..<300).map { "*x\($0)*y/\n" }.joined())
        let plan = await newFolder(), look = Task { await plan.look() }
        #expect(await glimpse { plan.isBusy })
        try plan.click("Web packages and build files")
        #expect(await !look.value && plan.ticked.contains("Web packages and build files") && !plan.canConfirm)
        await plan.look()
        #expect(plan.ticked.contains("Web packages and build files") && plan.action == "Remove 60 Items from iCloud" && plan.canConfirm)
    }

    // MARK: back in iCloud

    @Test func oneItemGoesBackAndStaysThere() async throws {
        temp.folder("Projects/app/node_modules"); temp.folder("Projects/web/node_modules")
        try await world.add("Projects")
        let plan = await page(), item = try item("app/node_modules", in: plan)
        #expect(plan.isOnlyInformation && !plan.canConfirm && plan.isOut(item) && plan.canSet(item))
        plan.set(item, isOn: false)
        await plan.look()
        #expect(plan.action == "Put 1 Item Back in iCloud" && plan.returns.map(\.lines) == [["!/app/node_modules/**", "!/app/node_modules/"]] && plan.canConfirm)
        #expect(temp.isFenced("Projects/app/node_modules") && list == "node_modules/\n")   // nothing has happened yet
        #expect(await plan.confirm())
        #expect(temp.isUntouched("Projects/app/node_modules") && temp.isFenced("Projects/web/node_modules") && list == "node_modules/\n!/app/node_modules/**\n!/app/node_modules/\n")
        // The page goes on with what is there now.
        #expect(plan.isOnlyInformation && plan.done == nil && !plan.isOn(item) && plan.rows.first?.entry.items.map(\.name) == ["app/node_modules", "web/node_modules"])
        temp.folder("Projects/later/node_modules")
        try #require(await wait { temp.isFenced("Projects/later/node_modules") })
        #expect(temp.isUntouched("Projects/app/node_modules") && world.notices.isEmpty)
    }

    /// The user wanted it back, and then deleted it before pressing the button.
    @Test func whatIsGoneMeanwhileIsNotPutBack() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 2 })
        let plan = await page()
        plan.set(try item("a/node_modules", in: plan), isOn: false)
        await plan.look()
        #expect(plan.action == "Put 1 Item Back in iCloud" && plan.hasChanges)
        rmdir(temp["Projects/a/node_modules"])
        await plan.look()
        #expect(plan.returns.isEmpty && !plan.hasChanges)
    }

    /// Whoever takes a line away wants its items back.
    @Test func aLineGoesWithItsItems() async throws {
        for folder in ["a/dist", "b/dist", "c/node_modules"] { temp.folder("Projects/" + folder) }
        try await world.add("Projects", rules: "dist/\nnode_modules/\n")
        let plan = await page()
        try plan.click("dist")
        #expect(plan.rows.first?.entry.items.count == 2 && !plan.canConfirm)
        await plan.look()
        #expect(plan.rows.first?.entry.items.count == 2 && plan.returns.map(\.item.name) == ["a/dist", "b/dist"] && plan.returns.allSatisfy(\.lines.isEmpty))
        #expect(plan.action == "Put 2 Items Back in iCloud" && plan.unlisted.isEmpty)
        #expect(await plan.confirm())
        #expect(list == "node_modules/\n" && temp.isUntouched("Projects/a/dist") && temp.isUntouched("Projects/b/dist") && temp.isFenced("Projects/c/node_modules"))
        #expect(plan.rows.first?.entry.title == "node_modules" && plan.unlisted.isEmpty)
        try await Task.sleep(nanoseconds: 1_200_000_000)   // the watch has seen the new list
        #expect(temp.isUntouched("Projects/a/dist") && model.state == .normal && world.notices.isEmpty)
    }

    /// What another line matches as well stays out, and goes on below that one.
    @Test func whatAnotherLineMatchesStaysOut() async throws {
        temp.folder("Projects/a/dist"); temp.folder("Projects/b/dist")
        try await world.add("Projects", rules: "/a/dist/\ndist/\n")
        let plan = await page()
        #expect(plan.rows.prefix(2).map { $0.entry.items.map(\.name) } == [[], ["a/dist", "b/dist"]])   // the last one decides
        try plan.click("dist")
        await plan.look()
        #expect(plan.rows.prefix(2).map { $0.entry.items.map(\.name) } == [["a/dist"], ["b/dist"]] && plan.returns.map(\.item.name) == ["b/dist"])
    }

    @Test func outAndBackAtOnce() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/build")
        try await world.add("Projects")
        let plan = await page()
        plan.set(try item("a/node_modules", in: plan), isOn: false)
        plan.add(["build/"])
        await plan.look()
        #expect(plan.action == "Remove 1 Item, Put 1 Back")
        #expect(await plan.confirm())
        #expect(temp.isUntouched("Projects/a/node_modules") && temp.isFenced("Projects/b/build"))
        #expect(list == "node_modules/\nbuild/\n!/a/node_modules/**\n!/a/node_modules/\n")
    }

    @Test func cancelForgetsEverything() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/dist"); temp.folder("Projects/c/build")
        try await world.add("Projects", rules: "node_modules/\ndist/\n")
        let plan = await page(), rows = plan.rows
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        let before = temp.snapshot(changeTimes: true)
        plan.set(try item("a/node_modules", in: plan), isOn: false)
        try plan.click("dist"); try plan.click("Python packages and caches")
        plan.add(["build/"])
        await plan.look()
        #expect(plan.canConfirm && plan.rows != rows)
        await plan.reset()
        #expect(plan.ticks == Plan.Ticks() && plan.rows == rows && plan.isOnlyInformation && plan.message == nil && temp.snapshot(changeTimes: true) == before)
    }

    /// The next click may come before the page has looked.
    @Test func cancelCountsAtOnce() async throws {
        temp.folder("Projects/a/node_modules")
        try await world.add("Projects", rules: "node_modules/\n!/a/node_modules/**\n!/a/node_modules/\n")
        let plan = await page(), one = try item("a/node_modules", in: plan)
        plan.set(one, isOn: true)
        let cancel = Task { await plan.reset() }
        #expect(await Task { plan.isBusy && !plan.isOn(one) && !plan.hasChanges }.value)
        await cancel.value
    }

    /// Fenced once, but by a rule that is not there any more, or before the folder got its name.
    @Test func leftoversCanGoBack() async throws {
        try await world.add("Projects")
        temp.fence("Projects/old", at: "2026-01-01T00:00:00Z"); temp.fence("Projects/older", at: "2026-01-01T00:00:00Z")
        let plan = await page()
        #expect(plan.unlisted.map(\.name) == ["old", "older"] && plan.isOnlyInformation)
        plan.set(try item("old", in: plan), isOn: false)
        await plan.look()
        #expect(try plan.unlisted.map(\.name) == ["old", "older"] && plan.returns == [Plan.Return(item: item("old", in: plan), lines: [])])
        #expect(await plan.confirm())
        #expect(temp.isUntouched("Projects/old") && temp.isFenced("Projects/older") && list == "node_modules/\n" && plan.unlisted.map(\.name) == ["older"])
    }

    /// The button first does what the page says about the list. The exception belongs into that one, not into the list as it was.
    @Test(arguments: [("dist/\n", "node_modules", "dist/\nnode_modules/\n"), ("node_modules/\ndist/\n", nil, "node_modules/\ndist/\n"), (nil, nil, "node_modules/\n")])
    func oneItemGoesBackWhileTheListChanges(new: String?, click: String?, later: String) async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules")
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.items.count == 2 })
        if let new { temp.file("Projects/.icloudignore", new) } else { unlink(temp["Projects/.icloudignore"]) }
        try #require(await wait { model.state == .attention })
        let plan = await page()
        if let click { try plan.click(click); await plan.look() }   // somebody has taken it off, and it comes back
        plan.set(try item("a/node_modules", in: plan), isOn: false)
        await plan.look()
        #expect(plan.message == nil && plan.returns.map(\.lines) == [["!/a/node_modules/**", "!/a/node_modules/"]] && plan.action.hasSuffix("Put 1 Item Back in iCloud"))
        #expect(await plan.confirm() && plan.failures.isEmpty && temp.isUntouched("Projects/a/node_modules") && temp.isFenced("Projects/b/node_modules"))
        #expect(list?.hasSuffix(later + "!/a/node_modules/**\n!/a/node_modules/\n") == true && plan.isOnlyInformation)
    }

    @Test func whatIsGoneCannotGoBack() async throws {
        temp.folder("Projects/a/node_modules")
        try await world.add("Projects")
        let plan = await page(), item = try item("a/node_modules", in: plan)
        plan.set(item, isOn: false)
        rename(temp["Projects/a"], temp["moved"])
        await plan.look()
        #expect(plan.isOn(item) && plan.message == nil && plan.isOnlyInformation && plan.rows.first?.entry.items.isEmpty == true)
    }

    /// Some make one file of it and `.gitignore`. That one is not ours to change.
    @Test func aListThatIsAnotherFileTooIsNotChanged() async throws {
        temp.folder("Projects/a/node_modules")
        try await world.add("Projects")
        link(temp["Projects/.icloudignore"], temp["Projects/.gitignore"])
        let plan = await page(), item = try item("a/node_modules", in: plan)
        plan.set(item, isOn: false)
        await plan.look()
        #expect(plan.isOn(item) && plan.message?.contains("also has another name (hard link), such as .gitignore") == true)
        plan.add(["dist/"])
        await plan.look()
        #expect(await !plan.confirm() && plan.message?.hasPrefix("The list could not be saved") == true && list == "node_modules/\n")
    }

    // MARK: one question at a time

    /// On the page of every day a tick is a question, and nothing waits half done. While something about the folder itself is
    /// open, the ticks belong to that.
    @Test func aTickAsksAtOnceWhenAllIsWell() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("New/node_modules")
        try await world.add("Projects")
        let plan = await page(), item = try item("a/node_modules", in: plan)
        #expect(!plan.isAsking)
        plan.set(item, isOn: false)
        #expect(plan.isAsking && !plan.canConfirm)   // at once, although nobody knows its effect yet
        await plan.look()
        #expect(plan.isAsking && plan.canConfirm)
        await plan.reset()
        #expect(!plan.isAsking)
        let new = await newFolder("New")
        try new.click("Web packages and build files")
        #expect(!new.isAsking)
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n")
        try #require(await wait { model.state == .attention })
        await plan.follow()
        try plan.click("dist")
        #expect(!plan.isAsking && plan.hasChanges)
    }

    /// The watch takes out what matches. While iFence is paused, Resume is the answer, and no other button may do it in passing.
    @Test func whatOnlyWaitsForTheWatchIsNoQuestion() async throws {
        try await world.add("Projects")
        model.setPaused(true)
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/build")
        let plan = await page()
        #expect(plan.isOnlyInformation && !plan.canConfirm && plan.scan?.matched.map(\.name) == ["a/node_modules"])
        plan.keepOut([temp["Projects/b/build"]])
        await plan.look()
        #expect(plan.isAsking && plan.question == "Keep “b/build” out of iCloud?" && plan.action == "Remove 1 Item from iCloud" && plan.offered.map(\.name) == ["b/build"])
        #expect(await plan.confirm() && plan.result == "1 item, 0 bytes, is out of iCloud now. Finder still shows it in “Projects”, and that is the only copy." && plan.isOnlyInformation)
        #expect(temp.isFenced("Projects/b/build") && temp.isUntouched("Projects/a/node_modules"))
        // Nor does it leave with something that is not there yet, or with a line that goes.
        plan.add(["later/"])
        await plan.look()
        #expect(plan.question == "Keep “later” out of iCloud?" && plan.action == "Keep Out of iCloud" && plan.offered.isEmpty)
        #expect(plan.consequence.first == "There is nothing like this here yet. iFence is paused. New ones go to iCloud until you resume it.")
        #expect(await plan.confirm() && plan.result == "Saved." && temp.isUntouched("Projects/a/node_modules"))
        try plan.click("later")
        await plan.look()
        #expect(plan.action == "Take Off the List")
        #expect(await plan.confirm() && temp.isUntouched("Projects/a/node_modules"))
        model.setPaused(false)
        #expect(await wait { temp.isFenced("Projects/a/node_modules") })
    }

    /// Something that is on the list and still in iCloud, because iFence is paused or may not change it. Its line shows the exception for it, so
    /// that has no line of its own.
    @Test func whatWaitsIsAskedAboutByItsName() async throws {
        temp.folder("Projects/b/node_modules")
        try await world.add("Projects", rules: "node_modules/\n!/b/node_modules/**\n!/b/node_modules/\n")
        model.setPaused(true)
        temp.folder("Projects/a/node_modules"); chmod(temp["Projects/b/node_modules"], 0o500)
        defer { chmod(temp["Projects/b/node_modules"], 0o700) }
        let plan = await page()
        plan.set(try item("b/node_modules", in: plan), isOn: true)
        await plan.look()
        #expect(plan.question == "Keep “b/node_modules” out of iCloud?" && plan.action == "Keep Out of iCloud" && plan.consequence.first?.hasPrefix("“b/node_modules” cannot leave iCloud yet: no permission.") == true)
        await plan.reset()
        plan.set(try item("a/node_modules", in: plan), isOn: false)
        await plan.look()
        #expect(plan.isAsking && plan.question == "Keep “a/node_modules” in iCloud?" && plan.action == "Keep in iCloud" && plan.consequence == ["Nothing changes in iCloud now, and it stays there."])
        #expect(await plan.confirm() && plan.result == "Saved.")
        model.setPaused(false)
        temp.folder("Projects/c/node_modules")
        #expect(await wait { temp.isFenced("Projects/c/node_modules") } && temp.isUntouched("Projects/a/node_modules"))
    }

    @Test func everyTickHasItsOwnQuestion() async throws {
        for folder in ["a/node_modules", "b/node_modules", "c/.venv", "booking/build", "web/build"] { temp.folder("Projects/" + folder) }
        try await world.add("Projects", rules: "node_modules/\n*.log\n")
        try #require(await wait { model.itemCount == 2 })
        let plan = await page(), one = try item("a/node_modules", in: plan)
        func ask(_ change: () throws -> Void) async throws -> [String] {
            await plan.reset()
            try change()
            await plan.look()
            return [plan.question, plan.action]
        }
        #expect(try await ask { plan.set(one, isOn: false) } == ["Put “a/node_modules” back in iCloud?", "Put 1 Item Back in iCloud"])
        #expect(try await ask { try plan.click("node_modules") } == ["Put these back in iCloud?", "Put 2 Items Back in iCloud"])
        #expect(plan.consequence == ["iCloud uploads 2 items again, 0 bytes, and your other devices get them.", "New ones go to iCloud too."])
        #expect(try await ask { try plan.click("*.log") } == ["Take “*.log” off the list?", "Take Off the List"])
        #expect(plan.consequence == ["Nothing goes back to iCloud now. New ones go to iCloud, unless another line keeps them out."])
        #expect(try await ask { try plan.click("Python packages and caches") } == ["Keep “c/.venv” out of iCloud?", "Remove 1 Item from iCloud"])
        #expect(try await ask { try plan.click("Terraform plug-ins") } == ["Keep “.terraform” out of iCloud?", "Keep Out of iCloud"])
        #expect(plan.consequence == ["There is nothing like this here yet. When it turns up, it stays on this Mac only, as long as iFence is open."])
        #expect(try await ask { plan.keepOut([temp["Projects/booking/build"]]) } == ["Keep “booking/build” out of iCloud?", "Remove 1 Item from iCloud"])
        #expect(try await ask { plan.add(["build/"]) } == ["Keep these out of iCloud?", "Remove 2 Items from iCloud"])
        // One of them after all.
        plan.set(try item("web/build", in: plan), isOn: false)
        await plan.look()
        #expect(plan.question == "Keep these out of iCloud?" && plan.action == "Remove 1 Item from iCloud" && plan.offered.map(\.name) == ["booking/build", "web/build"])
        #expect(await plan.confirm() && temp.isFenced("Projects/booking/build") && temp.isUntouched("Projects/web/build") && !plan.isAsking)
        #expect(plan.result == "1 item, 0 bytes, is out of iCloud now. Finder still shows it in “Projects”, and that is the only copy.")
        // The way back for what has an exception.
        #expect(try await ask { plan.set(try item("web/build", in: plan), isOn: true) } == ["Keep “web/build” out of iCloud?", "Remove 1 Item from iCloud"] && plan.result == nil)
    }

    /// Each sentence beside the button is a promise, so they stand here as they are. What cannot be made again gets one more than packages.
    @Test func saysWhatTheButtonDoes() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules"); temp.file("Projects/photos.zip", "12345"); temp.file("Projects/films.zip", "123")
        let plan = await newFolder(), leaves = "Files stay on this Mac but disappear from iCloud and your other devices.", later = "New ones stay out too, as long as iFence is open."
        #expect(plan.consequence == [leaves, "People you share the folder with lose them too. You can put them back at any time.", later])
        for title in plan.ticked { try plan.click(title) }
        plan.keepOut([temp["Projects/photos.zip"]])
        await plan.look()
        #expect(plan.consequence == [leaves + " This Mac then has the only copy.", "People you share the folder with lose it too. You can put it back at any time.",
                                     "When an app saves it anew, it stays out too, as long as iFence is open."])
        plan.keepOut([temp["Projects/films.zip"]])
        await plan.look()
        #expect(await plan.confirm())
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        let added = await page()
        for name in ["photos.zip", "films.zip"] { added.set(try item(name, in: added), isOn: false) }
        await added.look()
        #expect(added.consequence == ["iCloud uploads 2 items again, 8 bytes, and your other devices get them."])
        added.set(try item("films.zip", in: added), isOn: true)
        await added.look()
        #expect(added.consequence == ["iCloud uploads “photos.zip” again, and your other devices get it."])
    }

    /// A link stays where it is, whatever anybody does. So no sentence says that something can leave later.
    @Test func whatNeverLeavesIsNothingToWaitFor() async throws {
        temp.folder("Shop/web"); temp.link("Shop/web/node_modules", to: "/nowhere")
        let new = await newFolder("Shop")
        #expect(new.leftAlone.map(\.reason) == [.link] && new.stuck.isEmpty && new.status.words.hasPrefix("Nothing in here has to leave iCloud now."))
    }

    /// Otherwise a folder would look safe although something in it still goes to iCloud.
    @Test func whatIsNotCompletelyOnThisMacIsNamed() async throws {
        temp.file("Shop/node_modules/.a.icloud"); temp.file("Shop/movie/.part.icloud"); temp.file("Shop/notes.txt")
        let new = await newFolder("Shop"), later = "Nothing can leave iCloud yet, see below. iFence keeps it out as soon as it can."
        #expect(!new.foundNothing && new.status.title == "Add “Shop”?" && new.status.words == later && new.stuck.map(\.name) == ["node_modules"])
        #expect(await new.confirm())
        try #require(await wait { world.folder("Shop")?.isKnown == true })
        let plan = await page("Shop")
        #expect(plan.status.sign == .good && plan.status.words == later)
        plan.keepOut([temp["Shop/movie"]])
        await plan.look()
        #expect(plan.isAsking && plan.action == "Keep Out of iCloud" && plan.consequence == ["“Shop/movie” cannot leave iCloud yet: not fully downloaded. Choose Download Now in Finder, and iFence keeps it out then."])
        plan.keepOut([temp["Shop/notes.txt"]])
        await plan.look()
        #expect(plan.action == "Remove 1 Item from iCloud" && plan.consequence.last == "“Shop/movie” cannot leave yet: not fully downloaded.")
        #expect(await plan.confirm() && temp.isFenced("Shop/notes.txt") && temp.isUntouched("Shop/movie") && temp.isUntouched("Shop/node_modules"))
        try #require(await wait { world.folder("Shop")?.items.count == 1 })
        #expect(plan.status.words == ", is kept out of iCloud. Not everything can leave yet, see below." && plan.stuck.map(\.name) == ["movie", "node_modules"])
        unlink(temp["Shop/movie/.part.icloud"]); temp.file("Shop/movie/part")   // the user has downloaded it
        #expect(await wait { temp.isFenced("Shop/movie") })
    }

    /// Another Mac or an editor, while the user is about to answer. Both changes are in the new list, and nobody has read it yet.
    @Test func whatSomebodyElseSavesIsKept() async throws {
        temp.folder("Projects/dist"); temp.folder("Projects/tmp")
        try await world.add("Projects")
        let plan = await page()
        plan.add(["dist/"])
        await plan.look()
        #expect(plan.isAsking && plan.canConfirm && plan.action == "Remove 1 Item from iCloud")
        temp.file("Projects/.icloudignore", "node_modules/\ntmp/\n")
        #expect(await !plan.confirm())
        #expect(!plan.isAsking && plan.message == "The list was changed in the meantime. Please check it again." && plan.action == "Accept and Remove 2 Items from iCloud" && !plan.canConfirm)
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm())
        #expect(list == "node_modules/\ntmp/\ndist/\n" && temp.isFenced("Projects/tmp") && temp.isFenced("Projects/dist"))
    }

    /// Several lines can be about the same thing, and then the sentences for one alone are wrong.
    @Test func saysWhatOtherLinesDo() async throws {
        temp.folder("Projects/a/dist"); temp.file("Projects/dist", "a file")
        try await world.add("Projects", rules: "dist/\n")
        try #require(await wait { temp.isFenced("Projects/a/dist") })
        let plan = await page()
        unlink(temp["Projects/dist"])
        plan.add(["*ist"])
        await plan.look()
        #expect(plan.action == "Keep Out of iCloud" && plan.consequence == ["Nothing leaves iCloud now. When another one turns up, it stays on this Mac only, as long as iFence is open."])
        #expect(await plan.confirm())
        try plan.click("dist")
        await plan.look()
        #expect(plan.action == "Take Off the List" && plan.returns.isEmpty && plan.consequence == ["Nothing goes back to iCloud now. New ones go to iCloud, unless another line keeps them out."])
    }

    // MARK: lists of others

    /// Whoever did not change the list has a way to say no.
    @Test func theListOfBeforeIsOneClickAway() async throws {
        temp.folder("Projects/a/dist"); temp.file("Projects/b.zip"); temp.folder("Projects/c/.venv")
        try await world.add("Projects", rules: "dist/\nnode_modules/\n!/c/dist/**\n!/c/dist/\n")
        temp.file("Projects/.icloudignore", "node_modules/\n*.zip\n.venv/\n__pycache__/\n")
        let plan = await page()
        #expect(plan.canUndoNews && plan.action == "Accept and Remove 2 Items from iCloud")
        #expect(await plan.undoNews())
        #expect(!plan.canUndoNews && plan.ticked == ["node_modules", "dist"] && plan.scan?.matched.isEmpty == true && plan.action == "Save")
        #expect(await plan.confirm())
        #expect(RuleFile.load(from: temp["Projects"])?.ruleTexts == ["node_modules/", "dist/", "!/c/dist/**", "!/c/dist/"])
        #expect(temp.isFenced("Projects/a/dist") && temp.isUntouched("Projects/b.zip") && plan.isOnlyInformation && !plan.canUndoNews)
    }

    /// One click must not say yes to anything that the user has not said yes to before.
    @Test(arguments: ["own tick", "list that is gone", "list that is only in iCloud", "item", "own item"]) func undoingLeavesTheRestToTheUser(other: String) async throws {
        temp.file("Projects/web/.icloudignore", "tmp/\n!/keep/\n")
        if other == "own item" { temp.folder("Projects/node_modules") }
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        let plan = await page()
        if other == "own tick" { plan.add(["build/"]); await plan.look() }
        if other == "own item" { plan.set(try item("node_modules", in: plan), isOn: false); await plan.look() }
        temp.file("Projects/.icloudignore", "node_modules/\n*.zip\n")
        if other == "item" { temp.folder("Projects/a/node_modules") }
        if other == "list that is gone" { unlink(temp["Projects/web/.icloudignore"]) }
        if other == "list that is only in iCloud" { temp.evict("Projects/web/.icloudignore") }
        try #require(await wait { model.state == .attention })
        await plan.follow()
        #expect(plan.canUndoNews)
        #expect(await !plan.undoNews())
        #expect(!plan.canUndoNews && list == "node_modules/\n*.zip\n" && model.state == .attention)   // the page asks for the rest
    }

    /// The last matching line wins, and the line that comes back is the last one.
    @Test(arguments: [true, false]) func exceptionsStayInForceWhenALineComesBack(byUndo: Bool) async throws {
        temp.file("Projects/a.log")
        try await world.add("Projects", rules: "*.log\n!keep.log\n*.tmp\n")
        try #require(await wait { temp.isFenced("Projects/a.log") })
        temp.file("Projects/.icloudignore", "!keep.log\n*.tmp\n")
        let plan = await page()
        if byUndo { #expect(await plan.undoNews()) } else { try plan.click("*.log"); await plan.look() }
        #expect(plan.exceptions.map(\.isOn) == [true] && plan.rows.first { $0.entry.title == "*.log" }?.isOn == true)
        #expect(await plan.confirm() && list == "!keep.log\n*.tmp\n*.log\n!keep.log\n")
        temp.file("Projects/b.log"); temp.file("Projects/keep.log")
        #expect(await wait { temp.isFenced("Projects/b.log") } && temp.isUntouched("Projects/keep.log"))
    }

    /// Whoever takes the tick away again is where they were.
    @Test func aLineThatCameBackCanGoAgain() async throws {
        try await world.add("Projects", rules: "*.log\n!keep.log\n*.tmp\n")
        temp.file("Projects/.icloudignore", "!keep.log\n*.log\n*.tmp\n")
        let plan = await page()
        #expect(plan.exceptions.map(\.isOn) == [false] && !plan.hasChanges)
        for isOn in [true, false] {
            try plan.click("keep.log")
            #expect(plan.exceptions.map(\.isOn) == [isOn])   // at once
            await plan.look()
            #expect(plan.exceptions.map(\.isOn) == [isOn] && plan.hasChanges == isOn && plan.rules.count == (isOn ? 4 : 3))
        }
    }

    /// Sorted by an editor, or with a line once more at the end. The page must not promise what the list does not do any more.
    @Test(arguments: ["!keep.log\n*.log\n", "*.log\n!keep.log\n*.log\n"]) func anExceptionThatHasLostIsNews(changed: String) async throws {
        try await world.add("Projects", rules: "*.log\n!keep.log\n")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        temp.file("Projects/.icloudignore", changed)
        try #require(await wait { model.state == .attention })
        let plan = await page()
        #expect(plan.exceptions.map(\.news) == [.gone] && plan.exceptions.map(\.isOn) == [false] && plan.canUndoNews && plan.action == "Accept the Changes")
        #expect(await plan.undoNews())
        #expect(await plan.confirm() && list == changed + "!keep.log\n")
        temp.file("Projects/keep.log"); temp.file("Projects/b.log")
        #expect(await wait { temp.isFenced("Projects/b.log") } && temp.isUntouched("Projects/keep.log"))
        #expect(plan.exceptions.map(\.isOn) == [true])
        // Whoever is fine with it reads the truth afterwards, and can still change it.
        temp.file("Projects/.icloudignore", "!keep.log\n*.log\n"); unlink(temp["Projects/keep.log"])
        try #require(await wait { model.state == .attention })
        await plan.follow()
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm() && plan.isOnlyInformation && plan.exceptions.map(\.isOn) == [false] && plan.exceptions.map(\.news) == [nil])
        try plan.click("keep.log")
        await plan.look()
        #expect(await wait { plan.isAsking } && plan.question == "Keep “keep.log” in iCloud?" && plan.action == "Keep in iCloud" && plan.exceptions.map(\.isOn) == [true])
        #expect(plan.consequence == ["Nothing changes in iCloud now. New ones stay there."])
        #expect(await plan.confirm() && list == "!keep.log\n*.log\n!keep.log\n")
    }

    /// A new folder can come with such a list as well.
    @Test func anExceptionWithoutEffectIsNoPromise() async throws {
        temp.file("Projects/.icloudignore", "!keep.log\n*.log\n!*.md\nbuild/\n!/a/build/\n"); temp.file("Projects/b.log")
        let plan = await newFolder()
        #expect(plan.exceptions.map(\.entry.title) == ["keep.log", "*.md", "a/build"] && plan.exceptions.map(\.isOn) == [false, true, true])
        #expect(plan.exceptions.allSatisfy { $0.news == nil } && !plan.hasChanges && plan.changed.isEmpty)
        #expect(plan.exceptions.map(plan.words) == ["another line on the list wins over it", "everything that ends like this stays in iCloud", "only this folder stays in iCloud"])
        try plan.click("*.md")
        await plan.look()
        #expect(plan.exceptions.map(plan.words) == ["another line on the list wins over it", "no exception any more", "only this folder stays in iCloud"])
    }

    /// Whoever puts something back on another Mac adds an exception here. When that one goes, its things can still be out of iCloud on this Mac.
    @Test func saysWhatBecomesOfThingsWithoutTheirException() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/dist"); temp.file("Projects/c.log")
        try await world.add("Projects", rules: "node_modules/\ndist/\n*.log\n")
        try #require(await wait { model.itemCount == 3 })
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n*.log\n!/a/node_modules/**\n!/a/node_modules/\n!dist/\n!*.log\n!/d/node_modules/\n!*.tmp\n")
        try #require(await wait { model.state == .attention })
        let plan = await page()
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm() && plan.unlisted.count == 3)
        #expect(plan.exceptions.first { $0.entry.title == "dist" }.map(plan.words) == "1 of them is still out of iCloud, see below")
        for (title, words) in [("a/node_modules", "When it is made again, it"), ("dist", "When another one turns up, it"), ("*.log", "When another one turns up, it"), ("d/node_modules", "When it turns up, it")] {
            let row = try #require(plan.exceptions.first { $0.entry.title == title })
            plan.set(row, isOn: false)
            await plan.look()
            #expect(plan.question == "Keep “\(title)” out of iCloud?" && plan.action == "Keep Out of iCloud" && plan.offered.isEmpty)
            #expect(plan.consequence == ["Nothing leaves iCloud now. \(words) stays on this Mac only, as long as iFence is open."], "\(title)")
            await plan.reset()
        }
        // Nobody knows what a pattern can be about, so there is no promise.
        plan.set(try #require(plan.exceptions.first { $0.entry.title == "*.tmp" }), isOn: false)
        await plan.look()
        #expect(plan.question == "Take “*.tmp” off the list?" && plan.action == "Take Off the List")
        #expect(plan.consequence == ["Nothing goes back to iCloud now. New ones go to iCloud, unless another line keeps them out."])
    }

    /// The line that an exception was made for can have gone. Its tick means the same as any other: only on this Mac.
    @Test func whatHadAnExceptionLeavesWithoutItsLineToo() async throws {
        temp.folder("Projects/b/.next"); temp.file("Projects/a/keep.log")
        try await world.add("Projects", rules: "node_modules/\n!/b/.next/**\n!/b/.next/\n!keep.log\n!/c/node_modules/**\n!/c/node_modules/\n!/d/.next/\n!\\#x\n!#y\n!!z\n")
        let plan = await page(), before = plan.rules
        func tick(_ title: String, isOn: Bool = false) async throws {
            plan.set(try #require(plan.exceptions.first { $0.entry.title == title }, "\(title)"), isOn: isOn)
            await plan.look()
        }
        for (title, name, line) in [("b/.next", "b/.next", "/b/.next/"), ("keep.log", "a/keep.log", "keep.log")] {
            try await tick(title)
            #expect(plan.question == "Keep “\(name)” out of iCloud?" && plan.action == "Remove 1 Item from iCloud" && plan.leaving.map(\.name) == [name], "\(title)")
            #expect(plan.rules.contains(line), "\(title)")
            await plan.reset()
        }
        // There is none of it now, so its line stands where it stood. And back.
        for (title, line) in [("d/.next", "/d/.next/"), ("#x", "\\#x")] {
            try await tick(title)
            #expect(plan.question == "Keep “\(title)” out of iCloud?" && plan.action == "Keep Out of iCloud" && plan.rules.contains(line), "\(title)")
            try await tick(title, isOn: true)
            #expect(!plan.hasChanges && plan.rules == before && plan.rows.allSatisfy { $0.entry.title != title }, "\(title)")
        }
        // Another line is about this one.
        try await tick("c/node_modules")
        #expect(plan.question == "Keep “c/node_modules” out of iCloud?" && plan.rules == before.filter { !$0.hasPrefix("!/c/") })
        await plan.reset()
        // Without the "!", one would be a remark, and the other one an exception.
        for title in ["#y", "!z"] {
            try await tick(title)
            #expect(plan.question == "Take “\(title)” off the list?" && plan.action == "Take Off the List" && plan.rules == before.filter { $0 != "!" + title }, "\(title)")
            await plan.reset()
        }
        // Whoever takes the line off as well does not want anything out any more.
        try await tick("c/node_modules")
        try plan.click("node_modules")
        await plan.look()
        #expect(plan.question == "Take “node_modules” and “c/node_modules” off the list?" && plan.action == "Take Off the List")
        await plan.reset()
        try await tick("b/.next")
        #expect(await plan.confirm() && temp.isFenced("Projects/b/.next") && temp.isUntouched("Projects/a/keep.log"))
    }

    /// The last word counts, also between a line and an exception for all of the same name.
    @Test func aLineThatItsExceptionTakesAllOfHasNoTick() async throws {
        temp.folder("Projects/a/dist")
        try await world.add("Projects", rules: "dist/\n!dist/\n")
        let plan = await page()
        #expect(plan.rows.first?.entry.title == "dist" && plan.rows.first?.isOn == false && plan.rows.first.map(plan.words) == "another line on the list wins over it")
        try plan.click("dist")
        await plan.look()
        #expect(plan.question == "Keep “a/dist” out of iCloud?" && plan.rows.first?.isOn == true)
        #expect(await plan.confirm() && temp.isFenced("Projects/a/dist") && list == "dist/\n")
    }

    /// An exception for folders leaves the line in force for files. Whoever types the name wants all of it out.
    @Test func aNameIsMoreThanWhatItsLineIsStillAbout() async throws {
        temp.folder("Projects/dist")
        try await world.add("Projects", rules: "dist\n!dist/\n")
        let plan = await page()
        plan.add(["dist"])
        await plan.look()
        #expect(plan.question == "Keep “dist” out of iCloud?" && plan.leaving.map(\.name) == ["dist"] && plan.rules == ["dist"])
    }

    /// Everybody writes that once, in a `.gitignore` too: something in a folder that is out as a whole cannot stay in iCloud.
    @Test func nothingStaysInICloudFromAFolderThatIsOut() async throws {
        temp.folder("Projects/build/keep")
        try await world.add("Projects", rules: "build/\n!/build/keep/\n")
        try #require(await wait { temp.isFenced("Projects/build") })
        let plan = await page(), row = try #require(plan.exceptions.first)
        #expect(plan.exceptions.map(plan.words) == ["another line on the list wins over it"] && !row.isOn)
        plan.set(row, isOn: true)
        #expect(plan.message == "“build/keep” lies in “build”, and that whole folder stays out of iCloud." && !plan.isAsking && plan.ticks == Plan.Ticks())
        try plan.click("build")
        await plan.look()
        #expect(plan.message == nil && plan.question == "Put “build” back in iCloud?")
    }

    /// The line that the exception was made for has no effect any more, so its tick needs a line of its own.
    @Test func anExceptionForAllOfTheNameIsNoReasonToStay() async throws {
        temp.folder("Projects/a/build")
        try await world.add("Projects", rules: "build/\n!/a/build/**\n!/a/build/\n!build/\n")
        let plan = await page()
        try plan.click("a/build")
        await plan.look()
        #expect(plan.question == "Keep “a/build” out of iCloud?" && plan.action == "Remove 1 Item from iCloud")
        #expect(await plan.confirm() && temp.isFenced("Projects/a/build") && list == "build/\n!build/\n/a/build/\n")
    }

    /// They had been put back in iCloud. Whoever takes both out again reads the names of both.
    @Test func whatWasPutBackIsNamedWhenItLeavesAgain() async throws {
        for name in ["a", "b", "c"] { temp.folder("Projects/\(name)/dist") }
        try await world.add("Projects", rules: "dist/\n!/a/dist/**\n!/a/dist/\n!/b/dist/**\n!/b/dist/\n")
        try #require(await wait { temp.isFenced("Projects/c/dist") })
        let plan = await page()
        for name in ["a/dist", "b/dist"] { plan.set(try item(name, in: plan), isOn: true); await plan.look() }
        #expect(plan.question == "Keep these out of iCloud?" && plan.offered.map(\.name).sorted() == ["a/dist", "b/dist"] && plan.action == "Remove 2 Items from iCloud")
        #expect(await plan.confirm() && list == "dist/\n" && ["a", "b", "c"].allSatisfy { temp.isFenced("Projects/\($0)/dist") })
    }

    /// Its list has gone, and the user is about to write a new one, when iCloud brings another list for a folder in it. Without a
    /// watch, nobody remembers that there was one.
    @Test func whatWasTickedForAMissingListStays() async throws {
        temp.folder("Projects/build")
        try await world.add("Projects")
        try #require(await wait { model.state == .normal })
        model.setPaused(true)
        unlink(temp["Projects/.icloudignore"]); model.refresh()
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        let plan = await page()
        plan.add(["build/"])
        await plan.look()
        #expect(plan.lacksList && plan.rules.contains("build/"))
        temp.file("Projects/web/.icloudignore", "tmp/\n"); model.refresh()
        try #require(await wait { world.folder("Projects")?.problem != .noRules })
        await plan.follow()
        #expect(plan.lacksList && plan.rules.contains("build/") && plan.leaving.map(\.name) == ["build"])
    }

    /// Such a list is about files only. The tick for a folder has to count nevertheless.
    @Test(arguments: ["*.tmp\n!*/\n", "*.tmp\ndist/\n!*/\n"]) func aTickCountsBelowAnExceptionForAllFolders(rules: String) async throws {
        temp.folder("Projects/a/dist")
        try await world.add("Projects", rules: rules)
        let plan = await page()
        if rules.contains("dist") { try plan.click("dist") } else { plan.add(["dist/"]) }
        await plan.look()
        let row = try #require(plan.rows.first { $0.entry.title == "dist" })
        #expect(row.isOn && !row.isIdle && plan.question == "Keep “a/dist” out of iCloud?")
        #expect(await plan.confirm() && temp.isFenced("Projects/a/dist") && list == rules + "dist/\n")
    }

    /// Whoever writes a list in the folder further down does not have to know what stands in the one above.
    @Test func anExceptionDoesNotCountAgainstAListFurtherDown() async throws {
        temp.folder("Projects/b/dist")
        try await world.add("Projects", rules: "dist/\n!/b/dist/**\n!/b/dist/\n")
        temp.file("Projects/b/.icloudignore", "dist/\n")
        try #require(await wait { model.state == .attention })
        let plan = await page()
        #expect(plan.leaving.map(\.name) == ["b/dist"] && plan.exceptions.map(plan.words) == ["a list further down wins over it"])
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm() && temp.isFenced("Projects/b/dist") && plan.exceptions.map(plan.words) == ["a list further down wins over it"])
        plan.set(try item("b/dist", in: plan), isOn: false)
        await plan.look()
        #expect(plan.returns.count == 1 && plan.exceptions.map(plan.words) == ["stays in iCloud"])
    }

    /// What was put back once, and then taken out again by a line of its own. Without that line, the exception counts again.
    @Test(arguments: ["!/a/dist/**\n!/a/dist/\n", "!/a/dist/\n"]) func whatHadALineOfItsOwnGoesBackToItsException(exception: String) async throws {
        temp.folder("Projects/a/dist/x")
        try await world.add("Projects", rules: "dist/\n" + exception + "/a/dist/\n")
        try #require(await wait { temp.isFenced("Projects/a/dist") })
        let plan = await page()
        try plan.click("a/dist")
        await plan.look()
        #expect(plan.question == "Put “a/dist” back in iCloud?" && (plan.addition == nil) == exception.contains("**"))
        #expect(await plan.confirm() && plan.failures.isEmpty && temp.isUntouched("Projects/a/dist"))
        #expect(list == "dist/\n" + exception + (exception.contains("**") ? "" : "!/a/dist/**\n!/a/dist/\n"))
    }

    /// An exception for all that lies in a folder can keep something in iCloud that is not on the page.
    @Test func whatAnExceptionHidesIsNotDenied() async throws {
        temp.folder("Projects/b/.venv")
        try await world.add("Projects", rules: "node_modules/\n!/b/**\n")
        let plan = await page()
        try plan.click("Python packages and caches")
        await plan.look()
        #expect(plan.offered.isEmpty && plan.consequence == ["Nothing leaves iCloud now. When it turns up, it stays on this Mac only, as long as iFence is open."])
    }

    /// Whoever wants to know how it is done reads what is written on the disk, and nothing about a list that stays as it is.
    @Test func saysWhatIsWritten() async throws {
        temp.folder("Projects/node_modules"); temp.file("Work/.icloudignore", "dist/\n"); temp.folder("Work/dist")
        let new = await newFolder(), known = await newFolder("Work"), mark = "What stays out gets a mark that macOS knows: com.apple.fileprovider.ignore#P"
        #expect(new.addition?.words == "Nothing is moved or renamed. iFence saves the list in “Projects”.")
        #expect(new.addition?.lines == mark + "\nIn the file .icloudignore:\nnode_modules/\n.next/\n.venv/\n__pycache__/\n.terraform/")
        #expect(known.addition?.words == "Nothing is moved or renamed." && known.addition?.lines == mark)
        try known.click("Web packages and build files")
        await known.look()
        #expect(known.addition?.words == "Nothing is moved or renamed. iFence saves the list in “Work”." && known.addition?.lines == mark + "\nIn the file .icloudignore:\ndist/\nnode_modules/\n.next/")
    }

    /// The lowest list on the way to an item wins, so that one gets the exception. The user reads which file is changed.
    @Test func saysWhichListAnExceptionGoesTo() async throws {
        temp.file("Projects/web/.icloudignore", "*.tmp\n"); temp.folder("Projects/web/dist"); temp.folder("Projects/api/dist"); temp.folder("Projects/dist")
        try await world.add("Projects", rules: "dist/\n")
        let plan = await page()
        func putBack(_ name: String) async throws -> (words: String, lines: String)? {
            plan.set(try item(name, in: plan), isOn: false)
            await plan.look()
            return plan.addition
        }
        let one = try await putBack("web/dist")
        #expect(one?.words == "So that it stays there, iFence adds an exception to the list in “web”." && one?.lines == "In the file web/.icloudignore:\n!/dist/**\n!/dist/")
        let two = try await putBack("api/dist")
        #expect(two?.words == "So that they stay there, iFence adds exceptions to the lists in “Projects” and “web”.")
        #expect(two?.lines == "In the file .icloudignore:\n!/api/dist/**\n!/api/dist/\n\nIn the file web/.icloudignore:\n!/dist/**\n!/dist/")
        await plan.reset()
        #expect(try await putBack("api/dist")?.words == "So that it stays there, iFence adds an exception to the list in “Projects”.")
        #expect(try await putBack("dist")?.words == "So that they stay there, iFence adds exceptions to the list in “Projects”.")
    }

    /// Its exception is one for everything in it, and iFence does not look in there again.
    @Test func saysWhatGoesAlongWithAFolder() async throws {
        temp.folder("Projects/packages/app/node_modules"); temp.folder("Projects/web/node_modules"); temp.file("Projects/a.log")
        try await world.add("Projects", rules: "packages/\nnode_modules/\n*.log\n")
        let plan = await page(), words = "Everything in “packages” goes along, also node_modules and the like. iFence keeps nothing out in there from then on."
        plan.set(try item("packages", in: plan), isOn: false)
        await plan.look()
        #expect(plan.consequence.contains(words))
        for name in ["web/node_modules", "a.log"] {
            await plan.reset()
            plan.set(try item(name, in: plan), isOn: false)
            await plan.look()
            #expect(plan.returns.count == 1 && !plan.consequence.joined().contains("goes along"))
        }
        await plan.reset()
        try plan.click("packages")   // the line itself goes, and no exception is needed
        await plan.look()
        #expect(plan.returns.map(\.item.name) == ["packages"] && !plan.consequence.joined().contains("goes along"))
    }

    /// The button says yes to them as well, and they stand at the end of the page.
    @Test func listsFurtherDownAreNamedBesideTheButton() async throws {
        temp.folder("Projects/node_modules"); temp.file("Projects/website/.icloudignore", "dist/\n"); temp.file("Projects/empty/.icloudignore", "# remark\n")
        let plan = await newFolder()
        #expect(plan.consequence.last == "The list in “website” counts as well, see above.")
        for name in ["api", "shop", "zoo"] { temp.file("Projects/\(name)/.icloudignore", "dist/\n") }
        await plan.look()
        #expect(plan.consequence.last == "The lists in “api” and 3 other folders count as well, see above.")
        #expect(await plan.confirm())
        temp.file("Projects/.icloudignore", "build/\n")
        try #require(await wait { model.state == .attention })
        let later = await page()
        #expect(later.canConfirm && !later.consequence.joined().contains("as well, see above"))
    }

    /// One without exceptions has kept nothing in iCloud, so there is nothing to ask when it goes.
    @Test func aListWithoutExceptionsMayGo() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        let plan = await page()
        #expect(plan.lists.count == 1 && plan.isOnlyInformation)
        unlink(temp["Projects/web/.icloudignore"])
        await plan.look()
        #expect(plan.lists.isEmpty && plan.gone.isEmpty && plan.isOnlyInformation)
    }

    /// The app has withdrawn the yes to the list above, because nobody has seen what that does now. The page says why.
    @Test func aListFurtherDownThatIsGoneIsNamed() async throws {
        temp.file("Projects/web/.icloudignore", "!node_modules/\n"); temp.folder("Projects/web/node_modules")
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        unlink(temp["Projects/web/.icloudignore"])
        try #require(await wait { model.state == .attention && !world.notices.isEmpty })
        #expect(world.notices.map(\.title) == ["Please check the list of “Projects” again"])
        let plan = await page()
        #expect(plan.status.title == "The list in “web” is gone" && plan.status.words.hasSuffix("Until you decide, new items go to iCloud.") && plan.status.words.contains("kept something in iCloud") && plan.acceptsNews && !plan.canUndoNews)
        #expect(plan.gone.map(\.name) == ["web"] && plan.gone.flatMap(\.entries).map(\.title) == ["node_modules"] && plan.action == "Accept and Remove 1 Item from iCloud")
        #expect(await plan.confirm() && temp.isFenced("Projects/web/node_modules") && plan.isOnlyInformation && plan.gone.isEmpty)
        try #require(await wait { model.state == .normal })
        #expect(!model.approvedRules.keys.contains(temp["Projects/web/.icloudignore"]))
    }

    /// By an editor that writes a new file each time, or after `ifence undo`. Nothing on it is new, and the page must not claim that.
    @Test func aListThatWasOnlySavedAgainSaysSo() async throws {
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        let open = await page()
        unlink(temp["Projects/.icloudignore"]); temp.file("Projects/.icloudignore", "node_modules/\n")
        try #require(await wait { model.state == .attention && !world.notices.isEmpty })
        await open.follow()
        #expect(open.message == "The list was saved again in the meantime. Please check it.")
        let plan = await page()
        #expect(plan.status.title == "Please check the list of “Projects” again" && plan.status.words.hasPrefix("It says the same as before. Only its file has changed, so iFence asks once more. Until you decide") && !plan.acceptsNews && plan.action == "Use This List")
        #expect(world.notices.map(\.title) == ["Please check the list of “Projects” again"])
    }

    /// The others in the folder go on.
    @Test func aListFurtherDownStopsOnlyItsOwnFolder() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        temp.file("Projects/web/.icloudignore", "dist/\ntmp/\n")
        try #require(await wait { model.state == .attention })
        let plan = await page()
        #expect(plan.status.title == "A list in “Projects” was changed" && plan.status.words.hasSuffix("iFence waits for you. Until you decide, new items in there go to iCloud."))
        temp.evict("Projects/web/.icloudignore")
        await plan.follow()
        try #require(await wait { world.folder("Projects")?.canReview == false })
        #expect(plan.status.title == "A list in “Projects” cannot be read" && plan.status.words.contains("Until it can be read, new items in there go to iCloud."))
        temp.folder("Projects/api/node_modules"); temp.folder("Projects/web/node_modules")
        #expect(await wait { temp.isFenced("Projects/api/node_modules") } && temp.isUntouched("Projects/web/node_modules"))
        // Yes to another list is no yes to the one that nobody can read, not even until the next look.
        var waiting: Set<Int> = []
        let listening = model.$folders.sink { waiting.insert($0[0].review.count) }
        defer { listening.cancel() }
        plan.add(["build/"])
        await plan.look()
        #expect(await plan.confirm() && waiting == [1])
    }

    /// A look through a big folder takes seconds. Until the one after the button was done, the page asked again for what the user had just agreed to.
    @Test func whatWasAgreedToIsNotAskedAgain() async throws {
        for i in 1...200 { temp.folder("Projects/\(i)/node_modules") }
        temp.folder("Projects/web/dist")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 200 })
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n")
        try #require(await wait { model.state == .attention })
        let plan = await page()
        /// What the page says while the button is at work, and how much the menu bar counts.
        func said() async -> [String] {
            var all: [String] = []
            let listening = Publishers.Merge(plan.objectWillChange, model.objectWillChange).sink { _ in
                Task { @MainActor in   // when the change is there
                    let now = "\(plan.status.title), \(model.itemCount)"
                    if all.last != now { all.append(now) }
                }
            }
            defer { listening.cancel() }
            return await plan.confirm() ? all : []
        }
        try #require(await wait { plan.canConfirm })
        #expect(await said() == ["The list of “Projects” was changed, 200", "Projects, 201"])
        #expect(model.state == .normal && plan.status.words == ", are kept out of iCloud. New ones stay out too.")
        try plan.click("dist")
        await plan.look()
        #expect(await said() == ["Projects, 201", "Projects, 200"])
        unlink(temp["Projects/.icloudignore"])
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        await plan.follow()
        try #require(await wait { plan.canConfirm })
        #expect(await said() == ["The list of “Projects” is gone, 200", "Projects, 200"])
    }

    /// Only what could be written down counts.
    @Test func whatCouldNotBeMarkedStillWaits() async throws {
        try await world.add("Projects")
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n"); temp.folder("Projects/dist")
        chflags(temp["Projects/.icloudignore"], UInt32(UF_IMMUTABLE))
        defer { chflags(temp["Projects/.icloudignore"], 0) }
        try #require(await wait { model.state == .attention })
        let plan = await page()
        try #require(await wait { plan.canConfirm })
        #expect(await plan.confirm() && plan.failures.count == 2 && model.state == .attention && model.itemCount == 0)
    }

    /// Whoever takes the last line away should know what that means.
    @Test(arguments: [nil, "!keep/\n", "# remark\n"]) func withNothingOnTheListNothingIsPromised(further: String?) async throws {
        if let further { temp.file("Projects/web/.icloudignore", further) }
        try await world.add("Projects")
        let plan = await page()
        try plan.click("node_modules")
        await plan.look()
        #expect(await plan.confirm())
        #expect(await wait { plan.status.words == "Nothing is on the list, so everything in here goes to iCloud." })   // the first look at the folder can still be under way
    }

    /// Photos and the like that macOS has moved out to save space. No line is about them, and nobody has to download them.
    @Test func whatIsOnlyInICloudIsLeftInPeace() async throws {
        temp.folder("Drive/Letters"); temp.folder("Drive/Photos"); temp.evict("Drive/Photos"); temp.folder("Web/node_modules"); temp.folder("Web/Photos"); temp.evict("Web/Photos")
        let plan = await newFolder("Drive"), web = await newFolder("Web")
        #expect(plan.foundNothing && plan.status.title == "Nothing in “Drive” has to leave iCloud" && plan.unseen.map(\.name) == ["Photos"] && plan.leftAlone.isEmpty)
        #expect(web.status.words.hasSuffix("Your own files keep syncing.") && web.unseen.map(\.name) == ["Photos"])
        #expect(web.unseenWords == "iFence has not looked into “Photos”, which is only in iCloud. It does as soon as it is on this Mac.")
        temp.folder("Drive/Films"); temp.evict("Drive/Films")
        await plan.look()
        #expect(plan.unseenWords == "iFence has not looked into 2 folders that are only in iCloud. It does as soon as they are on this Mac.")
        #expect(await web.confirm())
        try #require(await wait { world.folder("Web")?.isKnown == true && world.folder("Web")?.items.count == 1 })
        let later = await page("Web")
        #expect(later.stuck.isEmpty && later.leftAlone.isEmpty && later.status.words.hasSuffix("New ones stay out too.") && world.folder("Web")?.skipped.isEmpty == true)
    }

    /// The header says where it is now. Whatever stood below it would contradict that.
    @Test func thePageOfAFolderThatGoesIsEmpty() async throws {
        temp.folder("Projects/a/node_modules")
        try await world.add("Projects")
        let plan = await page()
        plan.add(["build/"])
        await plan.look()
        rename(temp["Projects"], temp["Moved"])
        try #require(await wait { world.folder("Projects")?.problem == .gone })
        await plan.follow()
        await plan.catchUp()   // as when somebody comes back to the page
        #expect(plan.scan == nil && plan.message == nil && plan.result == nil && !plan.isAsking && plan.rows.isEmpty)
        rename(temp["Moved"], temp["Projects"])
        model.refresh()
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        await plan.follow()
        #expect(plan.isOnlyInformation && plan.rows.first?.entry.items.map(\.name) == ["a/node_modules"])
    }

    /// The question comes down, its window comes to the front, and the page looks once more. The button must not turn grey by that.
    @Test func theButtonStaysWhileThePageLooksAgain() async throws {
        for number in 0..<60 { temp.folder("Projects/\(number)/node_modules") }
        temp.file("Projects/.icloudignore", (0..<300).map { "*x\($0)*y/\n" }.joined())
        let plan = Plan(model: model), first = Task { await plan.choose(temp["Projects"]) }
        #expect(await glimpse { plan.folder != nil })
        for _ in 0..<5 { await plan.follow(); #expect(plan.seen == nil) }   // the first look goes on, instead of beginning anew each time
        await first.value
        #expect(plan.canConfirm)
        let again = Task { await plan.follow() }
        #expect(await glimpse { plan.isBusy })
        #expect(plan.canConfirm)
        await again.value
        #expect(plan.canConfirm)
    }

    /// The window asks for it several times for each drawing.
    /// Whoever pastes a whole `.gitignore` onto a long list does not want to wait for minutes.
    @Test func aLongListIsQuick() async throws {
        let half = (0..<100).flatMap { ["name\($0)/", "!name\($0)/", "!/name\($0)/x/"] }.joined(separator: "\n")
        temp.file("Projects/.icloudignore", half + "\n"); temp.folder("Projects/name1/x")
        let start = Date(), plan = await newFolder()
        plan.set(try #require(plan.rows.first), isOn: true)
        plan.add((0..<300).map { "typed\($0)/" })
        await plan.look()
        #expect(plan.rules.count == 599 && Date().timeIntervalSince(start) < 120, "\(plan.rules.count) \(Date().timeIntervalSince(start))")
    }

    @Test func thousandsOfFoldersThatNobodyCouldLookIntoAreQuick() async throws {
        temp.file("Projects/.icloudignore", "photos*\n")
        for name in (0..<3000).map({ "Projects/photos\($0)" }) { temp.folder(name); temp.evict(name) }
        let new = await newFolder()
        #expect(await new.confirm())
        try #require(await wait { world.folder("Projects")?.skipped.count == 3000 })
        let plan = await page(), start = Date()
        #expect(plan.leftAlone.count == 3000 && Date().timeIntervalSince(start) < 1)
    }

    /// Whoever says yes to a list has to see what is new in it.
    @Test func whatOthersHaveChangedIsMarked() async throws {
        temp.folder("Projects/a/dist"); temp.folder("Projects/b/node_modules")
        try await world.add("Projects", rules: "node_modules/\ndist/\nbuild/\n")
        temp.file("Projects/.icloudignore", "node_modules/\n*.zip\nbuild/\n")
        let plan = await page()
        #expect(plan.rows.map(\.entry.title) == ["node_modules", "*.zip", "build", "dist", "Web packages and build files", "Python packages and caches", "Terraform plug-ins"])
        #expect(plan.rows.map(\.news) == [nil, .added, nil, .gone, nil, nil, nil] && plan.rows.map(\.isOn) == [true, true, true, false, false, false, false])
        #expect(plan.unlisted.map(\.name) == ["a/dist"] && plan.returns.isEmpty && plan.acceptsNews && plan.action == "Accept the Changes")   // it stays out until the user says otherwise
        try plan.click("dist")
        await plan.look()
        #expect(plan.rows[3].entry.items.map(\.name) == ["a/dist"] && plan.rows[3].isOn && plan.unlisted.isEmpty && plan.action == "Accept the Changes")
        #expect(await plan.confirm())
        #expect(list == "node_modules/\n*.zip\nbuild/\ndist/\n" && plan.rows.allSatisfy { $0.news == nil } && plan.isOnlyInformation)
    }

    /// Also one whose item stands on the page: without a line of its own, nobody would see that somebody else has written it.
    @Test func anExceptionOfOthersIsMarked() async throws {
        temp.folder("Projects/a/dist"); temp.folder("Projects/b/dist")
        try await world.add("Projects")
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n!/a/dist/**\n!/a/dist/\n")
        let plan = await page()
        #expect(plan.rows.first { $0.entry.title == "dist" }?.entry.items.map(\.name) == ["a/dist", "b/dist"])
        #expect(plan.exceptions.map(\.news) == [.added] && plan.action == "Accept and Remove 1 Item from iCloud")
        #expect(await plan.confirm() && temp.isUntouched("Projects/a/dist") && temp.isFenced("Projects/b/dist"))
        #expect(plan.exceptions.isEmpty)   // from now on its item is enough
    }

    /// Whoever brings a line back that somebody else took away, and takes the tick off again, is where they were.
    @Test func aLineThatIsGoneKeepsItsPlace() async throws {
        temp.folder("Projects/a/dist")
        try await world.add("Projects", rules: "dist/\nbuild/\n")
        temp.file("Projects/.icloudignore", "build/\n")
        let plan = await page(), titles = plan.rows.map(\.entry.title)
        #expect(titles.prefix(2) == ["build", "dist"])
        for isOn in [true, false] {
            try plan.click("dist")
            await plan.look()
            #expect(plan.rows.map(\.entry.title) == titles && plan.rows[1].isOn == isOn)
            #expect(plan.rows[1].entry.items.map(\.name) == (isOn ? ["a/dist"] : []) && plan.unlisted.map(\.name) == (isOn ? [] : ["a/dist"]))
        }
        #expect(plan.returns.isEmpty && plan.action == "Accept the Changes")
    }

    /// What went back by a line on such a list cannot come out again by a tick, so it has none to click on.
    @Test func whatAListFurtherDownKeepsInICloud() async throws {
        temp.file("Projects/api/.icloudignore", "dist/\n"); temp.folder("Projects/api/node_modules"); temp.folder("Projects/b/node_modules")
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.items.count == 2 })
        let plan = await page()
        plan.set(try item("api/node_modules", in: plan), isOn: false)
        await plan.look()
        #expect(await plan.confirm() && list == "node_modules/\n" && plan.lists.first?.ruleTexts == ["dist/", "!/node_modules/**", "!/node_modules/"])
        for name in ["api/node_modules", "b/node_modules"] { #expect(try plan.canSet(item(name, in: plan)) == (name == "b/node_modules") && plan.isOn(item(name, in: plan)) == (name == "b/node_modules")) }
        #expect(try plan.help(for: item("api/node_modules", in: plan)) == shownPath(temp["Projects/api/node_modules"]) + "\nThe list in “api” decides about it.")
        #expect(try plan.help(for: item("b/node_modules", in: plan)) == shownPath(temp["Projects/b/node_modules"]))
        plan.keepOut([temp["Projects/api/node_modules"]])
        await plan.look()
        #expect(!plan.isAsking && plan.ticks == Plan.Ticks() && plan.message == "“api/node_modules” stays in iCloud because of an exception on a list.")
    }

    @Test func aListFurtherDownKeepsItsItems() async throws {
        temp.file("Projects/api/.icloudignore", "cache/\n"); temp.folder("Projects/api/cache"); temp.folder("Projects/a/node_modules")
        let plan = await newFolder(), file = try #require(plan.lists.first), cache = try item("api/cache", in: plan)
        #expect(plan.lists.count == 1 && file.folder == temp["Projects/api"] && plan.entries(of: file).map(\.title) == ["cache"])
        #expect(try !plan.canSet(cache) && plan.canSet(item("a/node_modules", in: plan)) && plan.help(for: cache).hasSuffix("\nThe list in “api” decides about it."))
        #expect(await plan.confirm())
        let later = await page()
        #expect(later.canSet(cache) && later.unlisted.isEmpty)
        later.set(cache, isOn: false)
        await later.look()
        #expect(later.returns.map(\.lines) == [["!/cache/**", "!/cache/"]] && later.action == "Put 1 Item Back in iCloud")
        #expect(await later.confirm() && temp.isUntouched("Projects/api/cache") && list?.contains("/cache") == false)
        #expect(try String(contentsOfFile: temp["Projects/api/.icloudignore"], encoding: .utf8) == "cache/\n!/cache/**\n!/cache/\n")
    }

    /// The app knows what the user has approved, and nobody has to remember it.
    @Test func aListThatIsGoneIsOfferedAsItWas() async throws {
        temp.folder("Projects/a/dist"); temp.folder("Projects/b/dist"); temp.folder("Projects/b/.venv")
        try await world.add("Projects", rules: "build/\ndist/\nnode_modules/\n.next/\n!/a/dist/**\n!/a/dist/\n")
        try #require(await wait { world.folder("Projects")?.items.count == 1 })
        unlink(temp["Projects/.icloudignore"])
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        let plan = await page()
        #expect(plan.lacksList && plan.rows.map(\.entry.title) == ["Web packages and build files", "build", "dist", "Python packages and caches", "Terraform plug-ins"] && plan.ticked == ["Web packages and build files", "build", "dist"])
        #expect(try !plan.isOn(item("a/dist", in: plan)) && plan.isOn(item("b/dist", in: plan)) && plan.action == "Use This List" && plan.canConfirm)
        await plan.reset()
        #expect(plan.ticked == ["Web packages and build files", "build", "dist"])
        #expect(await plan.confirm() && temp.isUntouched("Projects/a/dist") && temp.isFenced("Projects/b/dist") && temp.isUntouched("Projects/b/.venv"))
        #expect(try #require(RuleFile.load(from: temp["Projects"])).ruleTexts == ["build/", "dist/", "node_modules/", ".next/", "!/a/dist/**", "!/a/dist/"])
        try #require(await wait { model.state == .normal })
    }

    /// Whoever has lists further down only, and is fine with that, does not get another one with the next look.
    @Test func ticksComeOnlyWhereAListIsMissing() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") })   // so the watch has seen the main list
        unlink(temp["Projects/.icloudignore"])
        try #require(await wait { world.folder("Projects")?.problem == .noRules })
        let plan = await page()
        #expect(plan.lacksList && plan.ticked == ["node_modules"])
        try plan.click("node_modules")
        await plan.look()
        #expect(plan.ticked.isEmpty && plan.unlisted.map(\.name) == ["node_modules"] && plan.returns.isEmpty && plan.action == "Use the Other Lists")
        #expect(await plan.confirm() && temp.isFenced("Projects/node_modules") && list == nil)   // nothing comes back unasked
        try #require(await wait { world.folder("Projects")?.problem == nil })
        let later = await page()
        #expect(!later.lacksList && later.ticked.isEmpty && later.isOnlyInformation && later.lists.count == 1)
    }

    /// Whoever is fine with the lists further down and chooses one thing is asked about that, and about nothing else.
    @Test func oneThingWhereOnlyListsFurtherDownAre() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n"); temp.folder("Projects/x/build"); temp.folder("Projects/x/.venv")
        let new = await newFolder()
        #expect(new.lacksList && new.ticked.count == 3)   // the ready-made kinds, as for every folder without a list of its own
        for title in new.ticked { try new.click(title) }
        await new.look()
        #expect(await new.confirm())
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        let plan = await page()
        plan.keepOut([temp["Projects/x/build"]])
        await plan.look()
        #expect(plan.isAsking && plan.question == "Keep “x/build” out of iCloud?" && plan.action == "Remove 1 Item from iCloud")
        #expect(await plan.confirm() && temp.isFenced("Projects/x/build") && temp.isUntouched("Projects/x/.venv") && RuleFile.load(from: temp["Projects"])?.ruleTexts == ["/x/build/"])
        #expect(await wait { model.state == .normal } && plan.isOnlyInformation)
    }

    // MARK: something else

    /// Choosing instead of typing. What lies somewhere else is refused.
    @Test func whatIsChosenStaysOut() async throws {
        temp.folder("Projects/booking/build/x"); temp.folder("Projects/website/build"); temp.file("Projects/[1].zip"); temp.folder("Other"); temp.file("Projects/.icloudignore", "dist/\n")
        let plan = await newFolder()
        #expect(plan.keepOut([temp["Projects/booking/build"], temp["Projects/[1].zip"]]))
        await plan.look()
        #expect(plan.scan?.matched.map(\.name) == ["[1].zip", "booking/build"] && plan.rows[1...2].map(\.entry.title) == ["booking/build", "[1].zip"])
        #expect(plan.rows[1...2].map(\.entry.rules) == [["/booking/build/"], ["/\\[1].zip"]])
        let ticks = plan.ticks
        for path in ["Other", "Projects", "Projects/gone"] { #expect(!plan.keepOut([temp["Projects/website/build"], temp[path]]) && plan.ticks == ticks) }   // all or nothing
        #expect(plan.message == "Choose something in “Projects”.")
        await plan.look()
        try await world.add("Work")
        temp.folder("Work/node_modules")
        try #require(await wait { temp.isFenced("Work/node_modules") })
        #expect(!plan.keepOut([temp["Work/node_modules"]]) && plan.message == "Choose something in “Projects”.")   // although it is out of iCloud already
        await plan.look()
        #expect(plan.message == nil)
    }

    /// Back in iCloud by an exception, and now chosen here or in Finder. A line of its own would lose against that one.
    @Test func whatWasPutBackCanBeChosenAgain() async throws {
        temp.folder("Projects/a/build"); temp.folder("Projects/b/build")
        try await world.add("Projects", rules: "build/\n!/a/build/**\n!/a/build/\n")
        let plan = await page()
        #expect(plan.keepOut([temp["Projects/a/build"]]))
        await plan.look()
        #expect(plan.isAsking && plan.question == "Keep “a/build” out of iCloud?" && plan.action == "Remove 1 Item from iCloud")
        #expect(await plan.confirm() && temp.isFenced("Projects/a/build") && list == "build/\n")
    }

    /// The question would promise what the button cannot do.
    @Test func whatIsChosenInVainSaysWhy() async throws {
        temp.file("Projects/a/keep.log"); temp.file("Projects/node_modules/x"); temp.file("Projects/b.log"); temp.file("Projects/.icloudignore", "dist/\n"); temp.file("Projects/a/.icloudignore", "!keep.log\n")
        let plan = await newFolder(), before = plan.ticks
        #expect(plan.keepOut([temp["Projects/a/keep.log"]]))
        await plan.look()
        #expect(plan.ticks == before && plan.message == "“a/keep.log” stays in iCloud because of an exception on a list." && plan.isUpToDate)
        try plan.click("Web packages and build files")
        plan.keepOut([temp["Projects/node_modules/x"], temp["Projects/b.log"]])
        await plan.look()
        #expect(plan.message == "“node_modules/x” leaves iCloud together with “node_modules”." && plan.scan?.matched.map(\.name) == ["b.log", "node_modules"])
        let odd = "node_modules/\u{0E34}x"   // Swift takes this vowel for a part of the slash before it
        temp.file("Projects/" + odd)
        plan.keepOut([temp["Projects/" + odd]])
        await plan.look()
        #expect(plan.message == "“\(odd)” leaves iCloud together with “node_modules”.")
        #expect(plan.rows.allSatisfy { $0.entry.title != "node_modules/x" })
    }

    /// A list further down decides about it, so a line here would do nothing, and what the page says about it would be wrong.
    @Test func whatAnotherListDecidesNeedsNoLine() async throws {
        temp.folder("Projects/b/c"); temp.file("Projects/b/.icloudignore", "c/\n")
        try await world.add("Projects", rules: "dist/\n")
        try #require(await wait { temp.isFenced("Projects/b/c") })
        let plan = await page()
        plan.add(["/b/c/"])
        await plan.look()
        #expect(plan.ticks == Plan.Ticks() && plan.message == "“b/c” is on the list in “b” already.")
        for line in ["c", "c*"] {
            plan.add([line])
            await plan.look()
            #expect(plan.message == nil && plan.consequence.first == "Nothing leaves iCloud now. When another one turns up, it stays on this Mac only, as long as iFence is open.", "\(line)")
            await plan.reset()
        }
        temp.file("Projects/b/.icloudignore", "!c/\n")
        await plan.look()
        plan.add(["/b/c/"])
        await plan.look()
        #expect(plan.ticks == Plan.Ticks() && plan.message == "“b/c” is out of iCloud already.")
    }

    /// An exception for all of a name is no reason to refuse one of them. The line for it stands below that, where it wins.
    @Test func whatIsChosenWinsOverAnExceptionForMany() async throws {
        temp.file("Projects/a/keep.log"); temp.file("Projects/b/keep.log")
        try await world.add("Projects", rules: "*.log\n!keep.log\n")
        let plan = await page()
        plan.keepOut([temp["Projects/a/keep.log"]])
        await plan.look()
        #expect(plan.message == nil && plan.isAsking && plan.offered.map(\.name) == ["a/keep.log"] && plan.exceptions.map(\.isOn) == [true])
        #expect(await plan.confirm() && list == "*.log\n!keep.log\n/a/keep.log\n" && temp.isFenced("Projects/a/keep.log") && temp.isUntouched("Projects/b/keep.log"))
    }

    /// Whoever types a name wants that out, whatever has kept it in iCloud before.
    @Test func whatIsTypedWinsOverItsException() async throws {
        temp.file("Projects/keep.log"); temp.folder("Projects/a/lib")
        try await world.add("Projects", rules: "lib/\n*.log\n!keep.log\n!lib/**\n!lib/\n")
        let plan = await page()
        plan.add(["keep.log"])
        await plan.look()
        #expect(plan.question == "Keep “keep.log” out of iCloud?" && plan.action == "Remove 1 Item from iCloud")
        #expect(await plan.confirm() && temp.isFenced("Projects/keep.log") && list == "lib/\n*.log\nkeep.log\n!lib/**\n!lib/\n")
        plan.add(["lib"])   // that line is there, but its exception wins
        await plan.look()
        #expect(plan.result == nil && plan.offered.map(\.name) == ["a/lib"])
        #expect(await plan.confirm() && temp.isFenced("Projects/a/lib") && list == "lib/\n*.log\nkeep.log\nlib\n")
        plan.add(["!later.log"])
        await plan.look()
        #expect(await plan.confirm())
        plan.add(["later.log"])
        await plan.look()
        #expect(plan.question == "Keep “later.log” out of iCloud?" && plan.action == "Keep Out of iCloud" && plan.rules == ["lib/", "*.log", "keep.log", "lib", "later.log"])
    }

    @Test func whatIsOnTheListAlreadyIsNamed() async throws {
        temp.folder("Projects/a/dist")
        try await world.add("Projects", rules: "!dist/\ndist/\n*.log\n")   // the exception has no effect
        let plan = await page()
        for (new, words) in [(["dist"], "“dist” is on the list already."), (["dist/", "*.log"], "All of this is on the list already.")] {
            plan.add(new)
            #expect(plan.ticks == Plan.Ticks() && plan.result == words && !plan.isAsking)
        }
        plan.add(["dist/", "build"])
        #expect(plan.rules == ["!dist/", "dist/", "*.log", "build"] && plan.result == nil)
        temp.folder("Shop")
        let new = await newFolder("Shop")   // its page is about the list that it will get
        new.add(["node_modules"])
        #expect(new.result == "“node_modules” is on the list already.")
    }

    /// It is on the list, but a line below keeps it in iCloud. At the end, it wins.
    @Test func whatIsOnTheListWithoutAnEffectCanBeChosenAgain() async throws {
        temp.folder("Projects/a/build")
        try await world.add("Projects", rules: "/a/build/\n!build/\n")
        let plan = await page()
        plan.keepOut([temp["Projects/a/build"]])
        await plan.look()
        #expect(plan.isAsking && plan.question == "Keep “a/build” out of iCloud?" && plan.offered.map(\.name) == ["a/build"] && plan.rows.filter { $0.entry.title == "a/build" }.count == 1)
        #expect(await plan.confirm() && list == "/a/build/\n!build/\n/a/build/\n" && temp.isFenced("Projects/a/build"))
        plan.add(["!build/"])   // the last word counts here too
        await plan.look()
        #expect(plan.result == nil && plan.isAsking && plan.exceptions.map(\.isOn) == [true] && plan.rows.first?.isOn == false)
    }

    /// A list further down has come up since the tick was taken away. The item belongs to that one now.
    @Test func whatTwoListsAreAboutIsShownOnce() async throws {
        temp.folder("Projects/b/c")
        try await world.add("Projects", rules: "/b/c/\n")
        try #require(await wait { temp.isFenced("Projects/b/c") })
        let plan = await page()
        try plan.click("b/c")
        await plan.look()
        temp.file("Projects/b/.icloudignore", "c/\n")
        await plan.look()
        #expect(plan.rows.first?.entry.items.isEmpty == true && plan.lists.flatMap(plan.entries).flatMap(\.items).map(\.name) == ["b/c"] && plan.returns.isEmpty)
    }

    /// Without a word about patterns: this one, or every one of this name.
    @Test func whatIsChosenCanStandForAllOfItsName() async throws {
        temp.folder("Projects/booking/build"); temp.folder("Projects/website/build"); temp.file("Projects/notes.txt"); temp.file("Projects/.icloudignore", "dist/\n")
        let plan = await newFolder()
        plan.keepOut([temp["Projects/booking/build"]]); plan.add(["last/"])
        await plan.look()
        func row() throws -> Plan.Row { try #require(plan.rows.dropFirst().first) }
        #expect(try plan.chosen(for: row()) == Plan.Chosen(one: "/booking/build/", all: "build/") && plan.chosen(for: plan.rows[0]) == nil)
        plan.set(try row(), isEverywhere: true)
        await plan.look()
        #expect(try row().entry.rules == ["build/"] && row().entry.items.count == 2 && plan.chosen(for: row()) != nil && plan.rows[2].entry.title == "last")
        // Exceptions that were made for all of them go with that.
        plan.set(try item("website/build", in: plan), isOn: false)
        await plan.look()
        plan.set(try row(), isEverywhere: false)
        await plan.look()
        #expect(try row().entry.rules == ["/booking/build/"] && plan.action == "Remove 1 Item from iCloud")
        plan.set(try row(), isEverywhere: true)
        await plan.look()
        #expect(await plan.confirm() && list == "dist/\nlast/\nbuild/\n" && temp.isFenced("Projects/website/build"))
        // A line that says so already leaves no choice.
        let later = await page()
        later.keepOut([temp["Projects/notes.txt"]])
        await later.look()
        #expect(later.rows.first { $0.entry.title == "notes.txt" }.flatMap(later.chosen) == Plan.Chosen(one: "/notes.txt", all: "notes.txt") && later.rows.allSatisfy { $0.entry.title != "build" || later.chosen(for: $0) == nil })
    }

    /// Three ticks for things that are not there say little to somebody who chose a folder for a reason.
    @Test func aFolderWithNothingKnownInItIsAsked() async throws {
        temp.file("Shop/photo.jpg"); temp.folder("Web/node_modules"); temp.file("Own/.icloudignore", "dist/\n"); temp.file("Deep/web/.icloudignore", "dist/\n"); temp.folder("Outside/Music")
        let plan = await newFolder("Shop")
        #expect(plan.foundNothing && plan.around == Model.Place(path: temp.path, isFree: true) && plan.action == "Add Folder" && plan.canConfirm)
        plan.keepOut([temp["Shop/photo.jpg"]])
        await plan.look()
        #expect(!plan.foundNothing && plan.action == "Remove 1 Item from iCloud")
        await plan.reset()
        #expect(plan.foundNothing)
        for name in ["Web", "Own", "Deep"] { #expect(await !newFolder(name).foundNothing) }
        temp.file("Up/.icloudignore", "pictures/\n"); _ = try Scan(of: temp["Up"]).apply(); temp.folder("Up/Shop/pictures")   // `ifence watch` may run up there
        let below = await newFolder("Up/Shop")
        #expect(!below.foundNothing && below.status.words == ", is on a list further up, see below.")
        below.keepOut([temp["Up/Shop/pictures"]])
        await below.look()
        #expect(below.above.isEmpty && below.action == "Remove 1 Item from iCloud")   // the own list decides now
        let music = await newFolder("Outside/Music")
        #expect(music.foundNothing && music.around == nil)   // no list can lie around it
    }

    /// The page of a new folder says what a list around it does in there. That can change while somebody reads it.
    @Test func aChangeFurtherUpIsReadBeforeTheButton() async throws {
        temp.folder("Up/Shop/node_modules"); temp.folder("Up/Shop/pictures"); temp.file("Up/.icloudignore", "other/\n")
        _ = try Scan(of: temp["Up"]).apply()
        let plan = await newFolder("Up/Shop")
        #expect(plan.above.isEmpty && plan.canConfirm)
        temp.file("Up/.icloudignore", "pictures/\n"); _ = try Scan(of: temp["Up"]).apply(to: [])
        #expect(await !plan.confirm() && plan.above.map(\.name) == ["Shop/pictures"] && plan.message == "The items have changed in the meantime. Please check it again.")
        #expect(!plan.canConfirm && temp.isUntouched("Up/Shop/node_modules"))
    }

    /// People paste what they have copied somewhere.
    @Test func whatIsTypedCanBeAPlace() async throws {
        temp.folder("Projects/Raw Footage/a"); temp.file("Projects/a.zip"); temp.folder("Other")
        let plan = await newFolder(), all: [(String, [String])] = [
            ("Raw Footage", ["Raw Footage"]), ("“Raw Footage”", ["Raw Footage"]), ("\"*.zip\"", ["*.zip"]), ("Projects/Raw Footage", ["/Raw Footage/"]),
            (temp["Projects/Raw Footage"], ["/Raw Footage/"]), ("'" + temp["Projects/a.zip"] + "'", ["/a.zip"]), ("Raw Footage/a/", ["Raw Footage/a/"]),
            (" dist/ \n\n# remark\n*.log", ["dist/", "*.log"]), ("!keep.log", ["!keep.log"]), (temp["Other"], [temp["Other"]]), ("#", []), ("  ", []), ("\"\"", []),
        ]
        for (text, rules) in all { #expect(plan.rules(in: text) == rules, "\(text)") }
    }

    // MARK: nothing hidden

    /// Whoever takes a kind away and types one name of it wants only that one.
    @Test func aKindOfWhichOnlyAPartIsOnFallsApart() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/.next")
        try await world.add("Projects", rules: "node_modules/\n.next/\ndist/\n")
        let plan = await page()
        try plan.click("Web packages and build files")
        plan.add([".next/"])
        await plan.look()
        #expect(plan.rows.prefix(3).map(\.entry.title) == ["node_modules", ".next", "dist"] && plan.rows.prefix(3).map(\.isOn) == [false, true, true])
        #expect(plan.rows[1].entry.items.map(\.name) == ["b/.next"] && plan.returns.map(\.item.name) == ["a/node_modules"])
    }

    /// Whatever happens to the list in the meantime: what was typed keeps its line, and what has a tick is there.
    @Test func whatWasTypedKeepsItsLine() async throws {
        temp.folder("Projects/a/.venv")
        try await world.add("Projects", rules: ".venv/\n")
        let plan = await page()
        plan.add([".venv/"])   // it is there already
        try plan.click(".venv")
        plan.add([".venv/"])
        temp.file("Projects/.icloudignore", "dist/\n")
        await plan.look()
        let titles = ["dist", ".venv", "Web packages and build files", "Python packages and caches", "Terraform plug-ins"]
        for isOn in [true, false] {
            #expect(plan.rows.map(\.entry.title) == titles && plan.rows[1].isOn == isOn && plan.rows[3].entry.words == "__pycache__")
            try plan.click(".venv")
            #expect(plan.rows.map(\.entry.title) == titles)
            await plan.look()
        }
    }

    /// A line that somebody has taken off, and comes back by a tick. Then another window says yes to the list without it.
    @Test func whatHasATickIsOnThePage() async throws {
        try await world.add("Projects", rules: "dist/\n*.zip\n")
        temp.file("Projects/.icloudignore", "dist/\n")
        let plan = await page()
        try plan.click("*.zip")
        await plan.look()
        #expect(plan.rules == ["dist/", "*.zip"])
        _ = try Scan(of: temp["Projects"]).apply()
        model.refresh()
        try #require(await wait { model.approvedRules[temp["Projects/.icloudignore"]] == ["dist/"] })
        await plan.look()
        #expect(plan.rules == ["dist/", "*.zip"] && plan.rows.contains { $0.entry.rules == ["*.zip"] && $0.isOn })
    }

    /// The folder that it was about has gone in the meantime. The line would still be written.
    @Test func anExceptionIsNeverWrittenUnseen() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules")
        let plan = await newFolder()
        plan.set(try item("a/node_modules", in: plan), isOn: false)
        await plan.look()
        #expect(plan.exceptions.isEmpty)   // the item shows it
        rename(temp["Projects/a"], temp["moved"])
        await plan.look()
        #expect(plan.exceptions.map(\.entry.title) == ["a/node_modules"] && plan.exceptions.allSatisfy(\.isOn))
        try plan.click("a/node_modules")
        await plan.look()
        #expect(plan.exceptions.isEmpty && plan.rules.allSatisfy { !$0.hasPrefix("!") })
    }

    /// Something chosen that has a line of its own already, but is in iCloud all the same.
    @Test(arguments: ["/a/build/\n!/a/build/**\n!/a/build/\n", "/a/build/\n!/a/**\n", "build/\n!/a/**\n"]) func aLineThatWasThereLeavesNoChoice(rules: String) async throws {
        temp.folder("Projects/a/build")
        try await world.add("Projects", rules: rules)
        let plan = await page()
        plan.keepOut([temp["Projects/a/build"]])
        await plan.look()
        #expect(plan.rows.allSatisfy { plan.chosen(for: $0) == nil })
    }

    // MARK: the button

    /// The page says what happened, instead of just going away.
    @Test func tellsWhatTheButtonHasDone() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules"); temp.file("Work/.icloudignore", "dist/\n")
        try #require(run("/bin/chmod", ["+a", "everyone deny writeextattr", temp["Projects/a/node_modules"]]).status == 0)
        let plan = await newFolder()
        #expect(plan.done == nil)
        #expect(plan.status.words.contains("were made by tools"))
        #expect(await plan.confirm() && plan.done?.map(\.name) == ["b/node_modules"] && plan.failures.map(\.name) == ["a/node_modules"])
        #expect(plan.summary == "1 item, 0 bytes, is out of iCloud now. The other one is tried again when something changes in it.")
        let work = await newFolder("Work")
        #expect(await work.confirm() && work.done == [] && work.failures.isEmpty)
    }

    /// The same for a folder that is watched already: its page goes on only when there is nothing to read.
    @Test func whatCouldNotGoBackIsShown() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules")
        try await world.add("Projects")
        let plan = await page()
        try plan.click("node_modules")
        await plan.look()
        try #require(run("/bin/chmod", ["+a", "everyone deny writeextattr", temp["Projects/a/node_modules"]]).status == 0)
        #expect(await plan.confirm() && plan.failures.map(\.name) == ["a/node_modules"] && plan.done == [])
        #expect(model.itemCount == 1)   // counted at once, and only what has gone back is off
        #expect(plan.summary == "1 item goes back to iCloud. This can take a while. What could not go back is still out of iCloud. To try again, take its tick away.")
        #expect(temp.isFenced("Projects/a/node_modules") && temp.isUntouched("Projects/b/node_modules"))
        await plan.follow()
        #expect(plan.done == [])   // it stays while the user is somewhere else
        await plan.goOn()
        #expect(plan.done == nil && plan.failures.isEmpty && plan.unlisted.map(\.name) == ["a/node_modules"])
    }

    /// A list can come with the folder. What was chosen a moment ago is not on that one.
    @Test func saysWhoseListItIs() async throws {
        temp.file("Projects/a.zip"); temp.file("Projects/b.mov")
        let new = await newFolder()
        new.keepOut([temp["Projects/a.zip"]])
        await new.look()
        #expect(new.status == Plan.Status(title: "Keep “a.zip” out of iCloud?", number: "1 byte", words: ", in “Projects”. Everything else keeps syncing."))
        temp.file("Projects/.icloudignore", "*.zip\n")
        let plan = await newFolder()
        #expect(plan.status.words == ", in “Projects”. It is on the list that this folder already has. Everything else keeps syncing.")
        plan.keepOut([temp["Projects/b.mov"]])
        await plan.look()
        #expect(plan.status == Plan.Status(title: "Keep these out of iCloud?", number: "2 items, 2 bytes", words: ", in “Projects”. Everything else keeps syncing."))
    }

    /// Nothing is ticked, so there would be nothing to watch for.
    @Test func withoutAnyTickNothingCanBeAdded() async throws {
        temp.folder("Projects/node_modules")
        let plan = await newFolder()
        for kind in plan.ticked { try plan.click(kind) }
        await plan.look()
        #expect(!plan.canConfirm && plan.ticked.isEmpty)
        #expect(await !plan.confirm() && list == nil && model.folders.isEmpty)
    }
}
