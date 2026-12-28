import FenceCore
import Foundation
import Testing
@testable import FenceApp

/// Which folder is open in the window, and what becomes of folders that arrive there. Without its looks.
@MainActor @Suite struct DeskTests {
    let world = World()
    private var temp: TempFolder { world.temp }
    private var model: Model { world.model }

    private func desk() -> Desk { Desk(model: model) }

    private func size(_ name: String, _ megabytes: Double) { truncate(temp.file(name, ""), off_t(megabytes * 1_000_000)) }

    /// As the window does when a page appears or a tick changes.
    private func look(_ desk: Desk, at name: String) async -> Plan {
        let plan = desk.page(of: temp[name])
        await plan.look()
        return plan
    }

    @Test func withoutAFolderThereIsNoPage() async throws {
        let desk = desk()
        #expect(desk.paths.isEmpty && desk.selection == nil)
        try await world.add("Projects"); try await world.add("Work")
        #expect(desk.paths == [temp["Projects"], temp["Work"]] && desk.selection == temp["Projects"])
        desk.selection = temp["Work"]
        #expect(desk.selection == temp["Work"])
        model.stopWatching(temp["Work"])
        #expect(desk.selection == temp["Projects"])
    }

    @Test func aNewFolderIsOnlyAnOffer() async throws {
        temp.folder("Projects/node_modules")
        let desk = desk(), before = temp.snapshot(changeTimes: true)
        await desk.open([temp["Projects"]])
        #expect(desk.paths == [temp["Projects"]] && desk.selection == temp["Projects"] && desk.isNew(temp["Projects"]) && model.folders.isEmpty)
        #expect(desk.page(of: temp["Projects"]).action == "Remove 1 Item from iCloud")
        desk.close(temp["Projects"])
        #expect(desk.paths.isEmpty && desk.selection == nil && temp.snapshot(changeTimes: true) == before)
    }

    /// The page says what was done. After that it is the page of every day.
    @Test func afterTheButtonItIsAFolderLikeAnyOther() async throws {
        temp.folder("Projects/node_modules")
        let desk = desk()
        await desk.open([temp["Projects"]])
        let plan = desk.page(of: temp["Projects"])
        await desk.confirm(plan)
        #expect(plan.done?.map(\.name) == ["node_modules"] && model.folders.map(\.path) == [temp["Projects"]])
        #expect(desk.paths == [temp["Projects"]] && desk.page(of: temp["Projects"]) === plan)
        desk.close(temp["Projects"])
        let page = await look(desk, at: "Projects")
        #expect(page.isReview && page.isOnlyInformation && desk.selection == temp["Projects"] && !desk.isNew(temp["Projects"]))
    }

    /// Finder can hand over several at once.
    @Test func eachNewFolderHasItsPage() async throws {
        for name in ["A", "B", "C"] { temp.folder(name + "/node_modules") }
        try await world.add("A")
        let desk = desk()
        await desk.open([temp["B"], temp["C"]])
        #expect(desk.paths == ["A", "B", "C"].map { temp[$0] } && desk.selection == temp["B"])   // the first one, to begin with
        await desk.open([temp["C"]])   // once more
        #expect(desk.paths.count == 3 && desk.selection == temp["C"])
        desk.close(temp["C"])
        #expect(desk.paths == [temp["A"], temp["B"]] && desk.selection == temp["B"] && desk.waiting == temp["B"])
        await desk.confirm(desk.page(of: temp["B"]))
        #expect(desk.waiting == nil)
        desk.close(temp["B"])
        #expect(desk.selection == temp["B"] && model.folders.count == 2)
        await desk.open([temp["C"]])
        desk.close(temp["C"])
        #expect(desk.selection == temp["B"])   // where the user was
    }

    /// On the screen, /tmp and /private/tmp are one folder.
    @Test func aWatchedFolderIsOpened() async throws {
        try await world.add("Projects"); try await world.add("Work")
        temp.link("link", to: temp["Work"])
        let desk = desk()
        await desk.open([temp["link"]])
        #expect(desk.paths.count == 2 && desk.selection == temp["Work"] && !desk.isNew(temp["Work"]))
    }

    /// Whoever drags something from a watched folder onto the window may want that out of iCloud.
    @Test func whatLiesInAWatchedFolderGetsATick() async throws {
        temp.folder("Projects/web/build"); temp.folder("Projects/web/node_modules"); temp.file("Projects/web/notes.txt")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { temp.isFenced("Projects/web/node_modules") })
        let desk = desk()
        desk.selection = temp["Work"]
        await desk.open([temp["Projects/web/build"]], as: .unknown)
        #expect(desk.selection == temp["Projects"] && desk.paths.count == 2 && desk.page(of: temp["Projects"]).isDropped)
        let plan = await look(desk, at: "Projects")
        #expect(plan.rows[1].entry.title == "web/build" && plan.rows[1].isOn && plan.action == "Remove 1 Item from iCloud")
        // That one is out already, and needs no line.
        await desk.open([temp["Projects/web/node_modules"]], as: .unknown)
        #expect(plan.ticks.typed == ["/web/build/"] && plan.message == nil && plan.result == "“web/node_modules” is out of iCloud already.")
        await plan.reset()
        #expect(!plan.isDropped)
    }

    /// To add a folder means that iFence looks after it. It must never end in a question that takes all of it out of iCloud.
    @Test func whoeverAddsAFolderInAWatchedOneIsToldSo() async throws {
        temp.folder("Projects/web/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { temp.isFenced("Projects/web/node_modules") })
        let desk = desk(), plan = await look(desk, at: "Projects")
        for (name, words) in [("Projects/web", "“web” lies in “Projects”, which is in iFence already."), ("Projects", "“Projects” is in iFence already."), ("Projects/web/node_modules", "“web/node_modules” is out of iCloud already.")] {
            desk.selection = temp["Work"]
            await desk.open([temp[name]])
            #expect(desk.selection == temp["Projects"] && desk.paths.count == 2 && plan.result?.hasPrefix(words) == true && plan.ticks == Plan.Ticks())
        }
    }

    /// Its list is only about something that was kept out as a whole. Whoever adds a folder after that wants the usual things to be found.
    @Test(arguments: ["Drive/web", "Drive"]) func aFolderInOneWithAListForCertainThings(name: String) async throws {
        temp.folder("Drive/Movies"); temp.folder("Drive/web/node_modules")
        try await world.add("Drive", rules: "/Movies/\n")
        try #require(await wait { temp.isFenced("Drive/Movies") })
        let desk = desk()
        await desk.open([temp["Drive/Movies"]])   // that one is out already
        #expect(!desk.page(of: temp["Drive"]).isAsking && desk.page(of: temp["Drive"]).result == "“Movies” is out of iCloud already.")
        await desk.open([temp[name]])
        let plan = await look(desk, at: "Drive")
        #expect(desk.selection == temp["Drive"] && plan.isAsking && plan.question == "Keep “web/node_modules” out of iCloud?" && plan.action == "Remove 1 Item from iCloud")
        await desk.confirm(plan)
        #expect(temp.isFenced("Drive/web/node_modules") && temp.isUntouched("Drive/web") && plan.rows.allSatisfy { !$0.isOffer })
        // From then on, the ticks count for whatever is added in there.
        await desk.open([temp[name]])
        #expect(!plan.isAsking && plan.result?.hasPrefix(name == "Drive" ? "“Drive” is in iFence already." : "“web” lies in “Drive”, which is in iFence already. The ticks above count for it too.") == true)
    }

    // MARK: Keep Out of iCloud… in Finder

    /// The name of the entry says what the question is about: this folder, all of it, and nothing else.
    @Test func whatIsClickedInFinderIsTheQuestion() async throws {
        temp.file("Drive/Movies/a.mov"); temp.folder("Work/web/node_modules"); temp.folder("Work/web/.next")
        let desk = desk(), before = temp.snapshot(changeTimes: true)
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        #expect(desk.paths == [temp["Drive"]] && desk.selection == temp["Drive"] && plan.ticked == ["Movies"] && plan.action == "Remove 1 Item from iCloud")
        #expect(plan.status == Plan.Status(title: "Keep “Movies” out of iCloud?", number: "1 byte", words: ", in “Drive”. Everything else keeps syncing."))
        #expect(plan.consequence.first == "Files stay on this Mac but disappear from iCloud and your other devices. This Mac then has the only copy." && plan.consequence.allSatisfy { !$0.contains("as long as") })
        // What a tool has made is one thing as well. Its page is that of another folder.
        await desk.open([temp["Work/web/node_modules"]], as: .keepOut)
        let web = desk.page(of: temp["Work/web"])
        #expect(web.ticked == ["node_modules"] && web.status.title == "Keep “node_modules” out of iCloud?" && web.status.words == ", in “web”. It was made by a tool, which can make it again. Your own files keep syncing.")
        #expect(web.consequence.first?.contains("only copy") == false && web.consequence.contains("When a tool makes it again, it stays out too, as long as iFence is open."))
        #expect(temp.snapshot(changeTimes: true) == before)
        await desk.confirm(plan)
        #expect(temp.isFenced("Drive/Movies") && temp.isUntouched("Work/web/node_modules") && RuleFile.load(from: temp["Drive"])?.ruleTexts == ["/Movies/"])
        #expect(!plan.hasToRun && web.hasToRun)
    }

    /// Finder hands them over in any order, and one can lie in another one.
    @Test(arguments: [["Movies", "node_modules", "Music", "Music/old"], ["Music/old", "node_modules", "Music", "Movies"]]) func severalFromFinderAreOneQuestion(names: [String]) async throws {
        for name in names { temp.folder("Drive/" + name) }
        let desk = desk()
        await desk.open(names.map { temp["Drive/" + $0] }, as: .keepOut)
        let plan = await look(desk, at: "Drive")
        #expect(desk.paths == [temp["Drive"]] && plan.ticked.sorted() == ["Movies", "Music", "node_modules"] && plan.status.title == "Keep these out of iCloud?" && plan.action == "Remove 3 Items from iCloud")
        #expect(plan.status.words == ", in “Drive”. Everything else keeps syncing.")
    }

    /// The page of a folder that looks for long, or whose button is at work, must not lose the next one.
    @Test(arguments: [false, true]) func theNextOneFromFinderIsNotLost(isWorking: Bool) async throws {
        temp.file("Drive/.icloudignore", (0..<100).map { "*x\($0)*y/\n" }.joined())
        for number in 0..<200 { temp.folder("Drive/A/\(number)"); temp.folder("Drive/\(number)") }
        temp.folder("Drive/B")
        let desk = desk(), opening = Task { await desk.open([temp["Drive/A"]], as: .keepOut) }
        try #require(await wait { desk.isNew(temp["Drive"]) })
        let plan = desk.page(of: temp["Drive"])
        if isWorking {
            await opening.value
            let working = Task { await desk.confirm(plan) }
            #expect(await glimpse { plan.isApplying })
            await desk.open([temp["Drive/B"]], as: .keepOut)
            await working.value
            let page = await look(desk, at: "Drive")
            #expect(temp.isFenced("Drive/A") && page.isReview && page.isAsking && page.question == "Keep “B” out of iCloud?" && !page.isDropped)
        } else {
            #expect(plan.seen == nil)
            await desk.open([temp["Drive/B"]], as: .keepOut)
            await opening.value
            #expect(await look(desk, at: "Drive").status.title == "Keep these out of iCloud?" && plan.ticked.filter { ["A", "B"].contains($0) } == ["A", "B"])
        }
    }

    /// The entry leaves no doubt, so the button is recommended as everywhere else.
    @Test func somethingInAWatchedFolderFromFinder() async throws {
        temp.folder("Projects/web/build"); temp.folder("Projects/web/node_modules")
        try await world.add("Projects")
        try #require(await wait { temp.isFenced("Projects/web/node_modules") })
        let desk = desk()
        await desk.open([temp["Projects/web/build"]], as: .keepOut)
        let plan = await look(desk, at: "Projects")
        #expect(plan.isAsking && !plan.isDropped && plan.question == "Keep “web/build” out of iCloud?")
        await plan.reset()
        await desk.open([temp["Projects/web/node_modules"]], as: .keepOut)
        #expect(!plan.isAsking && plan.message == nil && plan.result == "“web/node_modules” is out of iCloud already.")
    }

    /// The folder itself can leave iCloud only with the list of the one around it. All that lies in it can by its own list.
    @Test func theWatchedFolderItselfFromFinder() async throws {
        temp.folder("Projects/web/node_modules"); temp.file("Projects/notes.txt"); temp.file("Projects/keep.txt"); temp.folder("Projects/old"); temp.file("Projects/web/.icloudignore", "!node_modules/\n")
        try await world.add("Projects", rules: "node_modules/\nold/\n!/keep.txt\n!/old/**\n!/old/\n")
        let desk = desk()
        await desk.open([temp["Projects"]], as: .keepOut)
        let plan = await look(desk, at: "Projects")
        #expect(plan.isAsking && plan.question == "Keep everything in “Projects” out of iCloud?" && plan.offered.map(\.name).sorted() == ["keep.txt", "notes.txt", "old", "web"] && plan.action == "Remove 4 Items from iCloud")
        #expect(plan.consequence.contains("Only the empty folder stays in iCloud. Do not delete it on another device: what is in it on this Mac could go with it.") && plan.consequence.contains("What is put into it later, on any device, leaves iCloud too, as long as iFence is open. It can be in iCloud for a moment."))
        // One of them stays after all.
        plan.set(try #require(plan.offered.first { $0.name == "notes.txt" }), isOn: false)
        await plan.look()
        #expect(plan.question == "Keep these out of iCloud?" && plan.action == "Remove 3 Items from iCloud")
        plan.set(try #require(plan.offered.first { $0.name == "notes.txt" }), isOn: true)
        await plan.look()
        await desk.confirm(plan)
        #expect(["keep.txt", "notes.txt", "old", "web"].allSatisfy { temp.isFenced("Projects/" + $0) } && temp.isUntouched("Projects") && temp.isUntouched("Projects/.icloudignore"))
        #expect(RuleFile.load(from: temp["Projects"])?.ruleTexts == ["node_modules/", "old/", "!/keep.txt", "!/old/**", "!/old/", "/*"])
        await desk.open([temp["Projects"]], as: .keepOut)
        #expect(!plan.isAsking && plan.result == "Everything in “Projects” is out of iCloud already." && plan.message == nil)
        // Without that line, all is as it was: what had been put back once goes back again.
        plan.set(try #require(plan.rows.first { $0.entry.title == "Everything" }), isOn: false)
        await plan.look()
        #expect(plan.question == "Put these back in iCloud?" && plan.returns.map(\.item.name).sorted() == ["keep.txt", "notes.txt", "old", "web"])
        await desk.confirm(plan)
        #expect(["keep.txt", "notes.txt", "old", "web"].allSatisfy { temp.isUntouched("Projects/" + $0) } && plan.rows.filter(\.isOn).map(\.entry.rules) == [["node_modules/"], ["old/"]])
    }

    /// One folder syncs after all. What tools make in there stays out, as before.
    @Test func allButOneFolderOfAWatchedOne() async throws {
        temp.folder("Projects/web/node_modules"); temp.file("Projects/web/index.html"); temp.folder("Projects/api"); temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.folders[0].items.count == 2 })
        let desk = desk()
        await desk.open([temp["Projects"]], as: .keepOut)
        let plan = await look(desk, at: "Projects")
        plan.set(try #require(plan.offered.first { $0.name == "web" }), isOn: false)
        await plan.look()
        #expect(plan.action == "Remove 1 Item from iCloud" && plan.rules == ["node_modules/", "/*", "!/web/"])
        await desk.confirm(plan)
        plan.set(try #require(plan.rows.first { $0.entry.title == "Everything" }?.entry.items.first { $0.name == "api" }), isOn: false)
        await plan.look()
        #expect(plan.question == "Put “Projects/api” back in iCloud?" || plan.question == "Put “api” back in iCloud?", "\(plan.question)")
        #expect(plan.consequence.contains("What another line on the list keeps out stays out, in there too, as long as iFence is open.") && !plan.consequence.contains { $0.hasPrefix("New ones") }, "\(plan.consequence)")
        model.setPaused(true)
        #expect(plan.consequence.contains(Plan.paused) && !plan.consequence.contains { $0.hasPrefix("What another line") })
        model.setPaused(false)
        await plan.reset()
        #expect(temp.isFenced("Projects/api") && temp.isUntouched("Projects/web") && temp.isFenced("Projects/web/node_modules"))
        temp.folder("Projects/web/lib/node_modules"); temp.file("Projects/later.txt")
        #expect(await wait { temp.isFenced("Projects/web/lib/node_modules") && temp.isFenced("Projects/later.txt") } && temp.isUntouched("Projects/web"))
        // The way back: only what nothing else on the list keeps out.
        await plan.look()
        plan.set(try #require(plan.rows.first { $0.entry.title == "Everything" }), isOn: false)
        await plan.look()
        await desk.confirm(plan)
        #expect(temp.isUntouched("Projects/api") && temp.isUntouched("Projects/later.txt") && temp.isFenced("Projects/node_modules") && temp.isFenced("Projects/web/lib/node_modules"))
    }

    /// Whoever only wants to see whether it has worked clicks on the folder again. It must not look as if nothing had left.
    @Test func whatIsOutAlreadyIsNotCountedAgain() async throws {
        size("Projects/web/node_modules/a", 40); size("Projects/web/b.mov", 2)
        try await world.add("Projects")
        try #require(await wait { model.folders[0].items.count == 1 })
        let desk = desk()
        await desk.open([temp["Projects"]], as: .keepOut)
        let plan = await look(desk, at: "Projects")
        #expect(plan.question == "Keep everything in “Projects” out of iCloud?" && Plan.total(plan.offered) == "1 item, 2 MB" && plan.isUnclear)
        #expect(plan.notes == ["1 item, 40 MB, is out of iCloud already in there. This takes the rest out too, also your own files."] && plan.alternative == nil)
        await plan.reset()
        #expect(!plan.isUnclear && plan.notes.isEmpty)
    }

    /// Documents or iCloud Drive as a whole: one click would take everything out, and what other devices put there later as well.
    @Test(arguments: [false, true]) func whatHasToStayInICloudSaysSo(isWatched: Bool) async throws {
        temp.folder("Outside/Documents/Taxes")
        if isWatched { try await world.add("Outside/Documents") }
        let desk = desk(), before = temp.snapshot(changeTimes: true), words = "“Documents” itself has to stay in iCloud. What lies in it can stay out: choose that instead."
        await desk.open([temp["Outside/Documents"]], as: .keepOut)
        let plan = desk.page(of: temp["Outside/Documents"])
        #expect(plan.message == words && !plan.isAsking && temp.snapshot(changeTimes: true) == before)
        if !isWatched { #expect(plan.status == Plan.Status(title: "“Documents” has to stay in iCloud", sign: .warns, words: words) && !plan.canConfirm) }
        await desk.open([temp["Outside/Documents/Taxes"]], as: .keepOut)
        let page = await look(desk, at: "Outside/Documents")
        #expect(page.ticked.contains("Taxes") && page.action == "Remove 1 Item from iCloud")
    }

    /// The other Macs show these as their own Desktop and Documents, and an app keeps its files in the last one. This Mac lists them beside everything else.
    @Test(arguments: ["com~apple~CloudDocs/Desktop", "com~apple~CloudDocs/Documents", "com~apple~Pages/Documents"]) func whatOthersLookIntoHasToStay(place: String) async throws {
        let name = "Library/Mobile Documents/" + place, desk = desk()
        temp.file(name + "/a.txt")
        await desk.open([temp[name]], as: .keepOut)
        let plan = desk.page(of: temp[name])
        #expect(desk.paths == [temp[name]] && plan.status.title.hasSuffix("has to stay in iCloud") && !plan.canConfirm && temp.isUntouched(name))
    }

    /// Another folder in the one around it is in iFence already, or waits for its button.
    @Test(arguments: [false, true]) func whereTheFolderAroundItCannotBeAddedAllInItStaysOut(isWaiting: Bool) async throws {
        let name = isWaiting ? "New/Shop" : "Drive/Shop"
        temp.file(name + "/a.jpg"); temp.folder(name + "/b"); temp.folder("Empty/Shop"); temp.folder("New/Projects")
        try await world.add("Drive/Projects"); try await world.add("Empty/Projects")
        let desk = desk()
        await desk.open([temp["New/Projects"]])
        await desk.open([temp[name], temp["Empty/Shop"]], as: .keepOut)
        let plan = desk.page(of: temp[name]), empty = desk.page(of: temp["Empty/Shop"])
        #expect(plan.ticked == ["Everything"] && plan.status == Plan.Status(title: "Keep everything in “Shop” out of iCloud?", number: "2 items, 1 byte", words: ". Only the empty folder stays in iCloud."))
        #expect(empty.status == Plan.Status(title: "Keep everything in “Shop” out of iCloud?", words: "There is nothing in it yet. When something turns up, iFence keeps it out.") && empty.action == "Keep Out of iCloud" && empty.canConfirm)
        await desk.confirm(plan)
        #expect(temp.isFenced(name + "/a.jpg") && temp.isFenced(name + "/b") && temp.isUntouched(name) && plan.hasToRun)
    }

    /// Nothing is left to do, or it cannot be done now. The page says which of the two it is.
    @Test func whatFinderBringsInVain() async throws {
        temp.folder("Outside"); temp.fence("Drive/Movies", at: "2026-01-01T00:00:00Z"); temp.folder("Drive/Movies/2024"); temp.folder("Work/Projects/node_modules"); temp.folder("Drive/.Trash/Old")
        try await world.add("Work/Projects/web")
        let desk = desk()
        for (name, title, words) in [("Outside", "“Outside” is not in iCloud", "“Outside” is not in iCloud Drive, so there is nothing to keep out."),
                                     ("Drive/.Trash/Old", "“Old” cannot leave iCloud now", "“Old” is in the Trash."),
                                     ("Work/Projects/node_modules", "“node_modules” cannot leave iCloud now", "iFence can keep “node_modules” out only if it looks after “Projects”, and it already looks after “web” in there. Remove “web” from iFence first, then try again. What is out of iCloud can stay out."),
                                     ("Drive/Movies", "“Movies” is not in iCloud", "“Movies” is out of iCloud already, with everything in it."),
                                     ("Drive/Movies/2024", "“2024” is not in iCloud", "“Movies” is out of iCloud already, with everything in it."),
                                     ("Work/Projects", "“Projects” cannot leave iCloud now", "“Projects” contains “web”, which iFence looks after already. Remove “web” from iFence first, then try again. What is out of iCloud can stay out.")] {
            await desk.open([temp[name]], as: .keepOut)
            let plan = desk.page(of: temp[name])
            #expect(desk.selection == temp[name] && plan.status == Plan.Status(title: title, sign: plan.isOutside ? .good : .warns, words: words) && plan.isOutside == title.contains("not in") && !plan.canConfirm, "\(plan.status)")
            #expect(plan.isRefused && plan.whole == temp[name])   // so its button says OK, and not that another folder should be chosen
        }
    }

    /// Most of it may not be on this Mac. Nothing is downloaded, and nobody is told that it would leave now.
    @Test func whatIsOnlyInICloudFromFinder() async throws {
        temp.file("Drive/Movies/a.mov"); temp.evict("Drive/Movies/a.mov")
        let desk = desk()
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        #expect(plan.status == Plan.Status(title: "Keep “Movies” out of iCloud?", words: "It cannot leave yet, see below. iFence keeps it out as soon as it can."))
        #expect(plan.action == "Keep Out of iCloud" && plan.stuck.map(\.name) == ["Movies"])
        #expect(!plan.consequence.contains { $0.hasPrefix("What you put into it later") })   // it has no mark that would do that
        await desk.confirm(plan)
        #expect(plan.outcome == "“Movies” is still in iCloud" && plan.hasToRun && temp.isUntouched("Drive/Movies"))
        #expect(plan.whereabouts == "It is not completely on this Mac. Choose Download Now in Finder, and iFence takes it out then, as long as it is open.")
        // Beside something that has left, nobody would look for it.
        temp.folder("Two/Music"); temp.file("Two/Films/a.mov"); temp.evict("Two/Films/a.mov")
        await desk.open([temp["Two/Music"], temp["Two/Films"]], as: .keepOut)
        let two = await look(desk, at: "Two")
        await desk.confirm(two)
        #expect(two.outcome == "“Music”, 0 bytes, is out of iCloud" && two.stuckWords?.hasPrefix("“Films” is still in iCloud. It is not completely on this Mac.") == true, "\(two.outcome) | \(two.stuckWords ?? "-")")
    }

    /// A link and a file with a second name never leave. Nobody may think then that the folder in iCloud is empty.
    @Test(arguments: [false, true]) func whatNeverLeavesIsSaid(isWatched: Bool) async throws {
        temp.file("Drive/Shop/a.jpg"); temp.file("tax.pdf"); #expect(link(temp["tax.pdf"], temp["Drive/Shop/tax.pdf"]) == 0); temp.link("Drive/Shop/link", to: "/tmp")
        try await world.add(isWatched ? "Drive/Shop" : "Drive/Projects")
        let desk = desk(), name = "Drive/Shop"
        await desk.open([temp[name]], as: .keepOut)
        let plan = await look(desk, at: name)
        #expect(!([plan.status.words] + plan.consequence).contains { $0.contains("Only the empty folder") } && plan.consequence.contains { $0.hasPrefix("Do not delete the folder itself on another device") })
        if !isWatched { #expect(plan.status == Plan.Status(title: "Keep everything in “Shop” out of iCloud?", number: "1 item, 1 byte", words: ". Not everything can leave, see below.")) }
        await desk.confirm(plan)
        #expect(temp.isFenced("Drive/Shop/a.jpg") && temp.isUntouched("Drive/Shop/tax.pdf"))
        if !isWatched { #expect(plan.stuckWords == "“tax.pdf” is still in iCloud. It is left alone for now: the same file also has another name (hard link). iFence tries again when something changes.") }
        await desk.open([temp[name]], as: .keepOut)
        #expect(desk.page(of: temp[name]).result == "Everything in “Shop” is on the list already.")
    }

    /// Nothing in it can ever leave. That is something else than an empty folder.
    @Test func whereNothingCanLeave() async throws {
        temp.file("tax.pdf"); temp.folder("Drive/Shop"); temp.folder("Work"); #expect(["Drive/Shop", "Work"].allSatisfy { link(temp["tax.pdf"], temp[$0 + "/tax.pdf"]) == 0 })
        try await world.add("Drive/Projects")
        let desk = desk()
        await desk.open([temp["Drive/Shop"]], as: .keepOut)
        #expect(desk.page(of: temp["Drive/Shop"]).status == Plan.Status(title: "Keep everything in “Shop” out of iCloud?", words: "What is in it cannot leave iCloud, see below. When something else turns up, iFence keeps it out."))
        await desk.open([temp["Work/tax.pdf"]], as: .unknown)
        #expect(desk.page(of: temp["Work"]).status == Plan.Status(title: "Keep “tax.pdf” out of iCloud?", words: "It cannot leave iCloud, see below."))
    }

    // MARK: A click while a page looks, or a second one

    /// The folder with this one has a list, so all that is clicked gets a page of its own, once it is known what that list is about.
    private func slow() -> Desk {
        for number in 0..<400 { temp.folder("Drive/x/\(number)/y") }
        temp.folder("Drive/web/node_modules"); temp.file("Drive/Movies/a.mov"); temp.file("Drive/Music/a.mp3")
        temp.file("Drive/.icloudignore", "node_modules/\n" + (0..<100).map { "*x\($0)*y/\n" }.joined())
        return desk()
    }

    /// Cancel means no, also when nothing is known yet. And whoever has gone elsewhere is not fetched back.
    @Test func whoeverHasGoneOnMeanwhileIsLeftAlone() async throws {
        let desk = slow()
        try await world.add("Work")
        for isClosed in [true, false] {
            let opening = Task { await desk.open([temp["Drive/Movies"]], as: .keepOut) }
            try #require(await wait { desk.isNew(temp["Drive"]) })
            #expect(desk.page(of: temp["Drive"]).seen == nil)
            if isClosed { desk.close(temp["Drive"]) } else { desk.selection = temp["Work"] }
            await opening.value
            #expect(desk.paths == [temp["Work"]] + (isClosed ? [] : [temp["Drive/Movies"]]) && desk.selection == temp["Work"])
        }
        // The next click is about the folder around it, and the page for the first one is not made after all.
        desk.close(temp["Drive/Movies"])
        let opening = Task { await desk.open([temp["Drive/Movies"]], as: .keepOut) }
        try #require(await wait { desk.isNew(temp["Drive"]) })
        await desk.open([temp["Drive"]], as: .keepOut)
        await opening.value
        #expect(desk.paths == [temp["Work"], temp["Drive"]] && desk.selection == temp["Drive"])
    }

    /// Both are asked about. On a slow Mac, each of them can have got its own page.
    @Test func theSecondClickWhileThePageLooks() async throws {
        let desk = slow(), opening = Task { await desk.open([temp["Drive/Movies"]], as: .keepOut) }
        try #require(await wait { desk.isNew(temp["Drive"]) })
        #expect(desk.page(of: temp["Drive"]).seen == nil)
        await desk.open([temp["Drive/Music"]], as: .keepOut)
        await opening.value
        for path in desk.paths { await desk.page(of: path).look() }
        if desk.paths == [temp["Drive"]] {
            let plan = desk.page(of: temp["Drive"])
            #expect(plan.status.title == "Keep these out of iCloud?" && plan.leaving.map(\.name).sorted() == ["Movies", "Music", "web/node_modules"])
        } else {
            #expect(desk.paths == [temp["Drive/Movies"], temp["Drive/Music"]] && desk.paths.allSatisfy { desk.page(of: $0).isAboutAll && desk.page(of: $0).leaving.count == 1 })
        }
    }

    /// Between the two, a page can be on its way out while something is on its way to it. The second one is a click on something else, or adds the folder around both.
    @Test(arguments: ["Drive/Music", "Drive"]) func noClickIsLostWheneverItComes(second: String) async throws {
        temp.folder("Drive/web/node_modules"); temp.file("Drive/Movies/a.mov"); temp.file("Drive/Music/a.mp3"); temp.file("Drive/.icloudignore", "node_modules/\n")
        for pause in 0..<150 {
            let desk = desk(), opening = Task { await desk.open([temp["Drive/Movies"]], as: .keepOut) }
            try await Task.sleep(nanoseconds: UInt64(pause) * 40_000)
            await desk.open([temp[second]], as: second == "Drive" ? .add : .keepOut)
            await opening.value
            for path in desk.paths { await desk.page(of: path).look() }
            let leaving = Set(desk.paths.flatMap { desk.page(of: $0).leaving.map(\.name) })
            if second == "Drive" {
                #expect(desk.paths.contains(temp["Drive"]) && leaving.contains("web/node_modules") && !leaving.isDisjoint(with: ["Movies", "a.mov"]), "\(pause): \(desk.paths)")
            } else {
                #expect(leaving.isSuperset(of: desk.paths == [temp["Drive"]] ? ["Movies", "Music"] : ["a.mov", "a.mp3"]), "\(pause): \(desk.paths)")
            }
        }
    }

    /// While its question is open, nothing is on the list already. And after Cancel, nothing says so.
    @Test func theSameTwiceAndThenCancel() async throws {
        temp.file("Drive/A/a.txt")
        try await world.add("Drive")
        let desk = desk(), plan = await look(desk, at: "Drive")
        for (name, question) in [("Drive/A", "Keep “A” out of iCloud?"), ("Drive", "Keep everything in “Drive” out of iCloud?")] {
            for hasLooked in [false, true] {
                await desk.open([temp[name]], as: .keepOut)
                if hasLooked { await plan.look() }
                await desk.open([temp[name]], as: .keepOut)
                #expect(plan.result == nil)
                await plan.look()
                #expect(plan.isAsking && plan.question == question && plan.result == nil, "\(plan.question)")
                await plan.reset()
                #expect(!plan.isAsking && plan.result == nil && plan.message == nil && temp.isUntouched("Drive/A"))
            }
        }
        // What was said about the click before is gone as well.
        await desk.open([temp["Drive"]])
        #expect(plan.result != nil)
        plan.keepOut([temp["Work"]])
        #expect(plan.message != nil)
        await desk.open([temp["Drive"]])
        #expect(plan.result != nil && plan.message == nil)
        await plan.reset()
        #expect(plan.result == nil)
    }

    /// The same before the page has ever looked, so it does not know yet what is on the list.
    @Test(arguments: ["Drive/A", "Drive"]) func theSameTwiceDuringTheFirstLook(name: String) async throws {
        temp.file("Drive/A/a.txt")
        for number in 0..<400 { temp.folder("Drive/x/\(number)/y") }
        try await world.add("Drive", rules: "node_modules/\n" + (0..<100).map { "*x\($0)*y/\n" }.joined())
        let desk = desk(), opening = Task { await desk.open([temp[name]], as: .keepOut) }
        let plan = desk.page(of: temp["Drive"])
        try #require(await glimpse { plan.isBusy })
        await desk.open([temp[name]], as: .keepOut)
        await opening.value
        #expect(plan.result == nil)
        await plan.look()
        #expect(plan.isAsking && plan.result == nil)
        await plan.reset()
        #expect(!plan.isAsking && plan.result == nil)
        // Once it stands there, it is true.
        await desk.open([temp[name]], as: .keepOut)
        await plan.look()
        await desk.confirm(plan)
        await desk.open([temp[name]], as: .keepOut)
        #expect(plan.result == (name == "Drive" ? "Everything in “Drive” is out of iCloud already." : "“A” is out of iCloud already."))
    }

    /// A look that began before it was said must not take it away.
    @Test func whatIsSaidDuringALookStays() async throws {
        for number in 0..<400 { temp.folder("Outside/Documents/x/\(number)/y") }
        try await world.add("Outside/Documents")
        let desk = desk(), plan = await look(desk, at: "Outside/Documents")
        for isFollowing in [true, false] {
            let looking = Task { if isFollowing { await plan.follow() } else { await plan.look() } }
            try #require(await glimpse { plan.isBusy })
            #expect(!plan.keepOut([temp["Outside"]]) && plan.isBusy)
            await looking.value
            #expect(plan.message == "Choose something in “Documents”.")
            await plan.look()   // the next one does
            #expect(plan.message == nil)
        }
    }

    /// The other answer: all of the folder stays in iCloud, also when it was on the list and could not leave yet.
    @Test(arguments: [false, true]) func theOtherAnswerTakesTheFolderOffTheList(isWatched: Bool) async throws {
        temp.folder("Drive/Projects/a/node_modules"); temp.file("Drive/Projects/notes.txt"); temp.file("Drive/Projects/big.mov"); temp.evict("Drive/Projects/big.mov")
        if isWatched { try await world.add("Drive", rules: "/Projects/\n") } else { temp.file("Drive/.icloudignore", "/Projects/\n") }
        let desk = desk()
        await desk.open([temp["Drive/Projects"]], as: .keepOut)
        let plan = await look(desk, at: "Drive")
        #expect(plan.alternative != nil)
        plan.keepMadeOut()
        await plan.look()
        #expect(!plan.rules.contains("/Projects/") && plan.rules.first == "node_modules/" && plan.leaving.map(\.name) == ["Projects/a/node_modules"])
        await desk.confirm(plan)
        lchflags(temp["Drive/Projects/big.mov"], 0)
        model.rescan()
        temp.folder("Drive/Projects/b/node_modules")
        #expect(await wait { temp.isFenced("Drive/Projects/b/node_modules") } && temp.isFenced("Drive/Projects/a/node_modules") && temp.isUntouched("Drive/Projects") && temp.isUntouched("Drive/Projects/big.mov"))
    }

    /// The lines are there, and wait for Resume. The answer must not look as if it had failed.
    @Test func theOtherAnswerWhilePaused() async throws {
        try await world.add("Drive", rules: RuleSet.allCases.flatMap(\.rules).joined(separator: "\n"))
        model.setPaused(true)
        temp.folder("Drive/Projects/a/node_modules")
        let desk = desk()
        await desk.open([temp["Drive/Projects"]], as: .keepOut)
        let plan = await look(desk, at: "Drive")
        plan.keepMadeOut()
        #expect(!plan.isAsking && plan.result == "That is on the list already. " + Plan.paused)
    }

    /// The page was about something in it, and hides what is none of its business. After that, all of it is.
    @Test(arguments: [false, true]) func moreThanWhatWasClicked(isTyped: Bool) async throws {
        temp.folder("Drive/Shop/old"); temp.file("Drive/Shop/a.jpg"); temp.file("Drive/Shop/b.mov"); temp.evict("Drive/Shop/b.mov")
        try await world.add("Drive/Projects")
        let desk = desk()
        await desk.open([temp["Drive/Shop/old"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive/Shop"])
        #expect(plan.ticked == ["old"] && plan.stuck.isEmpty)
        if isTyped { plan.add(["b.mov"]) } else { await desk.open([temp["Drive/Shop"]], as: .keepOut) }
        await plan.look()
        #expect(plan.stuck.map(\.name) == ["b.mov"] && plan.status.words.hasSuffix("Not everything can leave yet, see below."), "\(plan.status)")
        await desk.confirm(plan)
        #expect(plan.stuckWords?.hasPrefix("“b.mov” is still in iCloud.") == true)
    }

    /// Add means as usual, whatever was asked about the folder before. What was chosen in it keeps its tick.
    @Test(arguments: [Desk.Wish.add, .unknown]) func aFolderIsAddedWhileAQuestionIsOpen(wish: Desk.Wish) async throws {
        temp.folder("Drive/Movies"); temp.folder("Drive/web/node_modules"); temp.folder("Shop/web/node_modules"); temp.file("Shop/a.jpg")
        let desk = desk()
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        await desk.open([temp["Drive"]], as: wish)
        let plan = await look(desk, at: "Drive")
        #expect(desk.paths == [temp["Drive"]] && plan.leaving.map(\.name).sorted() == ["Movies", "web/node_modules"] && plan.rules.count == 1 + RuleSet.allCases.flatMap(\.rules).count)
        // The question was about all of it. That is not what somebody means who adds it.
        try await world.add("Projects")
        await desk.open([temp["Shop"]], as: .keepOut)
        #expect(desk.page(of: temp["Shop"]).isAboutAll)
        await desk.open([temp["Shop"]], as: wish)
        let shop = await look(desk, at: "Shop")
        #expect(!shop.isAboutAll && shop.leaving.map(\.name) == ["web/node_modules"])
    }

    /// The other way round, the last click is the one that counts as well.
    @Test func aFolderThatWaitsIsClicked() async throws {
        temp.folder("Drive/Shop")
        try await world.add("Drive/Projects")
        let desk = desk()
        await desk.open([temp["Drive/Shop"]])
        await desk.open([temp["Drive/Shop"]], as: .keepOut)
        let plan = await look(desk, at: "Drive/Shop")
        #expect(plan.status == Plan.Status(title: "Keep everything in “Shop” out of iCloud?", words: "There is nothing in it yet. When something turns up, iFence keeps it out.") && plan.action == "Keep Out of iCloud")
    }

    /// Everything comes along again, also what was taken out of it before. That can be taken out once more.
    @Test func aTickThatWasTakenAwayBefore() async throws {
        temp.folder("Drive/Shop/node_modules"); temp.file("Drive/Shop/a.txt")
        try await world.add("Drive/Projects")
        let desk = desk()
        await desk.open([temp["Drive/Shop"]])
        let plan = await look(desk, at: "Drive/Shop")
        for isAgain in [false, true] {
            if isAgain { await desk.open([temp["Drive/Shop"]], as: .keepOut) }
            await plan.look()
            #expect(plan.leaving.map(\.name).sorted() == (isAgain ? ["a.txt", "node_modules"] : ["node_modules"]))
            plan.set(try #require(plan.offered.first { $0.name == "node_modules" }), isOn: false)
            await plan.look()
            #expect(plan.leaving.map(\.name) == (isAgain ? ["a.txt"] : []))
        }
    }

    /// The same folder may have been added a moment ago, and still wait for its button.
    @Test func oneQuestionAboutAFolderIsEnough() async throws {
        temp.folder("Drive/Projects/node_modules")
        let desk = desk()
        await desk.open([temp["Drive/Projects"]])
        await desk.open([temp["Drive/Projects"]], as: .keepOut)
        #expect(desk.paths == [temp["Drive"]] && desk.page(of: temp["Drive"]).ticked == ["Projects"])
    }

    /// Whoever clicks on a folder with projects may only mean what fills iCloud in there.
    @Test func onlyWhatToolsHaveMadeInIt() async throws {
        temp.folder("Drive/Projects/a/node_modules"); temp.folder("Drive/Projects/b/node_modules"); temp.folder("Drive/Projects/b/.venv"); temp.folder("Drive/Movies"); temp.folder("Drive/web/node_modules")
        let desk = desk()
        await desk.open([temp["Drive/Projects"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        #expect(plan.made.map(\.name).sorted() == ["a/node_modules", "b/.venv", "b/node_modules"] && plan.isUnclear && plan.chosen.map(\.entry.title) == ["Projects"])
        #expect(plan.alternative?.title == "Only what tools have made should stay out" && plan.alternative?.words == "node_modules, .venv: 0 bytes. Your own files keep syncing. iFence then looks for the same in all of “Drive”.")
        // The folder around it stays the one that iFence looks after, so whatever is chosen next can get its tick there as well.
        plan.keepMadeOut()
        await plan.look()
        #expect(desk.paths == [temp["Drive"]] && plan.ticked == ["Web packages and build files", "Python packages and caches", "Terraform plug-ins"] && plan.action == "Remove 4 Items from iCloud")
        #expect(plan.status.words == ", in “Drive” were made by tools, which can make them again. Your own files keep syncing." && !plan.isUnclear && plan.alternative == nil && plan.whole == nil)
        await desk.confirm(plan)
        #expect(temp.isFenced("Drive/web/node_modules") && temp.isFenced("Drive/Projects/b/.venv") && temp.isUntouched("Drive/Projects"))
        // Movies has nothing of that kind, and keeps its tick. The question stays one question.
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        let watched = await look(desk, at: "Drive")
        #expect(watched.isAsking && watched.alternative == nil && !watched.isUnclear)
    }

    /// The second click, when iFence looks after the folder around it already. Two projects at once, and something that is no project.
    @Test func theOtherAnswerInAWatchedFolder() async throws {
        temp.folder("Drive/web/node_modules"); temp.folder("Drive/api/.venv"); temp.folder("Drive/Movies"); temp.file("Drive/keep.zip")
        try await world.add("Drive", rules: "*.zip\n!keep.zip\n")
        let desk = desk()
        await desk.open(["web", "api", "Movies"].map { temp["Drive/" + $0] }, as: .keepOut)
        let plan = await look(desk, at: "Drive")
        #expect(plan.isAsking && plan.offered.map(\.name).sorted() == ["Movies", "api", "web"] && plan.made.map(\.name).sorted() == [".venv", "node_modules"] && plan.isUnclear)
        plan.keepMadeOut()
        await plan.look()
        #expect(plan.isAsking && plan.offered.map(\.name).sorted() == ["Movies", "api/.venv", "web/node_modules"] && plan.alternative == nil && !plan.isUnclear)
        await plan.reset()
        // The same after all of it was chosen. An exception on the list is back then.
        await desk.open([temp["Drive"]], as: .keepOut)
        let all = await look(desk, at: "Drive")
        #expect(all.rules == ["*.zip", "!keep.zip", "/*"] && all.made.count == 2 && all.exceptions.map(all.words) == ["another line on the list wins over it"])
        all.keepMadeOut()
        await all.look()
        #expect(all.rules.first == "*.zip" && all.rules.last == "!keep.zip" && !all.rules.contains("/*") && all.offered.map(\.name).sorted() == ["api/.venv", "web/node_modules"], "\(all.rules)")
    }

    /// Of two folders in different places, one can lie in the folder around the other. After the first button, the second one could not be added any more.
    @Test func oneQuestionForWhatLiesFurtherDown() async throws {
        temp.folder("Drive/Projects/dist"); temp.folder("Drive/Movies"); temp.folder("Drive/Letters/old")
        let desk = desk()
        await desk.open([temp["Drive/Projects/dist"], temp["Drive/Movies"]], as: .keepOut)
        #expect(desk.paths == [temp["Drive"]] && desk.page(of: temp["Drive"]).ticked.sorted() == ["Movies", "Projects/dist"])
        await desk.open([temp["Drive/Letters/old"]], as: .keepOut)
        #expect(desk.paths == [temp["Drive"]] && desk.page(of: temp["Drive"]).ticked.sorted() == ["Letters/old", "Movies", "Projects/dist"])
    }

    /// The people it is shared with lose it, and nobody would look for that in a grey line that is always there.
    @Test func whatIsSharedSaysSo() async throws {
        temp.folder("Drive/Team"); temp.folder("Drive/Movies")
        let sharing = Model(defaults: Settings(), isInICloud: { _ in true }, isShared: { $0.hasSuffix("/Team") }, notify: { _ in }), plan = Plan(model: sharing)
        await plan.choose(temp["Drive"], whole: temp["Drive/Team"])
        #expect(plan.consequence.prefix(2) == ["Files stay on this Mac but disappear from iCloud and your other devices. This Mac then has the only copy. The people you share it with lose it too.",
                                               "You can put it back at any time, but may have to share it again."])
        let other = Plan(model: sharing)
        await other.choose(temp["Drive"], whole: temp["Drive/Movies"])
        #expect(other.consequence.contains { $0.hasPrefix("People you share the folder with lose") })
    }

    /// What holds without iFence, and what does not.
    @Test func whatHappensToNewFilesIsSaid() async throws {
        temp.folder("Drive/Movies"); temp.file("Drive/a.xlsx"); temp.folder("Photos.photoslibrary/originals")
        let desk = desk()
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        #expect(plan.consequence.contains("What you put into it later stays out too. If it is deleted and made again, the new one stays out only while iFence is open.") && !plan.hasToRun)
        plan.keepOut([temp["Drive/a.xlsx"]])
        await plan.look()
        #expect(plan.consequence.contains("When an app saves them anew, they stay out too, as long as iFence is open.") && plan.hasToRun)
        // What Finder shows as one file is one, although it is a folder on the disk. No list may be written into it.
        await desk.open([temp["Photos.photoslibrary"]], as: .unknown)
        #expect(desk.page(of: temp.path).ticked == ["Photos.photoslibrary"] && isFile(temp["Photos.photoslibrary"]))
        await desk.open([temp["Photos.photoslibrary/originals"]], as: .keepOut)
        #expect(desk.paths.allSatisfy { !$0.hasSuffix(".photoslibrary") })
    }

    // MARK: Dragged onto the window

    /// Whoever drags a folder there wants to add it. That must never become the question whether all of it should leave iCloud.
    @Test func aFolderOnTheWindowIsAdded() async throws {
        temp.file("Projects/notes.txt"); temp.folder("Projects/web/node_modules")
        let desk = desk()
        #expect(!desk.drop([]) && !desk.drop([URL(string: "https" + "://example.com")!]) && desk.drop([URL(fileURLWithPath: temp["Projects"])]))
        try #require(await wait { desk.paths == [temp["Projects"]] && desk.page(of: temp["Projects"]).canConfirm })
        let plan = desk.page(of: temp["Projects"])
        #expect(plan.whole == nil && !plan.isAboutAll && plan.leaving.map(\.name) == ["web/node_modules"])
    }

    /// Looking can take a while, and until then the window must not go on showing something else.
    @Test func thePageOfTheFolderIsThereAtOnce() async throws {
        temp.file("Slow/.icloudignore", (0..<300).map { "*x\($0)*y/\n" }.joined()); temp.folder("Slow/build")
        for number in 0..<60 { temp.folder("Slow/\(number)") }
        try await world.add("Work"); _ = try Scan(of: temp["Slow"]).apply(); model.add(temp["Slow"])
        let desk = desk(), opening = Task { await desk.open([temp["Slow/build"]], as: .unknown) }
        try #require(await wait { desk.selection == temp["Slow"] })
        #expect(desk.page(of: temp["Slow"]).seen == nil)
        await opening.value
        #expect(desk.page(of: temp["Slow"]).ticks.typed == ["/build/"])
    }

    /// It is looked after there, so the place where it was can leave the list.
    @Test func aFolderThatWasMovedIntoAWatchedOne() async throws {
        temp.folder("Shop/node_modules"); temp.folder("Projects")
        try await world.add("Shop"); try await world.add("Projects")
        try #require(await wait { temp.isFenced("Shop/node_modules") })
        rename(temp["Shop"], temp["Projects/Shop"])
        model.rescan()
        try #require(await wait { model.folders.first?.newPlace == temp["Projects/Shop"] })
        let desk = desk()
        await desk.open([temp["Projects/Shop"]], insteadOf: temp["Shop"])
        #expect(desk.paths == [temp["Projects"]] && desk.page(of: temp["Projects"]).ticks == Plan.Ticks() && temp.isFenced("Projects/Shop/node_modules"))
        try #require(await wait { model.folders.first?.items.map(\.name) == ["Shop/node_modules"] && model.state == .normal })
    }

    /// The folder around it gets a list with this one line, and the user sees that first.
    @Test func allOfAFolderCanStayOut() async throws {
        temp.file("Drive/Shop/photo.jpg"); temp.folder("Drive/web/node_modules")
        let desk = desk(), before = temp.snapshot(changeTimes: true)
        await desk.open([temp["Drive/Shop"]])
        await desk.open([temp["Drive/Shop"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        #expect(desk.paths == [temp["Drive"]] && desk.selection == temp["Drive"] && plan.ticked == ["Shop"] && plan.action == "Remove 1 Item from iCloud")
        #expect(temp.snapshot(changeTimes: true) == before && plan.rows.count == 4)   // the usual kinds are there, without a tick
        await desk.confirm(plan)
        #expect(temp.isFenced("Drive/Shop") && temp.isUntouched("Drive/web/node_modules") && model.folders.map(\.path) == [temp["Drive"]])
        #expect(RuleFile.load(from: temp["Drive"])?.ruleTexts == ["/Shop/"])
    }

    /// iFence cannot look after a folder around another one that it looks after.
    @Test func theFolderAroundItMayNotBeFree() async throws {
        temp.folder("Drive/Shop"); temp.folder("Other/Shop"); temp.folder("Outside/Shop")
        try await world.add("Drive/Projects")
        let desk = desk()
        await desk.open(["Drive/Shop", "Other/Shop", "Outside/Shop"].map { temp[$0] })
        #expect(desk.page(of: temp["Drive/Shop"]).around == Model.Place(path: temp["Drive"], isFree: false))
        #expect(desk.page(of: temp["Other/Shop"]).around == Model.Place(path: temp["Other"], isFree: true))
        #expect(desk.page(of: temp["Outside/Shop"]).around == nil)   // not in iCloud
    }

    /// A folder that is added keeps syncing itself, and a file cannot be added at all. Nobody has to know that who drags one of them onto the window.
    @Test func whatShouldStayOutItselfIsFoundInItsFolder() async throws {
        temp.file("Shop/photo.jpg"); temp.file("Shop/movie.mov"); temp.folder("web/node_modules")
        let desk = desk(), before = temp.snapshot(changeTimes: true)
        await desk.open(["Shop/photo.jpg", "Shop/movie.mov", "web/node_modules"].map { temp[$0] }, as: .unknown)
        #expect(desk.paths == [temp["Shop"], temp["web"]] && desk.selection == temp["Shop"])
        let shop = desk.page(of: temp["Shop"]), web = desk.page(of: temp["web"])
        await shop.look()
        #expect(shop.ticked == ["photo.jpg", "movie.mov"] && shop.action == "Remove 2 Items from iCloud")
        #expect(web.ticked == ["Web packages and build files", "Python packages and caches", "Terraform plug-ins"] && web.action == "Remove 1 Item from iCloud")
        #expect(temp.snapshot(changeTimes: true) == before)
        // In whatever order they come, each of them has its tick.
        temp.file("Mixed/a.mov"); temp.folder("Mixed/node_modules"); temp.file("Mixed/b.mov")
        await desk.open(["Mixed/a.mov", "Mixed/node_modules", "Mixed/b.mov"].map { temp[$0] }, as: .unknown)
        let mixed = desk.page(of: temp["Mixed"])
        await mixed.look()
        #expect(mixed.ticked == ["a.mov", "node_modules", "b.mov"] && mixed.action == "Remove 3 Items from iCloud")
    }

    /// Finder keeps the icon of a folder in a file whose name ends with a line break, and that fits in no line.
    @Test func aNameThatFitsInNoLineDoesNotStopTheOthers() async throws {
        let names = ["one.mov", "Icon\r", "two.mov"]
        for name in names { temp.file("Shop/" + name); temp.file("Work/" + name) }
        try await world.add("Work")
        let desk = desk()
        for folder in ["Shop", "Work"] {
            await desk.open(names.map { temp[folder + "/" + $0] }, as: .unknown)
            #expect(await look(desk, at: folder).ticks.typed == ["/one.mov", "/two.mov"], "\(folder)")
        }
        let plan = desk.page(of: temp["Work"])
        #expect(!plan.keepOut([temp["Work/Icon\r"]]) && plan.message == "No line can be written for the name “Icon”.")
    }

    @Test func whereTheFolderAroundItCannotBeAddedItSaysSo() async throws {
        temp.file("Drive/photo.jpg"); temp.folder("Drive/node_modules/.next"); temp.file("Drive/node_modules/a.js")
        try await world.add("Drive/Projects")
        let desk = desk(), names = ["photo.jpg", "node_modules"]
        func why(_ name: String) -> String { "iFence can keep “\(name)” out only if it looks after “Drive”, and it already looks after “Projects” in there. Remove “Projects” from iFence first, then try again. What is out of iCloud can stay out." }
        // What a tool has made is one thing, also for whoever has gone into it.
        await desk.open((names + ["node_modules/a.js", "node_modules/.next"]).map { temp["Drive/" + $0] }, as: .unknown)
        #expect(names.map { desk.page(of: temp["Drive/" + $0]).message } == names.map(why) && desk.paths.count == 3)
        let photo = desk.page(of: temp["Drive/photo.jpg"])
        #expect(photo.isRefused && !photo.canConfirm)
        // Whoever has followed that can try again.
        model.stopWatching(temp["Drive/Projects"])
        await desk.open([temp["Drive/photo.jpg"]], as: .unknown)
        #expect(desk.page(of: temp["Drive"]).ticked == ["photo.jpg"])
        await desk.open([temp["Drive/node_modules/.next"]], as: .keepOut)
        #expect(desk.page(of: temp["Drive"]).ticked.sorted() == ["node_modules", "photo.jpg"])
    }

    /// The folder around it can bring a list, from another Mac for example. Nobody has clicked on what that one is about.
    @Test func otherListsTakeNothingAlong() async throws {
        temp.folder("Drive/Movies"); temp.file("Drive/Movies/a.mov"); temp.file("Drive/Projects/.icloudignore", "dist/\n"); temp.folder("Drive/Projects/dist")
        temp.folder("Work/Movies"); temp.file("Work/Movies/a.mov"); temp.file("Work/.icloudignore"); chmod(temp["Work/.icloudignore"], 0)
        for place in ["Drive", "Work"] {
            let desk = desk()
            await desk.open([temp[place + "/Movies"]], as: .keepOut)
            let plan = desk.page(of: temp[place + "/Movies"])
            #expect(desk.paths == [temp[place + "/Movies"]] && desk.selection == desk.paths[0] && plan.status.title == "Keep everything in “Movies” out of iCloud?" && plan.leaving.map(\.name) == ["a.mov"], "\(place)")
        }
        // One that is about everything there takes the most of all.
        for (place, rule) in [("Slash", "/*"), ("Star", "*")] {
            temp.file(place + "/A/a.txt"); temp.file(place + "/b.txt"); temp.file(place + "/.icloudignore", rule + "\n")
            let desk = desk()
            await desk.open([temp[place + "/A"]], as: .keepOut)
            #expect(desk.paths == [temp[place + "/A"]] && desk.page(of: desk.paths[0]).leaving.map(\.name) == ["a.txt"], "\(place)")
        }
        // Nor on what it will be about as soon as somebody downloads it.
        temp.folder("Old/Notes"); temp.file("Old/Videos/a.mov"); temp.evict("Old/Videos/a.mov"); temp.file("Old/.icloudignore", "Videos/\n")
        temp.folder("Far/Notes"); temp.folder("Far/Videos"); temp.evict("Far/Videos"); temp.file("Far/.icloudignore", "*.mov\n")
        for place in ["Old", "Far"] {
            let desk = desk()
            await desk.open([temp[place + "/Notes"]], as: .keepOut)
            #expect(desk.paths == [temp[place + "/Notes"]] && !desk.page(of: desk.paths[0]).status.words.contains("Everything else keeps syncing"), "\(place)")
            // A file has no page of its own, so the page of the folder says what else there is.
            temp.file(place + "/a.zip")
            await desk.open([temp[place + "/a.zip"]], as: .keepOut)
            let plan = await look(desk, at: place)
            #expect(plan.leftAlone.map(\.name) == (place == "Old" ? ["Videos"] : []) && (plan.unseenWords != nil) == (place == "Far"), "\(place)")
            #expect(plan.status.title == "Keep “a.zip” out of iCloud?" && plan.status.words == ", in “\(place)”. " + (place == "Old" ? "Not everything can leave yet, see below." : "Everything else keeps syncing."), "\(plan.status)")
        }
        // Where they do not, the folder around can take it, and says nothing about others that cannot leave.
        try FileManager.default.removeItem(atPath: temp["Drive/Projects/.icloudignore"])
        temp.folder("Drive/secret"); chmod(temp["Drive/secret"], 0)
        defer { chmod(temp["Drive/secret"], 0o700) }
        let desk = desk()
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        #expect(desk.paths == [temp["Drive"]] && plan.status.title == "Keep “Movies” out of iCloud?" && plan.leftAlone.isEmpty && plan.status.words.hasSuffix("Everything else keeps syncing."))
    }

    /// What was clicked cannot leave yet, and the one thing that can is on a list from before. Nobody has asked for that one.
    @Test func whatNobodyHasClickedIsNotTheQuestion() async throws {
        temp.file("Drive/.icloudignore", "node_modules/\n"); temp.folder("Drive/node_modules"); temp.file("Drive/film.mov"); temp.evict("Drive/film.mov")
        let desk = desk()
        await desk.open([temp["Drive/film.mov"]], as: .keepOut)
        let plan = await look(desk, at: "Drive")
        #expect(plan.leaving.map(\.name) == ["node_modules"] && plan.status.title == "Keep these out of iCloud?" && plan.status.words.contains("Not everything can leave yet, see below."), "\(plan.status)")
    }

    /// The button of a list that waits for the user would have said yes to both.
    @Test func aListThatWaitsComesFirst() async throws {
        temp.folder("Projects/old"); temp.file("Projects/a.txt")
        try await world.add("Projects")
        temp.file("Projects/.icloudignore", "node_modules/\n*.zip\n")
        try #require(await wait { model.folders[0].needsAttention })
        let desk = desk(), plan = desk.page(of: temp["Projects"])
        for (path, name) in [("Projects/old", "“old”"), ("Projects", "“Projects”")] {
            await desk.open([temp[path]], as: .keepOut)
            #expect(!plan.hasChanges && plan.message == "First decide about the list. Then choose \(name) once more." && plan.rules == ["node_modules/", "*.zip"], "\(path)")
        }
        await desk.confirm(plan)
        await desk.open([temp["Projects/old"]], as: .keepOut)
        #expect(await look(desk, at: "Projects").isAsking && plan.message == nil)
    }

    /// Nobody should have to remember that something else was asked before.
    @Test func aQuestionInAWatchedFolderIsNotForgotten() async throws {
        temp.folder("Projects/out"); temp.folder("Drive/Movies")
        try await world.add("Projects")
        let desk = desk()
        await desk.open([temp["Projects/out"]], as: .keepOut)
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        #expect(desk.selection == temp["Drive"] && desk.waiting == temp["Drive"])
        await desk.confirm(desk.page(of: temp["Drive"]))
        #expect(desk.waiting == temp["Projects"])
        await look(desk, at: "Projects").reset()
        #expect(desk.waiting == nil)
    }

    /// A second click comes while the first one still waits, or while its button works.
    @Test func theSecondClickIsAboutTheSame() async throws {
        temp.folder("Org/Projects/node_modules"); temp.file("Org/a.txt")
        let desk = desk()
        await desk.open([temp["Org/Projects"]])
        await desk.open([temp["Org"]], as: .keepOut)   // the first one lies in there
        #expect(desk.paths == [temp.path] && desk.page(of: temp.path).ticked == ["Org"])
        await desk.replace(temp.path, with: [temp["Org/Projects"]])
        let plan = desk.page(of: temp["Org/Projects"])
        async let isAdded: Void = desk.confirm(plan)
        while !plan.isApplying { await Task.yield() }
        await desk.open([temp["Org/Projects"]], as: .keepOut)
        await isAdded
        #expect(desk.paths == [temp["Org/Projects"]] && model.folders.count == 1)
        // On a page that still waits, the same question stands there once more, and nothing says that it was done.
        try await world.add("Drive/Projects"); temp.folder("Drive/Shop")
        for _ in 1...2 { await desk.open([temp["Drive/Shop"]], as: .keepOut) }
        let shop = desk.page(of: temp["Drive/Shop"])
        #expect(shop.result == nil && shop.status.title == "Keep everything in “Shop” out of iCloud?" && shop.canConfirm)
    }

    /// "untitled folder" gets its name while its question is open.
    @Test func whatIsGoneBeforeTheAnswer() async throws {
        temp.folder("Drive/untitled folder"); temp.folder("Drive/Music"); temp.folder("Projects/new")
        let desk = desk(), rename = { [temp] (old: String, new: String) in try FileManager.default.moveItem(atPath: temp[old], toPath: temp[new]) }
        await desk.open([temp["Drive/untitled folder"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        try rename("Drive/untitled folder", "Drive/Clips")
        await plan.follow()
        #expect(plan.isRefused && !plan.canConfirm && plan.status.title == "“untitled folder” cannot leave iCloud now" && plan.status.words == "“untitled folder” is not there any more. It was renamed, moved or deleted.")
        try rename("Drive/Clips", "Drive/untitled folder")
        await plan.follow()
        #expect(await wait { plan.canConfirm } && plan.message == nil && plan.status.title == "Keep “untitled folder” out of iCloud?")
        // Something else is left to ask about.
        await desk.open([temp["Drive/Music"]], as: .keepOut)
        try rename("Drive/untitled folder", "Drive/Clips")
        await plan.look()
        #expect(plan.canConfirm && plan.ticked == ["Music"] && plan.message?.hasPrefix("“untitled folder” is not there any more.") == true)
        // The same in a watched folder.
        try await world.add("Projects")
        await desk.open([temp["Projects/new"]], as: .keepOut)
        try rename("Projects/new", "Projects/Clips")
        let page = await look(desk, at: "Projects")
        #expect(!page.isAsking && page.message?.hasPrefix("“new” is not there any more.") == true)
        page.add(["/to-come/"])
        #expect(await look(desk, at: "Projects").isAsking && page.message == nil)   // what was typed can be about something to come
    }

    /// No line can be written for a name with a line break. All that lies in it can stay out all the same.
    @Test func aNameThatNoLineFits() async throws {
        temp.file("Drive/a\nb/film.mov")
        let desk = desk()
        await desk.open([temp["Drive/a\nb"]], as: .keepOut)
        #expect(desk.paths == [temp["Drive/a\nb"]] && desk.page(of: temp["Drive/a\nb"]).leaving.map(\.name) == ["film.mov"])
        // A file has no list of its own. The others are asked about all the same, and the page goes on saying why this one is not.
        temp.file("Work/one.mov"); temp.file("Work/a\nb.mov"); temp.file("Shop/a\nb.mov")
        try await world.add("Work")
        await desk.open([temp["Work/one.mov"], temp["Work/a\nb.mov"]], as: .unknown)
        let work = desk.page(of: temp["Work"])
        await work.catchUp()
        #expect(work.offered.map(\.name) == ["one.mov"] && work.message?.hasPrefix("No line can be written for the name") == true)
        await desk.open([temp["Shop/a\nb.mov"]], as: .unknown)
        #expect(desk.selection.map { desk.page(of: $0).message?.hasPrefix("No line can be written for the name") } == true)
    }

    /// The page that says what was done is not in the way of the next question.
    @Test func somethingFromFinderRightAfterAdding() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/build")
        let desk = desk()
        await desk.open([temp["Projects"]])
        await desk.confirm(desk.page(of: temp["Projects"]))
        #expect(desk.page(of: temp["Projects"]).done != nil)
        await desk.open([temp["Projects/build"]], as: .unknown)
        let plan = await look(desk, at: "Projects")
        #expect(plan.isReview && plan.isAsking && plan.action == "Remove 1 Item from iCloud" && plan.offered.map(\.name) == ["build"])
    }

    /// The button takes a while, or could not do everything, and its page says so. What Finder brings meanwhile is a question of its own.
    @Test(arguments: [false, true]) func whatFinderBringsMeanwhileIsNotLost(hasFailed: Bool) async throws {
        for number in 0..<100 { temp.folder("Projects/\(number)/build") }
        temp.folder("Projects/out")
        try await world.add("Projects")
        try #require(await wait { model.folders.first?.isKnown == true })
        if hasFailed { try #require(run("/bin/chmod", ["+a", "everyone deny writeextattr", temp["Projects/7/build"]]).status == 0) }
        let desk = desk(), plan = await look(desk, at: "Projects")
        plan.add(["build/"])
        await plan.look()
        let working = Task { await desk.confirm(plan) }
        #expect(await glimpse { plan.isApplying })
        if hasFailed { await working.value; #expect(plan.done?.count == 99) }
        await desk.open([temp["Projects/out"]], as: .unknown)
        await working.value
        await plan.look()
        #expect(plan.done == nil && plan.isAsking && plan.offered.map(\.name) == ["out"] && temp.isFenced("Projects/0/build"))
    }

    /// The page may still say what was done a while ago. The notification is about something else.
    @Test func aNotificationLeadsToWhatItIsAbout() async throws {
        temp.folder("Projects/node_modules")
        let desk = desk()
        await desk.open([temp["Projects"]])
        await desk.confirm(desk.page(of: temp["Projects"]))
        #expect(desk.page(of: temp["Projects"]).done?.count == 1)
        temp.file("Projects/.icloudignore", "*.zip\n")
        try #require(await wait { model.state == .attention })
        await desk.show(temp["Projects"])
        let plan = desk.page(of: temp["Projects"])
        #expect(!desk.isNew(temp["Projects"]) && plan.done == nil && plan.status.title == "The list of “Projects” was changed" && plan.canUndoNews)
        await desk.open([temp["New"]])
        await desk.show(temp["New"])   // one that still waits for its button stays as it is
        #expect(desk.selection == temp["New"] && desk.isNew(temp["New"]))
    }

    /// The folder around it may be waiting for an answer itself.
    @Test func allOfAFolderCanStayOutOfOneThatIsNotAddedYet() async throws {
        temp.file("Drive/Shop/photo.jpg"); temp.folder("Drive/web/node_modules")
        let desk = desk()
        await desk.open([temp["Drive"], temp["Drive/Shop"]])
        await desk.open([temp["Drive/Shop"]], as: .keepOut)
        let plan = desk.page(of: temp["Drive"])
        await plan.look()
        #expect(desk.paths == [temp["Drive"]] && desk.selection == temp["Drive"] && plan.ticked == ["Web packages and build files", "Python packages and caches", "Terraform plug-ins", "Shop"])
    }

    @Test func aFolderThatIsNotThereSaysSo() async throws {
        let desk = desk()
        await desk.open([temp["gone"]])
        #expect(desk.paths == [temp["gone"]] && desk.page(of: temp["gone"]).message == "This folder was not found, or there is no access to it.")
    }

    @Test func ticksSurviveALookAtAnotherFolder() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { temp.isFenced("Projects/node_modules") })
        let desk = desk(), plan = await look(desk, at: "Projects")
        #expect(!plan.hasChanges)
        plan.set(try #require(plan.rows.first), isOn: false)
        desk.selection = temp["Work"]
        #expect(desk.page(of: temp["Projects"]) === plan && plan.hasChanges)
        await plan.look()
        await desk.confirm(plan)
        #expect(!plan.hasChanges && temp.isUntouched("Projects/node_modules"))
        model.stopWatching(temp["Projects"])
        try await world.add("Projects")
        #expect(desk.page(of: temp["Projects"]) !== plan)   // another folder may be there now
    }

    /// Whoever takes a tick away again must not be asked about the one before.
    @Test func cancelTakesEveryTickBackAtOnce() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/dist")
        try await world.add("Projects", rules: "node_modules/\ndist/\n")
        try #require(await wait { model.itemCount == 2 })
        let plan = await look(desk(), at: "Projects"), rows = plan.rows
        plan.set(rows[0], isOn: false)
        await plan.look()
        async let reset: Void = plan.reset()
        try #require(await wait { !plan.isAsking })
        plan.set(rows[1], isOn: false)
        _ = await reset
        await plan.look()
        #expect(plan.isAsking && plan.returns.map(\.item.name) == ["dist"] && plan.ticked == ["node_modules"])
    }

    /// One click is enough as long as it changes nothing in iCloud.
    @Test func theChangesOfOthersAreUndoneAtOnce() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        temp.file("Projects/.icloudignore", "*.zip\n"); temp.file("Projects/photos.zip")
        try #require(await wait { model.state == .attention })
        let desk = desk(), plan = await look(desk, at: "Projects")
        await desk.undo(plan)
        #expect(RuleFile.load(from: temp["Projects"])?.ruleTexts == ["node_modules/"] && temp.isUntouched("Projects/photos.zip") && temp.isFenced("Projects/node_modules"))
        try #require(await wait { model.state == .normal })
        // Something that the list of before keeps out has turned up meanwhile.
        temp.file("Projects/.icloudignore", "*.zip\n")
        try #require(await wait { model.state == .attention })
        temp.folder("Projects/web/node_modules")
        await plan.follow()
        try #require(await wait { plan.canConfirm })
        await desk.undo(plan)
        #expect(plan.action == "Remove 1 Item from iCloud" && temp.isUntouched("Projects/web/node_modules") && !plan.canUndoNews)
        #expect(RuleFile.load(from: temp["Projects"])?.ruleTexts == ["*.zip"])   // nothing is written before the user has said yes
        try #require(await wait { plan.canConfirm })
        await desk.confirm(plan)
        #expect(temp.isFenced("Projects/web/node_modules") && RuleFile.load(from: temp["Projects"])?.ruleTexts == ["node_modules/"])
    }

    /// To say no to one list is no yes to the other one.
    @Test func undoingIsAboutTheListOfTheFolderAlone() async throws {
        temp.file("Projects/web/.icloudignore", "tmp/\n!/keep/\n"); temp.file("Projects/web/a.psd"); temp.file("Projects/b.zip")
        try await world.add("Projects")
        try #require(await wait { model.folders.first?.isKnown == true })
        temp.file("Projects/.icloudignore", "node_modules/\n*.zip\n"); temp.file("Projects/web/.icloudignore", "tmp/\n*.psd\n!/keep/\n")
        try #require(await wait { model.folders.first?.review.count == 2 })
        let desk = desk(), plan = await look(desk, at: "Projects")
        await desk.undo(plan)
        let main = try #require(RuleFile.load(from: temp["Projects"])), other = try #require(RuleFile.load(from: temp["Projects/web"]))
        #expect(main.ruleTexts == ["node_modules/"] && main.state == .approved && other.ruleTexts == ["tmp/", "*.psd", "!/keep/"] && other.state == .notApproved)
        #expect(model.approvedRules[temp["Projects/web/.icloudignore"]] == ["tmp/", "!/keep/"] && !plan.canUndoNews && plan.acceptsNews && plan.action == "Accept and Remove 1 Item from iCloud")
        temp.folder("Projects/a/node_modules")
        #expect(await wait { temp.isFenced("Projects/a/node_modules") } && temp.isUntouched("Projects/web/a.psd") && temp.isUntouched("Projects/b.zip"))
        try #require(await wait { model.folders.first?.review.count == 1 })
        #expect(plan.status.words.hasPrefix("It is the one in “web”."))
    }

    /// Many projects have a folder "repo".
    @Test func foldersOfTheSameNameCanBeToldApart() async throws {
        for name in ["Shop/repo", "Clinic/repo", "Clinic/app"] { try await world.add(name) }
        let desk = desk()
        #expect(desk.paths.map { folderName($0, among: desk.paths) } == ["Shop/repo", "Clinic/repo", "app"])
        #expect(desk.page(of: temp["Clinic/repo"]).name == "Clinic/repo" && desk.page(of: temp["Clinic/app"]).name == "app")
        try FileManager.default.removeItem(atPath: temp["Clinic/repo"])
        model.rescan()
        try #require(await wait { world.notices.map(\.title) == ["“Clinic/repo” was moved or deleted"] })
    }

    /// Finder does not show what begins with a dot. A package could be a program.
    @Test func whatFinderDoesNotShowIsOpened() {
        temp.folder("a/.venv"); temp.folder("a/node_modules"); temp.folder("a/.Tool.app"); temp.file("a/.env")
        #expect([".venv", "node_modules", ".Tool.app", ".env", ".gone"].map { folderToOpen(for: temp["a/" + $0]) } == [temp["a/.venv"], nil, temp["a"], temp["a"], temp["a"]])
    }

    /// Nobody has to be asked again when only the place is another one.
    @Test func aMovedFolderGoesOn() async throws {
        temp.folder("Projects/node_modules"); temp.file("Projects/web/.icloudignore", "dist/\n"); temp.file("Projects/old/.icloudignore", "dist/\n")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { temp.isFenced("Projects/node_modules") && model.approvedRules.count == 4 })
        try FileManager.default.removeItem(atPath: temp["Projects/old"])   // a project that was over long ago, whose list had kept nothing in iCloud
        temp.folder("Archive"); rename(temp["Projects"], temp["Archive/Projects"])
        model.rescan()
        try #require(await wait { model.folders.first?.newPlace != nil })
        let desk = desk(), former = desk.page(of: temp["Projects"])
        #expect(former.status.title == "“Projects” is now in “Archive”" && former.newName == nil)
        await desk.open([temp["Archive/Projects"]], insteadOf: temp["Projects"])
        #expect(desk.paths == ["Work", "Archive/Projects"].map { temp[$0] } && desk.selection == temp["Archive/Projects"] && !desk.isNew(temp["Archive/Projects"]))
        #expect(desk.page(of: temp["Archive/Projects"]).result == "Everything goes on as before.")
        temp.folder("Archive/Projects/web/dist"); temp.folder("Archive/Projects/web/node_modules")
        #expect(await wait { temp.isFenced("Archive/Projects/web/dist") && temp.isFenced("Archive/Projects/web/node_modules") && model.state == .normal })
    }

    /// Renamed, and then the old name after all. The user shows iFence the place where it always was.
    @Test func aFolderThatIsBackIsNotForgotten() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { temp.isFenced("Projects/node_modules") })
        rename(temp["Projects"], temp["Other"])
        try #require(await wait { model.folders.first?.problem == .gone })
        rename(temp["Other"], temp["Projects"])
        let desk = desk()
        await desk.open([temp["Projects"]], insteadOf: temp["Projects"])
        #expect(desk.paths == [temp["Projects"]] && !desk.isNew(temp["Projects"]))
        temp.folder("Projects/web/node_modules")
        #expect(await wait { model.state == .normal && temp.isFenced("Projects/web/node_modules") })
    }

    /// The user chooses it at its old place, and iFence sees at the same moment that it is there again.
    @Test func aFolderThatIsFoundMeanwhileIsNoNewOne() async throws {
        for number in 0..<60 { temp.folder("Projects/\(number)/node_modules") }
        try await world.add("Projects", rules: "node_modules/\n" + (0..<300).map { "*x\($0)*y/\n" }.joined())
        rename(temp["Projects"], temp["Other"])
        try #require(await wait { model.folders.first?.problem == .gone })
        rename(temp["Other"], temp["Projects"])
        var isOpen = false
        let desk = desk(), opening = Task { await desk.open([temp["Projects"]], insteadOf: temp["Projects"]); isOpen = true }
        #expect(await glimpse { desk.isNew(temp["Projects"]) || isOpen })   // iFence can also have seen it before the page was there
        model.refresh()
        await opening.value
        try #require(await wait { model.folders.first?.isKnown == true })
        #expect(desk.paths == [temp["Projects"]] && !desk.isNew(temp["Projects"]) && desk.selection == temp["Projects"])
    }

    /// A copy, or whatever else has the same list. Only the folder itself goes on without a question.
    @Test func aFolderWithTheSameListIsAnotherOne() async throws {
        temp.file("Copy/.icloudignore", "node_modules/\n"); temp.file("Copy/notes.txt")
        _ = try Scan(of: temp["Copy"]).apply()
        try await world.add("Projects")
        try #require(await wait { model.folders.first?.isKnown == true })
        rename(temp["Projects"], temp["Moved"])
        try #require(await wait { model.folders.first?.problem == .gone })
        let desk = desk()
        await desk.open([temp["Copy"]], insteadOf: temp["Projects"])
        #expect(desk.isNew(temp["Copy"]) && model.folders.map(\.path) == [temp["Projects"]])
    }

    /// The user has picked something else that is in iFence, by mistake or to see it.
    @Test func aMovedFolderStaysOnTheListUntilItIsFound() async throws {
        temp.folder("Work/sub"); temp.folder("Archive")
        try await world.add("Shop"); try await world.add("Work")
        try #require(await wait { model.folders.allSatisfy(\.isKnown) })
        rename(temp["Shop"], temp["Archive/Shop"])
        try #require(await wait { model.folders.first?.newPlace != nil })
        let desk = desk()
        for name in ["Work", "Work/sub"] {
            await desk.open([temp[name]], insteadOf: temp["Shop"])
            #expect(desk.selection == temp["Work"] && model.folders.map(\.path) == [temp["Shop"], temp["Work"]])
        }
    }

    /// What the user has not seen has to be shown first: something that would leave iCloud, or another list.
    @Test(arguments: ["item", "list", "list further down", "list further up", "list that is gone", "own list that is gone"]) func aMovedFolderWithNewsAsksFirst(news: String) async throws {
        temp.folder("Projects/node_modules"); temp.file("Projects/web/.icloudignore", "dist/\n!/node_modules/\n"); temp.folder("Archive")
        if news == "list further up" { try await world.add("Archive", rules: "build/\n"); model.stopWatching(temp["Archive"]) }
        // The list that a folder without one is offered: also when it is gone, there has to be a question.
        try await world.add("Projects", rules: RuleSet.allCases.flatMap(\.rules).joined(separator: "\n") + "\n")
        try #require(await wait { temp.isFenced("Projects/node_modules") })
        rename(temp["Projects"], temp["Archive/Projects"])
        model.rescan()
        try #require(await wait { model.folders.first?.problem == .gone })
        switch news {
        case "item": temp.folder("Archive/Projects/web/dist")
        case "list": temp.file("Archive/Projects/.icloudignore", "node_modules/\n*.zip\n")
        case "list further down": temp.file("Archive/Projects/web/.icloudignore", "dist/\n*.zip\n")
        case "list that is gone": unlink(temp["Archive/Projects/web/.icloudignore"])
        case "own list that is gone": unlink(temp["Archive/Projects/.icloudignore"])
        default: temp.folder("Archive/Projects/build")
        }
        let desk = desk(), before = temp.snapshot(changeTimes: true)
        await desk.open([temp["Archive/Projects"]], insteadOf: temp["Projects"])
        #expect(desk.isNew(temp["Archive/Projects"]) && model.folders.map(\.path) == [temp["Projects"]] && temp.snapshot(changeTimes: true) == before)
    }

    /// The old place leaves the list only when the new one is on it.
    @Test func aMovedFolderIsReplaced() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { temp.isFenced("Projects/node_modules") })
        temp.folder("Archive"); rename(temp["Projects"], temp["Archive/Projects"])
        temp.folder("Archive/Projects/web/node_modules")   // so there is something to ask
        model.rescan()
        try #require(await wait { model.folders.first?.problem == .gone })
        let desk = desk()
        await desk.open([temp["Archive/Projects"]], insteadOf: temp["Projects"])
        #expect(desk.paths == ["Projects", "Work", "Archive/Projects"].map { temp[$0] } && desk.selection == temp["Archive/Projects"])
        desk.close(temp["Archive/Projects"])
        #expect(desk.paths == ["Projects", "Work"].map { temp[$0] })
        await desk.open([temp["Archive"]], insteadOf: temp["Projects"])
        await desk.replace(temp["Archive"], with: [temp["Archive/Projects"]])   // it was the wrong one
        #expect(desk.paths == ["Projects", "Work", "Archive/Projects"].map { temp[$0] })
        await desk.confirm(desk.page(of: temp["Archive/Projects"]))
        #expect(model.folders.map(\.path) == [temp["Work"], temp["Archive/Projects"]])
    }

    /// A copy is another folder, so iFence cannot find it. The user shows where it is, and first a wrong place.
    @Test func aFolderThatWasCopiedIsReplaced() async throws {
        temp.folder("Archive/Projects/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { model.folders.allSatisfy(\.isKnown) })
        try FileManager.default.removeItem(atPath: temp["Projects"])
        try #require(await wait { model.folders.first?.problem == .gone })
        let desk = desk()
        await desk.open([temp["Archive"]], insteadOf: temp["Projects"])
        await desk.replace(temp["Archive"], with: [temp["Archive/Projects"]])
        #expect(model.folders.first?.newPlace == nil && desk.paths == ["Projects", "Work", "Archive/Projects"].map { temp[$0] })
        await desk.confirm(desk.page(of: temp["Archive/Projects"]))
        #expect(model.folders.map(\.path) == [temp["Work"], temp["Archive/Projects"]])
    }

    /// Removing a folder touches no file. What is out of iCloud goes back only if the user wants that.
    @Test(arguments: [false, true]) func removingAFolder(putsBack: Bool) async throws {
        for number in 0..<400 { temp.folder("Projects/x/\(number)/y") }   // or the moment below is too short on a busy Mac
        temp.folder("Projects/node_modules"); temp.folder("Projects/web/.venv")
        try await world.add("Projects", rules: "node_modules/\n.venv/\n")
        try #require(await wait { model.itemCount == 2 })
        let list = try String(contentsOfFile: temp["Projects/.icloudignore"], encoding: .utf8)
        if putsBack {
            async let work: Void = model.putBack(temp["Projects"])
            #expect(await glimpse { model.changes > 0 })
            #expect(model.outcome?.title == "2 items go back to iCloud" && model.outcome?.words == "This can take a while.")   // at once, because it can
            // Whatever ends the app now, the next start still knows the folder, and what the user has said yes to in it.
            let next = Model(defaults: world.defaults, notify: { _ in })
            #expect(next.folders.map(\.path) == [temp["Projects"]] && next.approvedRules.count == 1)
            await work
        } else {
            model.stopWatching(temp["Projects"])
        }
        #expect(model.folders.isEmpty && (model.outcome != nil) == putsBack)
        let next = Model(defaults: world.defaults, notify: { _ in })
        #expect(next.folders.isEmpty && next.approvedRules.isEmpty)
        try await Task.sleep(nanoseconds: 700_000_000)   // no watch takes anything out again
        for item in ["Projects/node_modules", "Projects/web/.venv"] { #expect(putsBack ? temp.isUntouched(item) : temp.isFenced(item)) }
        #expect(try String(contentsOfFile: temp["Projects/.icloudignore"], encoding: .utf8) == list)
        // And nothing new leaves, even when somebody says yes to the list again, with `ifence` for example.
        _ = try Scan(of: temp["Projects"]).apply(to: [])
        temp.folder("Projects/new/node_modules")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        #expect(temp.isUntouched("Projects/new/node_modules"))
    }

    @Test func whatCannotBePutBackIsNamed() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        try #require(run("/bin/chmod", ["+a", "everyone deny writeextattr", temp["Projects/node_modules"]]).status == 0)
        await model.putBack(temp["Projects"])
        #expect(model.outcome?.title == "Not everything went back" && model.outcome?.words == "1 item could not be put back: node_modules (no permission).")
        try await world.add("Work")
        try FileManager.default.removeItem(atPath: temp["Work"])
        await model.putBack(temp["Work"])
        #expect(model.outcome?.title == "Not everything went back" && model.outcome?.words == "Nothing could be put back: not there any more.")
    }
}
