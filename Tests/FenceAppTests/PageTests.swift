import AppKit
import FenceCore
import ServiceManagement
import SwiftUI
import Testing
@testable import FenceApp

/// What lies outside of the window, and what it was asked for.
private final class Outside {
    /// What the user chooses in the panel of macOS, one after the other. Nothing when no more is left.
    var choices: [[String]] = []
    /// The folders for which that panel was opened. nil for a new one.
    var asked: [String?] = []
    var revealed: [String] = [], settings: [String?] = [], closed = 0
    var login = SMAppService.Status.notRegistered
    /// Why macOS does not open the app at login.
    var refusal: Error?
}

/// Stands for a page where "Remove from iFence…" was chosen.
private struct Asking: View {
    let plan: Plan
    @ViewState private var isAsked = true

    var body: some View { Text("page").padding().modifier(Removal(plan: plan, isAsked: $isAsked)) }
}

/// The pages of the window "iFence", read and pressed as a person would.
extension ScreenTests {
    private var temp: TempFolder { world.temp }
    private var model: Model { world.model }
    private var list: String? { try? String(contentsOfFile: temp["Projects/.icloudignore"], encoding: .utf8) }

    /// Takes no room on the disk.
    private func size(_ name: String, _ megabytes: Double) { truncate(temp.file(name, ""), off_t(megabytes * 1_000_000)) }

    private func projects() {
        size("Projects/website/node_modules/a", 612); size("Projects/booking/node_modules/a", 438); size("Projects/website/.next/a", 84)
        size("Projects/api/.venv/a", 310); size("Projects/api/app/__pycache__/a", 2.1); size("Projects/booking/build/a", 96); temp.file("Projects/website/index.html")
    }

    /// Everything of a folder that was added on another day.
    private func addProjects() async throws {
        projects()
        let plan = Plan(model: model)
        await plan.choose(temp["Projects"])
        try #require(await plan.confirm())
        try #require(await wait { model.itemCount == 5 })
    }

    /// The window as `Windows` makes it. It never comes to the screen.
    private func window(_ outside: Outside = Outside()) -> (desk: Desk, ui: UI) {
        NSApplication.shared.applicationIconImage = NSImage(contentsOf: URL(fileURLWithPath: #filePath).appendingPathComponent("../../../Icon/AppIcon.png").standardizedFileURL)
        let desk = Desk(model: model)
        let login = LoginItem(.init(status: { outside.login }, register: { if let refusal = outside.refusal { throw refusal }; outside.login = .enabled }, unregister: { outside.login = .notRegistered }))
        let ui = UI(MainView(model: model, desk: desk, login: login, close: { outside.closed += 1 }, choose: { folder in
            outside.asked.append(folder)
            return outside.choices.isEmpty ? [] : outside.choices.removeFirst()
        }, reveal: { outside.revealed.append($0) }, openSettings: { outside.settings.append($0.query) }))
        ui.window.title = "iFence"
        ui.window.styleMask.insert([.fullSizeContentView, .closable, .miniaturizable, .resizable])
        ui.window.titlebarAppearsTransparent = true
        ui.window.setContentSize(NSSize(width: 560, height: 660))
        return (desk, ui)
    }

    /// Waits until all of this can be read and the button can be used, and draws the page for whoever wants to look at it.
    private func see(_ ui: UI, _ words: String..., ready button: String? = nil, as picture: String? = nil, asking plan: Plan? = nil, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let isThere = await ui.wait { words.allSatisfy(ui.shows) && button.map(ui.isEnabled) != false && (plan == nil || ui.hasSheet) }
        if let picture { ui.picture(picture, sheet: plan.map { UI(Question(plan: $0, isReady: true, cancel: {}, confirm: {})) }) }
        try #require(isThere, "The page shows: \(ui.texts.joined(separator: " | "))", sourceLocation: sourceLocation)
    }

    /// None of them is cut off or scrolled away. A page can be read a moment before its parts are in their places.
    private func inView(_ ui: UI, _ controls: String..., sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try #require(await ui.wait { controls.allSatisfy(ui.isInView) }, "\(controls.filter { !ui.isInView($0) })", sourceLocation: sourceLocation)
    }

    private static let promise = "Files stay on this Mac but disappear from iCloud and your other devices."

    // MARK: A new folder

    @Test func theFirstDay() async throws {
        projects()
        let outside = Outside(), (_, ui) = window(outside), before = temp.snapshot(changeTimes: true)
        try await see(ui, "Not everything needs iCloud", "Nothing changes before you have seen what iFence finds.", ready: "Choose Folder…", as: "1-welcome")
        #expect(ui.type(.return))   // and then nothing is chosen
        try #require(await ui.wait { outside.asked == [nil] } && ui.isEnabled("Choose Folder…"))
        outside.choices = [[temp["Projects"]]]
        #expect(ui.press("Choose Folder…"))
        try await see(ui, "Keep these out of iCloud?", "5 items, 1.45 GB, in “Projects” were made by tools, which can make them again. Your own files keep syncing.", "website/node_modules", "When it turns up later", "Terraform plug-ins",
                      Self.promise, "Nothing is moved or renamed. iFence saves the list in “Projects”.", ready: "Remove 5 Items from iCloud", as: "2-found")
        #expect(!ui.type(.return))   // removes nothing by accident
        #expect(temp.snapshot(changeTimes: true) == before && model.folders.isEmpty)
        #expect(!ui.texts.contains("leaves iCloud") && ui.isEnabled("Keep Something Else Out…"))   // all of them do, so no line says it
        #expect(ui.press("Remove 5 Items from iCloud"))
        try await see(ui, "5 items, 1.45 GB, are out of iCloud", "They are still on this Mac", "iFence keeps working in the menu bar, also without this window.", "Otherwise, new items go to iCloud after a restart.", ready: "Show List", as: "3-done")
        #expect(temp.isFenced("Projects/website/node_modules") && temp.isFenced("Projects/api/app/__pycache__") && temp.isUntouched("Projects/booking/build") && temp.isUntouched("Projects/website"))
        #expect(ui.press("Show List"))
        try await see(ui, "5 items, 1.45 GB, are kept out of iCloud. New ones stay out too.", "Only on this Mac", "Take a tick away to put something back in iCloud.", ready: "Keep Something Else Out…", as: "4-every-day")
        #expect(!ui.shows("Remove 5 Items") && !ui.shows("Cancel") && outside.closed == 0)
    }

    @Test(arguments: [false, true]) func cancellingChangesNothing(byKey: Bool) async throws {
        temp.folder("Projects/node_modules")
        let (desk, ui) = window(), before = temp.snapshot(changeTimes: true)
        await desk.open([temp["Projects"]])
        try await see(ui, ready: "Remove 1 Item from iCloud")
        #expect(byKey ? ui.type(.escape) : ui.press("Cancel"))
        try await see(ui, ready: "Choose Folder…")   // where it began
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(temp.snapshot(changeTimes: true) == before && model.folders.isEmpty)
    }

    @Test func onceItBeginsNobodyCanCancel() async throws {
        let item = temp.folder("Projects/node_modules"); temp.folder("Projects/dist")
        for number in 0..<2000 { mkdir("\(item)/\(number)", 0o755) }   // so that it takes a moment
        let (desk, ui) = window()
        await desk.open([temp["Projects"]])
        let plan = desk.page(of: temp["Projects"])
        try await see(ui, ready: "Remove 1 Item from iCloud")
        #expect(ui.press("Remove 1 Item from iCloud"))
        try #require(await ui.wait { plan.isApplying })
        #expect(!ui.isEnabled("Cancel") && !ui.isEnabled("Choose Another Folder…") && !ui.isEnabled("node_modules") && !ui.isEnabled("Type a Name…"))
        try await see(ui, "“node_modules”, 0 bytes, is out of iCloud")
        #expect(temp.isFenced("Projects/node_modules"))
    }

    /// The next step has the color: first the question whose answer matters after the next restart.
    @Test func theLastPageAsksForOpeningAtLogin() async throws {
        temp.folder("A/node_modules"); temp.folder("B/node_modules")
        let outside = Outside(), (desk, ui) = window(outside)
        await desk.open([temp["A"], temp["B"]])
        try await see(ui, ready: "Remove 1 Item from iCloud")
        #expect(ui.press("Remove 1 Item from iCloud"))
        try await see(ui, "“B” comes next. Nothing in it has changed yet.", ready: "Next Folder", as: "35-next-folder")
        #expect(!ui.shows("log in") && ui.type(.return) && outside.closed == 0)   // one question at a time, and that one would be forgotten
        try await see(ui, "B", ready: "Remove 1 Item from iCloud")
        #expect(desk.selection == temp["B"] && ui.press("Remove 1 Item from iCloud"))
        try await see(ui, "Open iFence when you log in?", ready: "Done")
        #expect(!ui.type(.return) && ui.press("Open at Login"))   // nobody says yes to it by accident
        try await see(ui, "iFence opens when you log in", "New items stay out of iCloud after a restart too.", ready: "Done")
        #expect(outside.login == .enabled && ui.type(.return) && outside.closed == 1)
        try await see(ui, "is kept out of iCloud", ready: "Keep Something Else Out…")   // when the window opens again
    }

    @Test func aFolderThatCannotBeAddedSaysWhy() async throws {
        temp.folder("Outside"); temp.folder("Projects/node_modules")
        let outside = Outside(), (desk, ui) = window(outside)
        await desk.open([temp["Outside"]])
        try await see(ui, "“Outside” is not in iCloud", "“Outside” is not in iCloud Drive, so there is nothing to keep out.", ready: "Choose Another Folder…", as: "13-refused")
        #expect(!ui.shows("Web packages and build files") && !ui.shows("from iCloud") && !ui.shows("Type a Name…"))
        #expect(ui.count(of: "Choose Another Folder…") == 1)
        #expect(ui.type(.return))   // the only way to go on, and nothing is chosen
        try #require(await ui.wait { outside.asked == [nil] } && ui.shows("“Outside” is not in iCloud"))
        outside.choices = [[temp["Projects"]]]
        #expect(ui.press("Choose Another Folder…"))
        try await see(ui, "Keep “node_modules” out of iCloud?", ready: "Remove 1 Item from iCloud")
        #expect(desk.paths == [temp["Projects"]])
    }

    @Test func aListThatIsThereIsUsed() async throws {
        temp.file("Projects/.icloudignore", "dist/\n"); temp.file("Projects/sub/.icloudignore", "!dist/\n*.tmp\n"); temp.folder("Projects/sub/dist"); temp.file("Projects/sub/a.tmp")
        let (desk, ui) = window()
        await desk.open([temp["Projects"]])
        try await see(ui, "is on the list that this folder already has", "From the list in “sub”", "*.tmp", "This Mac then has the only copy", ready: "Remove 1 Item from iCloud", as: "14-has-a-list")
        #expect(ui.isOn("dist, every folder with this name") && !ui.isOn("Web packages and build files, node_modules, .next") && !ui.isEnabled("sub/a.tmp"))
        #expect(ui.place(of: "sub/a.tmp").minY > ui.place(of: "dist, every folder with this name").minY)   // what the button is about comes first
        #expect(ui.press("Remove 1 Item from iCloud"))
        try await see(ui, "“sub/a.tmp”, 1 byte, is out of iCloud", "Finder still shows it in “Projects”, and that is the only copy now.")
        #expect(list == "dist/\n" && temp.isFenced("Projects/sub/a.tmp") && temp.isUntouched("Projects/sub/dist"))
    }

    @Test func whilePausedNothingIsPromised() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Shop/pictures")
        model.setPaused(true)
        let outside = Outside(), (desk, ui) = window(outside)
        await desk.open([temp["Projects"], temp["Shop"]])
        try await see(ui, "New ones go to iCloud until you resume it.", ready: "Remove 1 Item from iCloud")
        #expect(!ui.shows("stay out too") && ui.press("Remove 1 Item from iCloud"))
        try await see(ui, "“node_modules”, 0 bytes, is out of iCloud", Plan.paused, ready: "Show List", as: "15-done-paused")
        #expect(!ui.shows("Nothing yet"))   // the column has not looked yet
        #expect(!ui.shows("keeps working") && !ui.shows("log in") && ui.type(.return))   // so the next step has the color
        try await see(ui, "Nothing in “Shop” has to leave iCloud", ready: "Add it for later, " + Plan.paused)
        #expect(ui.press("Add it for later, " + Plan.paused))
        try await see(ui, "“Shop” is added", "Nothing has left iCloud. " + Plan.paused, ready: "Show List")
        #expect(ui.texts.filter { $0.contains(Plan.paused) }.count == 1 && ui.press("Show List"))   // once is enough
        try await see(ui, "iFence is paused", "New items go to iCloud until you resume it.", ready: "Resume", as: "15-paused")
        #expect(!ui.shows("After a restart") && ui.press("Resume") && !model.isPaused)
        try await see(ui, "When something on this list turns up, iFence keeps it out.", "After a restart")
    }

    /// The panel of macOS does not offer one, but a folder can have moved on while the page says where it is.
    @Test func aFolderThatIsNotThereCanBeLeft() async throws {
        temp.folder("Projects/node_modules")
        let outside = Outside(), (desk, ui) = window(outside)
        for button in ["Cancel", "Choose Another Folder…"] {
            await desk.open([temp["Nowhere"]])
            outside.choices = [[temp["Projects"]]]
            try await see(ui, "This folder was not found", ready: button)
            #expect(ui.press(button))
            try await see(ui, ready: button == "Cancel" ? "Choose Folder…" : "Remove 1 Item from iCloud")
            #expect(!desk.paths.contains(temp["Nowhere"]))
        }
    }

    /// No line is about them, so they do not stand among what cannot leave.
    @Test func foldersThatAreOnlyInICloudAreMentioned() async throws {
        temp.folder("Drive/Letters"); temp.folder("Drive/Photos"); temp.evict("Drive/Photos"); temp.folder("Web/node_modules"); temp.folder("Web/Photos"); temp.evict("Web/Photos")
        let (desk, ui) = window(), words = "iFence has not looked into “Photos”, which is only in iCloud. It does as soon as it is on this Mac."
        ui.grow()
        await desk.open([temp["Drive"], temp["Web"]])
        try await see(ui, "Nothing in “Drive” has to leave iCloud", words)
        desk.selection = temp["Web"]
        try await see(ui, "Keep “node_modules” out of iCloud?", "When it turns up later", words, ready: "Remove 1 Item from iCloud", as: "31-only-in-icloud")
        #expect(!ui.shows("Still in iCloud"))
    }

    @Test func aListThatCannotBeReadHasToBeThereFirst() async throws {
        temp.folder("Projects/node_modules"); temp.file("Projects/..icloudignore.icloud"); temp.file("Projects/web/.icloudignore", "dist/\n")
        let outside = Outside(), (desk, ui) = window(outside)
        await desk.open([temp["Projects"]])
        try await see(ui, "The list of “Projects” cannot be read", "not fully downloaded", "choose Download Now", ready: "Show in Finder", as: "27-new-unreadable")
        #expect(ui.press("Show in Finder") && outside.revealed == [temp["Projects/.icloudignore"]])
        #expect(!ui.shows("Add Folder") && !ui.shows("stay out") && !ui.shows("Type a Name…") && !ui.shows("Web packages and build files"))
        rename(temp["Projects/..icloudignore.icloud"], temp["Projects/.icloudignore"]); temp.file("Projects/.icloudignore", "node_modules/\n")   // the user did
        comeBack()
        try await see(ui, "Keep “node_modules” out of iCloud?", ready: "Remove 1 Item from iCloud")
    }

    /// `ifence watch` may be at work further up. Saying yes to the list here can let that one reach what an exception protected.
    @Test func whatAListFurtherUpMatchesIsShown() async throws {
        temp.file("Projects/.icloudignore", "build/\n"); _ = try Scan(of: temp["Projects"]).apply()
        temp.file("Projects/web/.icloudignore", "!build/\n"); size("Projects/web/build/a", 3.2)
        let (desk, ui) = window()
        await desk.open([temp["Projects/web"]])
        try await see(ui, ready: "Add Folder")
        #expect(!ui.shows("further up"))
        temp.file("Projects/web/.icloudignore", "dist/\n")
        comeBack()
        try await see(ui, "On a list further up", "build", "3.2 MB", Self.promise, ready: "Add Folder", as: "16-further-up")
    }

    /// Before the button, not after it.
    @Test func whatCannotLeaveIsNamed() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/web"); temp.link("Projects/web/node_modules", to: "/nowhere")
        temp.file("Projects/shop/node_modules/.b.icloud"); temp.folder("Projects/closed"); chmod(temp["Projects/closed"], 0)
        defer { chmod(temp["Projects/closed"], 0o700) }
        let (desk, ui) = window()
        ui.grow()
        await desk.open([temp["Projects"]])
        try await see(ui, "Still in iCloud", "web/node_modules", "symbolic link", "shop/node_modules", "not fully downloaded", "closed", "no permission", "Choose Download Now in Finder first.", ready: "Remove 1 Item from iCloud", as: "17-left-alone")
    }

    /// The window comes to the front again.
    private func comeBack() { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: NSWindow()) }

    @Test func aFolderWithoutPermissionSaysWhereToAllowIt() async throws {
        temp.folder("Projects/node_modules")
        chmod(temp["Projects"], 0)
        defer { chmod(temp["Projects"], 0o700) }
        let outside = Outside(), (desk, ui) = window(outside)
        await desk.open([temp["Projects"]])
        try await see(ui, "“Projects” cannot be read", "no permission", "Open System Settings > Privacy & Security > Files & Folders.", ready: "Try Again", as: "18-no-permission")
        #expect(ui.press("Open Files & Folders") && ui.press("Open Full Disk Access") && outside.settings == ["Privacy_FilesAndFolders", "Privacy_AllFiles"])
        chmod(temp["Projects"], 0o700)
        comeBack()
        try await see(ui, "Keep “node_modules” out of iCloud?", ready: "Remove 1 Item from iCloud")
    }

    @Test func whatChangesMeanwhileIsShownFirst() async throws {
        temp.folder("Projects/node_modules")
        let (desk, ui) = window()
        await desk.open([temp["Projects"]])
        try await see(ui, ready: "Remove 1 Item from iCloud")
        temp.folder("Projects/later/node_modules")
        comeBack()
        try #require(await ui.wait { ui.shows("Remove 2 Items from iCloud") })
        #expect(!ui.isEnabled("Remove 2 Items from iCloud"))   // nobody has read it yet
        try await see(ui, "The items have changed in the meantime. Please check it again.", "later/node_modules", ready: "Remove 2 Items from iCloud")
    }

    /// An item that looks fine until somebody tries to change it.
    private func refuse(_ name: String) throws {
        try #require(run("/bin/chmod", ["+a", "everyone deny writeextattr", temp[name]]).status == 0)
    }

    @Test func whatCouldNotBeChangedStaysOnTheScreen() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules")
        try refuse("Projects/a/node_modules")
        let outside = Outside(), (desk, ui) = window(outside)
        await desk.open([temp["Projects"]])
        try await see(ui, ready: "Remove 2 Items from iCloud")
        #expect(ui.press("Remove 2 Items from iCloud"))
        try await see(ui, "1 item could not be changed", "a/node_modules", "no permission", "1 item, 0 bytes, is out of iCloud now. The other one is tried again when something changes in it.", ready: "Done", as: "19-failures")
        model.setPaused(true)
        try await see(ui, "The other one is tried again when you resume iFence.")
        model.setPaused(false)
        #expect(!ui.shows("menu bar") && !ui.shows("when you log in") && !ui.shows("b/node_modules") && temp.isFenced("Projects/b/node_modules"))
        #expect(ui.type(.return) && outside.closed == 1)
        let again = window().ui   // the next time, it is the page of every day
        try await see(again, "is kept out of iCloud", "Still in iCloud", "a/node_modules")
    }

    @Test func nothingFound() async throws {
        temp.folder("Shop/pictures"); temp.file("Shop/movie.mov")
        let outside = Outside(), (desk, ui) = window(outside), later = "Add it for later, When node_modules or the like turns up, it stays on this Mac only, as long as iFence is open."
        await desk.open([temp["Shop"]])
        try await see(ui, "Nothing in “Shop” has to leave iCloud", "node_modules, .next, .venv, __pycache__ and .terraform", "The rest of “", "iFence saves the list in “Shop”.", ready: later, as: "8-nothing-found")
        #expect(!ui.shows("Add Folder") && !ui.shows("Type a Name…"))   // the three answers are enough
        outside.choices = [[], [temp["Shop/movie.mov"]]]
        for time in 1...2 {   // the first time, the user changes their mind
            #expect(ui.press("Something in it should stay out of iCloud, Show iFence which folder or file it is."))
            try #require(await ui.wait { outside.asked.count == time })
        }
        #expect(outside.asked == [temp["Shop"], temp["Shop"]])
        try await see(ui, "Keep “movie.mov” out of iCloud?", "This Mac then has the only copy", ready: "Remove 1 Item from iCloud", as: "8-something-in-it")
        #expect(ui.press("Cancel"))
        await desk.open([temp["Shop"]])
        try await see(ui, ready: later)
        #expect(ui.press(later))
        try await see(ui, "“Shop” is added", "Nothing has left iCloud. When something on the list turns up", as: "9-done-nothing")
        #expect(temp.isUntouched("Shop/movie.mov") && RuleFile.load(from: temp["Shop"])?.ruleTexts.contains("/movie.mov") == false)
    }

    @Test func allOfAFolderStaysOut() async throws {
        temp.file("Drive/Movies/a.mov"); temp.folder("Drive/web/node_modules")
        let (desk, ui) = window()
        await desk.open([temp["Drive/Movies"]])
        try await see(ui, "All of it should stay out of iCloud")
        #expect(ui.press("All of it should stay out of iCloud, This Mac then has the only copy. The rest of “Drive” stays as it is."))
        try await see(ui, "Keep “Movies” out of iCloud?", "1 byte, in “Drive”. Everything else keeps syncing.", ready: "Remove 1 Item from iCloud", as: "20-all-of-it")
        #expect(!ui.shows("Could stay out too") && !ui.shows("Only what tools have made") && !ui.shows("Choose Another Folder…"))   // one question
        #expect(ui.press("Remove 1 Item from iCloud"))
        try await see(ui, "“Movies”, 1 byte, is out of iCloud", "Finder still shows it in “Drive”, and that is the only copy now.", ready: "Done", as: "20-all-of-it-done")
        #expect(!ui.shows("when you log in") && !ui.shows("another Mac"))   // it stays out whether iFence is open or not
        #expect(temp.isFenced("Drive/Movies") && temp.isUntouched("Drive/web/node_modules") && model.folders.map(\.path) == [temp["Drive"]])
        #expect(ui.press("Show List"))
        try await see(ui, "1 item, 1 byte, is kept out of iCloud.")
        #expect(!ui.shows("New ones stay out") && !ui.shows("After a restart"))   // only this one is on the list
        // A folder around a watched one cannot be added. Then everything in it stays out, but not the folder itself with its list.
        try await world.add("Other/Projects"); temp.file("Other/Shop/a.jpg"); temp.folder("Other/Shop/b")
        await desk.open([temp["Other/Shop"]])
        try await see(ui, "All of it should stay out of iCloud", "This Mac then has the only copy.", ready: "Choose Another Folder…")
        #expect(!ui.shows("The rest of") && ui.press("All of it should stay out of iCloud, This Mac then has the only copy."))
        try await see(ui, "Keep everything in “Shop” out of iCloud?", "2 items, 1 byte. Only the empty folder stays in iCloud.", "This Mac then has the only copy.", ready: "Remove 2 Items from iCloud", as: "20-all-in-it")
        #expect(ui.press("Remove 2 Items from iCloud"))
        try await see(ui, "2 items, 1 byte, are out of iCloud", "Finder still shows them in “Shop”")
        #expect(temp.isFenced("Other/Shop/a.jpg") && temp.isFenced("Other/Shop/b") && temp.isUntouched("Other/Shop") && temp.isUntouched("Other/Shop/.icloudignore"))
        #expect(RuleFile.load(from: temp["Other/Shop"])?.ruleTexts.last == "/*")
        temp.file("Other/Shop/c.jpg")
        #expect(await wait { temp.isFenced("Other/Shop/c.jpg") } && temp.isUntouched("Other/Shop/.icloudignore"))
    }

    /// "Keep Out of iCloud…" in Finder, seen by somebody who has never added a folder.
    @Test func keepOutOfICloudInFinder() async throws {
        size("Drive/Projects/website/node_modules/a", 612); size("Drive/Projects/website/photo.raw", 40); size("Drive/Projects/api/.venv/a", 310); temp.folder("Drive/Letters"); temp.folder("Outside")
        size("Drive/shop/node_modules/a", 100)
        let (desk, ui) = window(), only = "Only what tools have made should stay out, node_modules, .venv: 922 MB. Your own files keep syncing. iFence then looks for the same in all of “Drive”."
        await desk.open([temp["Drive/Projects"]], as: .keepOut)
        try await see(ui, "Keep “Projects” out of iCloud?", "962 MB, in “Drive”. Everything else keeps syncing.", "This Mac then has the only copy.", ready: only, as: "32-from-finder")
        try await inView(ui, only, "Remove 1 Item from iCloud", "Cancel")
        #expect(ui.press(only))
        try await see(ui, "Keep these out of iCloud?", "3 items, 1.02 GB, in “Drive” were made by tools", "Projects/api/.venv", ready: "Remove 3 Items from iCloud", as: "32-only-from-tools")
        #expect(desk.paths == [temp["Drive"]] && !ui.shows("Only what tools have made") && ui.press("Cancel"))
        try await see(ui, "Not everything needs iCloud")
        await desk.open([temp["Outside"]], as: .keepOut)
        try await see(ui, "“Outside” is not in iCloud", "so there is nothing to keep out.", ready: "OK", as: "33-not-in-icloud")
        #expect(!ui.shows("Choose Another Folder…") && !ui.shows("Cancel") && ui.type(.return))
        try await see(ui, "Not everything needs iCloud")
        #expect(model.folders.isEmpty && temp.isUntouched("Drive/Projects"))
        // Old films are often only in iCloud. No green sign for something that has not happened.
        temp.file("Drive/Movies/a.mov"); temp.evict("Drive/Movies/a.mov")
        await desk.open([temp["Drive/Movies"]], as: .keepOut)
        try await see(ui, "Keep “Movies” out of iCloud?", "It cannot leave yet, see below.", ready: "Keep Out of iCloud", as: "36-only-in-icloud")
        #expect(ui.press("Keep Out of iCloud"))
        try await see(ui, "“Movies” is still in iCloud", "Choose Download Now in Finder, and iFence takes it out then, as long as it is open.", "Open iFence when you log in?", ready: "Done", as: "36-still-in-icloud")
    }

    /// The same for a folder that iFence looks after, and for something in it.
    @Test func keepOutOfICloudInAWatchedFolder() async throws {
        try await addProjects()
        let (desk, ui) = window(), plan = desk.page(of: temp["Projects"])
        try await see(ui, "New ones stay out too.")
        await desk.open([temp["Projects/booking/build"]], as: .keepOut)
        try await see(ui, "Keep “booking/build” out of iCloud?", ready: "Remove 1 Item from iCloud")
        #expect(!ui.shows("looks after") && ui.press("Cancel"))
        try #require(await ui.wait { !ui.hasSheet && !plan.hasChanges })
        await desk.open([temp["Projects"]], as: .keepOut)
        try await see(ui, "Keep everything in “Projects” out of iCloud?", "3 items, 96 MB", "5 items, 1.45 GB, are out of iCloud already in there. This takes the rest out too, also your own files.", "Only the empty folder stays in iCloud. Do not delete it on another device",
                      ready: "Remove 3 Items from iCloud", as: "34-everything-in-it", asking: plan)
        #expect(ui.press("Cancel"))
        try #require(await ui.wait { !ui.hasSheet && !plan.hasChanges })
        #expect(list?.contains("/*") == false)
    }

    /// The other answer stands in the question as well. The first folder that somebody keeps out makes iFence look after the one around it.
    @Test func twoProjectsInAWatchedFolder() async throws {
        size("Drive/website/node_modules/a", 612); size("Drive/website/photo.raw", 40); size("Drive/api/.venv/a", 310); size("Drive/Movies/a.mov", 90)
        try await world.add("Drive", rules: "/Movies/\n")
        let (desk, ui) = window(), plan = desk.page(of: temp["Drive"]), only = "Only what tools have made should stay out, node_modules, .venv: 922 MB. Your own files keep syncing. iFence then looks for the same in all of “Drive”."
        await desk.open([temp["Drive/website"], temp["Drive/api"]], as: .keepOut)
        try await see(ui, "Keep these out of iCloud?", "2 items, 962 MB", ready: only, as: "37-two-projects", asking: plan)
        #expect(ui.press(only))
        try await see(ui, "Keep these out of iCloud?", "2 items, 922 MB", "website/node_modules", "New ones stay out too, as long as iFence is open.", ready: "Remove 2 Items from iCloud", as: "37-only-from-tools", asking: plan)
        #expect(!ui.shows("Only what tools have made") && ui.press("Remove 2 Items from iCloud"))
        #expect(await wait { temp.isFenced("Drive/api/.venv") && temp.isFenced("Drive/website/node_modules") } && temp.isUntouched("Drive/website"))
    }

    // MARK: Every day

    /// Nobody has to click the window first. But a question that is open keeps its button.
    @Test func newItemsComeUpByThemselves() async throws {
        temp.folder("Projects/app/node_modules"); temp.folder("Projects/dist")
        try await world.add("Projects")
        let (desk, ui) = window(), plan = desk.page(of: temp["Projects"])
        try await see(ui, "app/node_modules", "New ones stay out too.")
        temp.folder("Projects/app2/node_modules")
        try await see(ui, "app2/node_modules", "2 items")
        plan.keepOut([temp["Projects/dist"]])
        try await see(ui, ready: "Remove 1 Item from iCloud")
        temp.folder("Projects/app3/node_modules")
        try #require(await wait { model.itemCount == 3 })
        let end = Date() + 1
        while Date() < end { #expect(ui.isEnabled("Remove 1 Item from iCloud")) }
        #expect(plan.scan?.fenced.count == 2 && ui.press("Cancel"))
        try await see(ui, "app3/node_modules", "3 items")
    }

    /// Nothing says by itself to a screen reader what has changed elsewhere on the page.
    @Test func whatHasHappenedIsSpoken() async throws {
        temp.folder("Shop/node_modules")
        try await world.add("Shop")
        let real = announce
        var heard: [String] = []
        announce = { heard.append($0) }
        defer { announce = real }
        rename(temp["Shop"], temp["Shop 2026"])
        let outside = Outside(), (desk, ui) = window(outside)
        try await see(ui, "“Shop” is now “Shop 2026”")
        #expect(ui.press("Go on with “Shop 2026”, " + shownPath(temp["Shop 2026"])))
        try await see(ui, "Everything goes on as before.", ready: "Open at Login")
        #expect(heard.last == "Everything goes on as before." && heard.filter { $0 == "Everything goes on as before." }.count == 1, "\(heard)")
        #expect(ui.press("Open at Login"))
        try #require(await ui.wait { heard.last == "On. iFence opens when you log in." && !ui.shows("After a restart") })
        #expect(!desk.page(of: temp["Shop 2026"]).keepOut([temp["Elsewhere"]]))
        try #require(await ui.wait { heard.last == "Choose something in “Shop 2026”." })
        outside.login = .notRegistered
        outside.refusal = NSError(domain: "SMAppServiceErrorDomain", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid signature"])
        let refused = window(outside).ui
        try await see(refused, "After a restart", ready: "Open at Login")
        #expect(refused.press("Open at Login"))
        try await see(refused, "macOS refused: Invalid signature", "System Settings > General > Login Items", ready: "Open Login Items")
        try #require(await refused.wait { heard.last?.hasPrefix("macOS refused: Invalid signature") == true })
    }

    @Test func puttingBack() async throws {
        try await addProjects()
        let (desk, ui) = window(), plan = desk.page(of: temp["Projects"]), before = temp.snapshot()
        try await see(ui, "New ones stay out too.", ready: "website/.next")
        let place = ui.place(of: "website/.next")
        for _ in 1...2 {
            #expect(ui.press("website/.next"))
            try await see(ui, "Put “website/.next” back in iCloud?", "84 MB, in ", "iCloud uploads “website/.next” again, and your other devices get it.", "adds an exception to the list", ready: "Put 1 Item Back in iCloud", as: "5-put-back", asking: plan)
            #expect(!ui.shows("disappear") && ui.type(.escape))
            try #require(await ui.wait { !ui.hasSheet && ui.isOn("website/.next") })
        }
        #expect(ui.place(of: "website/.next").origin == place.origin && temp.snapshot() == before)
        #expect(ui.press("website/.next"))
        try await see(ui, ready: "Put 1 Item Back in iCloud")
        #expect(ui.type(.return))   // nothing leaves iCloud by it
        try await see(ui, "1 item goes back to iCloud. This can take a while.", "4 items", "stays in iCloud", as: "6-back")
        #expect(!ui.hasSheet && !ui.isOn("website/.next") && ui.place(of: "website/.next").origin == place.origin)
        #expect(temp.isUntouched("Projects/website/.next") && list?.hasSuffix("!/website/.next/**\n!/website/.next/\n") == true || list?.hasSuffix("!/website/.next/\n") == true)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        #expect(temp.isUntouched("Projects/website/.next") && world.notices.isEmpty && model.state == .normal)   // the watch leaves it there
        #expect(ui.press("website/.next"))   // and out again
        try await see(ui, "Keep “website/.next” out of iCloud?", Self.promise, ready: "Remove 1 Item from iCloud")
        #expect(!ui.type(.return) && ui.press("Remove 1 Item from iCloud"))
        try #require(await wait { temp.isFenced("Projects/website/.next") })
    }

    @Test func somethingElse() async throws {
        try await addProjects()
        size("Projects/website/build/a", 12)
        let outside = Outside(), (desk, ui) = window(outside), plan = desk.page(of: temp["Projects"])
        try await see(ui, "New ones stay out too.", ready: "Keep Something Else Out…")
        outside.choices = [[], [temp["Projects/booking/build"]]]
        #expect(ui.press("Keep Something Else Out…"))   // and nothing is chosen
        try #require(await ui.wait { outside.asked == [temp["Projects"]] } && !ui.hasSheet)
        #expect(ui.press("Keep Something Else Out…"))
        try await see(ui, "Keep “booking/build” out of iCloud?", "96 MB, in ", Self.promise, "This Mac then has the only copy", ready: "Remove 1 Item from iCloud", as: "7-something-else", asking: plan)
        #expect(ui.press("Every folder named “build”, also new ones"))
        try #require(await ui.wait { ui.shows("Remove 2 Items from iCloud") })
        #expect(!ui.isEnabled("Remove 2 Items from iCloud"))   // the button says something else now
        try await see(ui, "2 items, 108 MB", "website/build", "New ones stay out too", ready: "Remove 2 Items from iCloud", as: "7-every", asking: plan)
        #expect(ui.press("Remove 2 Items from iCloud"))
        try await see(ui, "2 items, 108 MB, are out of iCloud now. Finder still shows them in “Projects”, and that is the only copy.", "7 items", as: "7-afterwards")
        #expect(temp.isFenced("Projects/booking/build") && temp.isFenced("Projects/website/build") && list?.hasSuffix("\nbuild/\n") == true)
        temp.folder("Projects/later/build")
        try #require(await wait { temp.isFenced("Projects/later/build") } && world.notices.isEmpty)
    }

    /// Several things at once are meant one by one: an answer for a whole name would be about the first of them only.
    @Test func severalThingsAtOnce() async throws {
        try await addProjects()
        temp.folder("Projects/website/out")
        let outside = Outside(), (desk, ui) = window(outside), plan = desk.page(of: temp["Projects"])
        try await see(ui, ready: "Keep Something Else Out…")
        outside.choices = [[temp["Projects/booking/build"], temp["Projects/website/out"]]]
        #expect(ui.press("Keep Something Else Out…"))
        try await see(ui, "Keep these out of iCloud?", "booking/build", "website/out", ready: "Remove 2 Items from iCloud", asking: plan)
        #expect(!ui.shows("Only this one") && !ui.shows("also new ones"))
    }

    /// For whoever knows the name, also of something that is not there yet.
    @Test func byName() async throws {
        // As on a new Mac: macOS corrects the spelling. Only for this process.
        let settings = UserDefaults.standard, domain = UserDefaults.argumentDomain
        settings.setVolatileDomain(settings.volatileDomain(forName: domain).merging(["NSAutomaticSpellingCorrectionEnabled": true]) { $1 }, forName: domain)
        try await addProjects()
        let (desk, ui) = window(), plan = desk.page(of: temp["Projects"])
        try await see(ui, ready: "Type a Name…")
        #expect(ui.press("Type a Name…"))
        try #require(await ui.wait { ui.isInField } && !ui.isEnabled("Add"))
        #expect((ui.window.firstResponder as? NSTextView)?.isAutomaticSpellingCorrectionEnabled == false)   // "dist" is no mistake
        ui.enter("dist/")
        ui.pressEscape()   // from the field only
        try #require(await ui.wait { ui.isEnabled("Type a Name…") } && !ui.hasSheet && !plan.hasChanges)
        #expect(ui.press("Type a Name…"))
        try #require(await ui.wait { ui.isInField } && ui.isEnabled("Keep Something Else Out…"))
        ui.enter("*.log")
        try await see(ui, ready: "Add", as: "7-typing")
        ui.pressReturn()
        try await see(ui, "Keep “*.log” out of iCloud?", "There is nothing like this here yet. When it turns up, it stays on this Mac only", ready: "Keep Out of iCloud", as: "7-later", asking: plan)
        #expect(ui.press("Keep Out of iCloud"))
        ui.grow()
        try await see(ui, "Saved.", "When it turns up later", "*.log")
        temp.file("Projects/web/a.log")
        try #require(await wait { temp.isFenced("Projects/web/a.log") })
        // A whole list from the clipboard. All of it is one question.
        temp.folder("Projects/web/out"); temp.folder("Projects/web/tmp")
        #expect(ui.press("Type a Name…"))
        try #require(await ui.wait { ui.isInField })
        ui.enter("out/\n  tmp/\n# remark"); ui.pressReturn()
        try await see(ui, "Keep these out of iCloud?", "web/out", "web/tmp", ready: "Remove 2 Items from iCloud")
        #expect(ui.press("web/tmp, 0 bytes"))   // that one was a mistake
        try await see(ui, "web/tmp", ready: "Remove 1 Item from iCloud")
        #expect(ui.press("Remove 1 Item from iCloud"))
        try #require(await wait { temp.isFenced("Projects/web/out") && temp.isUntouched("Projects/web/tmp") })
    }

    /// Whoever has typed a name and forgets to add it would think that it is on the list.
    @Test func theButtonWaitsForTheField() async throws {
        temp.folder("Projects/node_modules")
        let (desk, ui) = window()
        await desk.open([temp["Projects"]])
        try await see(ui, ready: "Remove 1 Item from iCloud")
        #expect(ui.press("Type a Name…"))
        try #require(await ui.wait { ui.isInField })
        #expect(ui.isEnabled("Remove 1 Item from iCloud"))   // nothing is in it yet
        ui.enter("dist/")
        try #require(await ui.wait { ui.shows("Add “dist/” first, or clear the field.") })
        #expect(!ui.isEnabled("Remove 1 Item from iCloud") && !ui.shows("Files stay on this Mac"))
        ui.pressEscape()
        try await see(ui, "Files stay on this Mac", ready: "Remove 1 Item from iCloud")
    }

    @Test(arguments: ["# remark", "[broken", "!", "  "]) func whatIsNoNameCannotBeAdded(typed: String) async throws {
        try await world.add("Projects")
        let (desk, ui) = window()
        try await see(ui, ready: "Type a Name…")
        #expect(ui.press("Type a Name…"))
        try #require(await ui.wait { ui.isInField })
        ui.enter(typed); ui.pressReturn()
        #expect(!ui.isEnabled("Add") && !desk.page(of: temp["Projects"]).hasChanges && ui.isInField)
    }

    /// Whoever clicks twice, or was about to click something else, has not read it yet.
    @Test func theButtonOfAQuestionWaits() async throws {
        for folder in ["dist", "out", "tmp"] { temp.folder("Projects/" + folder) }
        try await world.add("Projects")
        let (desk, ui) = window(), plan = desk.page(of: temp["Projects"])
        try await see(ui, "Nothing has to stay out of iCloud yet.")
        var start = Date()
        plan.keepOut([temp["Projects/dist"]])
        try #require(await ui.wait { ui.shows("Remove 1 Item from iCloud") })
        #expect(!ui.isEnabled("Remove 1 Item from iCloud") && ui.isEnabled("Cancel"))
        try #require(await ui.wait { ui.isEnabled("Remove 1 Item from iCloud") })
        #expect(Date().timeIntervalSince(start) >= 1)
        plan.keepOut([temp["Projects/out"]])   // Finder has brought one more
        try #require(await ui.wait { ui.shows("Remove 2 Items from iCloud") })
        #expect(!ui.isEnabled("Remove 2 Items from iCloud"))
        try await Task.sleep(nanoseconds: 400_000_000)
        start = Date()
        plan.keepOut([temp["Projects/tmp"]])
        try #require(await ui.wait { ui.shows("Remove 3 Items from iCloud") })
        try #require(await ui.wait { ui.isEnabled("Remove 3 Items from iCloud") })
        #expect(Date().timeIntervalSince(start) >= 1)   // counted from the last change
    }

    /// A question that changes while it is read is none. So it comes when it is known what the tick does.
    @Test func theQuestionComesWithItsAnswer() async throws {
        let many = temp.folder("Projects/node_modules"); temp.folder("Projects/dist")
        for number in 0..<2000 { mkdir("\(many)/\(number)", 0o755) }
        temp.file("Projects/.icloudignore", "dist/\n"); _ = try Scan(of: temp["Projects"]).apply()
        try await world.add("Projects", rules: "dist/\n")
        let (desk, ui) = window(), plan = desk.page(of: temp["Projects"])
        try await see(ui, "is kept out of iCloud")
        try #require(await ui.wait { ui.press("dist") || ui.press("dist, every folder with this name") })
        try #require(await ui.wait { ui.hasSheet })
        #expect(plan.isUpToDate && ui.shows("Put “dist” back in iCloud?") && !ui.shows("One moment…"), "\(ui.texts)")
    }

    /// Finder, a notification or the column can lead to another folder.
    @Test func aQuestionWaitsForItsPage() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/dist"); temp.folder("Work/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { model.itemCount == 2 })
        let (desk, ui) = window()
        try await see(ui, "Work", "New ones stay out too.")
        await desk.open([temp["Projects/dist"]], as: .unknown)
        try await see(ui, "Keep “dist” out of iCloud?", "iFence looks after “Projects” already. This would take all of “dist” out of iCloud.", ready: "Remove 1 Item from iCloud", as: "28-from-finder", asking: desk.page(of: temp["Projects"]))
        #expect(ui.behind.contains { $0.contains("Waits for your answer") })   // in the column
        await desk.open([temp["Work"]])
        try #require(await ui.wait { !ui.hasSheet && desk.selection == temp["Work"] && ui.shows("New ones stay out too.") })
        #expect(temp.isUntouched("Projects/dist"))
        desk.selection = temp["Projects"]
        try await see(ui, "Keep “dist” out of iCloud?", ready: "Remove 1 Item from iCloud")
        #expect(ui.press("Cancel"))
        try #require(await ui.wait { !ui.hasSheet && !desk.page(of: temp["Projects"]).hasChanges })
    }

    /// The question stays open, and nothing has changed.
    @Test func whatCannotBeSavedIsSaidAndKept() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        chmod(temp["Projects/.icloudignore"], 0o444)
        let (_, ui) = window()
        try await see(ui, "is kept out of iCloud", ready: "node_modules, every folder with this name")
        #expect(ui.press("node_modules, every folder with this name"))
        try await see(ui, "Put “node_modules” back in iCloud?", ready: "Put 1 Item Back in iCloud")
        #expect(ui.press("Put 1 Item Back in iCloud"))
        try await see(ui, "The list could not be saved: no permission.", ready: "Put 1 Item Back in iCloud")
        #expect(ui.hasSheet && list == "node_modules/\n" && temp.isFenced("Projects/node_modules"))
        #expect(ui.behind.contains { $0.contains("is kept out of iCloud") } && !ui.behind.contains { $0.contains("could not be saved") })   // once is enough
        chmod(temp["Projects/.icloudignore"], 0o644)
        try #require(run("/bin/chmod", ["+a", "everyone deny delete", temp["Projects/.icloudignore"]]).status == 0)
        defer { _ = try? run("/bin/chmod", ["-N", temp["Projects/.icloudignore"]]) }
        #expect(ui.press("Put 1 Item Back in iCloud"))   // macOS has words of its own for this
        try await see(ui, "The list could not be saved. ", "permission", ready: "Put 1 Item Back in iCloud")
        #expect(ui.hasSheet && list == "node_modules/\n" && temp.isFenced("Projects/node_modules"))
        #expect(ui.press("Cancel"))
        try #require(await ui.wait { ui.isOn("node_modules, every folder with this name") && !ui.shows("could not be saved") && !ui.hasSheet })
    }

    /// "Locked" in Finder. Nothing counts there before the user has said yes once more.
    @Test func aListThatCannotBeMarkedIsAskedAboutAgain() async throws {
        try await world.add("Projects")
        temp.file("Projects/.icloudignore", "node_modules/\ndist/\n"); temp.folder("Projects/dist")
        chflags(temp["Projects/.icloudignore"], UInt32(UF_IMMUTABLE))
        defer { chflags(temp["Projects/.icloudignore"], 0) }
        try #require(await wait { model.state == .attention })
        let (_, ui) = window()
        try await see(ui, ready: "Accept and Remove 1 Item from iCloud")
        #expect(ui.press("Accept and Remove 1 Item from iCloud"))
        try await see(ui, "2 items could not be changed", "macOS does not allow access", "iFence could not write to the list, so it does not count yet.", ready: "Show List")
        #expect(!ui.shows("tried again") && temp.isUntouched("Projects/dist"))
        chflags(temp["Projects/.icloudignore"], 0)
        #expect(ui.press("Show List"))
        try await see(ui, "Please check the list of “Projects” again", ready: "Remove 1 Item from iCloud")
        #expect(ui.press("Remove 1 Item from iCloud"))
        try #require(await wait { temp.isFenced("Projects/dist") && model.state == .normal })
    }

    // MARK: When something is wrong

    @Test func somebodyHasChangedTheList() async throws {
        try await addProjects()
        temp.file("Projects/.icloudignore", "node_modules/\n.next/\n.venv/\n__pycache__/\n*.zip\n"); size("Projects/website/photos.zip", 4.2)
        try #require(await wait { model.state == .attention })
        let (_, ui) = window()
        try await see(ui, "The list of “Projects” was changed", "That happened in another app or on another Mac. iFence waits for you. Until you decide, new items go to iCloud.", "What has changed", "*.zip", "New", "Terraform plug-ins", "Taken off", Self.promise,
                      ready: "Accept and Remove 1 Item from iCloud", as: "10-changed")
        let titles = ["What has changed", "*.zip", "The rest of the list", "website/node_modules"].map { title in ui.texts.firstIndex { $0.hasPrefix(title) } ?? -1 }
        #expect(titles == titles.sorted() && !titles.contains(-1) && temp.isUntouched("Projects/website/photos.zip"), "\(titles)")
        #expect(ui.press("Undo the Changes"))
        try await see(ui, "New ones stay out too.")
        #expect(list?.contains("zip") == false && list?.contains(".terraform/") == true && temp.isUntouched("Projects/website/photos.zip"))
        try #require(await wait { model.state == .normal })

        temp.file("Projects/.icloudignore", "node_modules/\n.next/\n.venv/\n__pycache__/\n*.zip\n")
        try await see(ui, "The list of “Projects” was changed", ready: "Accept and Remove 1 Item from iCloud")
        #expect(ui.press("Accept and Remove 1 Item from iCloud"))
        try await see(ui, "1 item, 4.2 MB, is out of iCloud now.", "New ones stay out too.")
        #expect(temp.isFenced("Projects/website/photos.zip"))
    }

    /// Whoever puts something back on another Mac adds an exception to the list there. This one is to be told what it was.
    @Test func somebodyHasPutSomethingBack() async throws {
        try await addProjects()
        temp.file("Projects/.icloudignore", (list ?? "") + "!/website/.next/**\n!/website/.next/\n")
        try #require(await wait { model.state == .attention })
        let (_, ui) = window()
        try await see(ui, "The list of “Projects” was changed", "What has changed", "website/.next, New, on this Mac still out of iCloud, see below", "Not on the list any more", ready: "Accept the Changes", as: "29-exception-added")
        let line = "website/.next, on this Mac still out of iCloud, see below"
        #expect(temp.isFenced("Projects/website/.next") && !ui.isOn("website/.next, New, on this Mac still out of iCloud, see below") && ui.press("Accept the Changes"))
        try await see(ui, "New ones stay out too.")
        try #require(await ui.wait { !ui.shows("What has changed") })
        #expect(temp.isFenced("Projects/website/.next"))   // here it stays out until the user puts it back
        // Its tick is the other way round: with one, the exception is over.
        #expect(!ui.isOn(line) && ui.press(line))
        try await see(ui, "Keep “website/.next” out of iCloud?", "Nothing leaves iCloud now. When it is made again, it stays on this Mac only", ready: "Keep Out of iCloud")
        #expect(ui.press("Keep Out of iCloud"))
        try #require(await ui.wait { list?.contains("!/website") == false && !ui.shows(line) && !ui.shows("Not on the list any more") })
        #expect(ui.shows("website/.next") && temp.isFenced("Projects/website/.next"))   // now it stands below its line again
    }

    /// The page says what has happened and how to put it right, and the ticks go on as on every day.
    @Test func iCloudHasRenamedSomething() async throws {
        try await addProjects()
        temp.bounce("Projects/website/node_modules", to: 2, mark: "2026-01-01T10:05:00Z")
        model.refresh()
        let outside = Outside(), (_, ui) = window(outside)
        try await see(ui, "iCloud has renamed “website/node_modules”", "Its files are now in “node_modules 2”, where your tools do not look for them. See below.", "Renamed by iCloud",
                      "Wait until iCloud has finished syncing, or it can happen again.", "website/node_modules 2", "before: node_modules", as: "33-renamed")
        #expect(ui.press("Show website/node_modules 2 in Finder") && outside.revealed == [temp["Projects/website/node_modules 2"]])
        #expect(!ui.shows("Accept the Changes") && !ui.shows("Save"))
        rmdir(temp["Projects/website/node_modules"]); rename(temp["Projects/website/node_modules 2"], temp["Projects/website/node_modules"])
        model.refresh()
        try await see(ui, "are kept out of iCloud. New ones stay out too.")
        #expect(await ui.wait { !ui.shows("Renamed by iCloud") && !ui.shows("node_modules 2") })
    }

    @Test func aListThatIsGoneIsOfferedAgain() async throws {
        temp.folder("Projects/dist")
        try await world.add("Projects", rules: "dist/\n*.log\n")
        try #require(await wait { model.itemCount == 1 })
        unlink(temp["Projects/.icloudignore"])
        let (_, ui) = window()
        try await see(ui, "The list of “Projects” is gone", "Below is what was on it.", ready: "Use This List", as: "21-list-gone")
        #expect(ui.isOn("dist, every folder with this name") && ui.isOn("*.log, everything that ends like this") && list == nil)
        #expect(ui.place(of: "dist, every folder with this name").minY > ui.place(of: "Web packages and build files, node_modules, .next").minY)   // what was there comes first
        #expect(ui.press("Use This List"))
        try await see(ui, "New ones stay out too.")
        #expect(list?.hasSuffix("\ndist/\n*.log\n") == true && temp.isFenced("Projects/dist"))
        try #require(await wait { model.state == .normal })
    }

    /// Whoever has a list in each project only can say so, by taking the ticks away.
    @Test func theOtherListsAreEnough() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n")
        try await world.add("Projects")
        temp.folder("Projects/node_modules")
        try #require(await wait { temp.isFenced("Projects/node_modules") })   // so the watch has seen the list
        unlink(temp["Projects/.icloudignore"])
        let (_, ui) = window()
        try await see(ui, "The list of “Projects” is gone", "From the list in “web”", ready: "Use This List")
        #expect(ui.press("node_modules, every folder with this name") || ui.press("node_modules"))
        try await see(ui, ready: "Use the Other Lists")
        #expect(ui.press("Use the Other Lists"))
        try #require(await wait { model.state == .normal })
        #expect(list == nil)
    }

    @Test func aListThatIsOnlyInICloudSaysWhatToDo() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        rename(temp["Projects/.icloudignore"], temp["Projects/..icloudignore.icloud"])   // as on older systems
        try #require(await wait { model.state == .attention })
        let (_, ui) = window()
        try await see(ui, "The list of “Projects” cannot be read", "not fully downloaded", "choose Download Now", "Out of iCloud", ready: "Show in Finder", as: "22-list-unreadable")
        #expect(!ui.shows("Use This List") && !ui.shows("Undo the Changes") && !ui.shows("Type a Name…") && !ui.shows("Taken off") && !ui.isEnabled("Projects/node_modules") && !ui.shows("Save"))
        rename(temp["Projects/..icloudignore.icloud"], temp["Projects/.icloudignore"])   // the user did
        try await see(ui, "New ones stay out too.")
    }

    /// As long as one list cannot be read, nobody knows what is on it.
    @Test func whatIsOnAListThatCannotBeReadIsNoLeftover() async throws {
        temp.file("Projects/web/.icloudignore", "dist/\n"); temp.folder("Projects/web/dist"); temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 2 })
        rename(temp["Projects/web/.icloudignore"], temp["Projects/web/..icloudignore.icloud"])
        try #require(await wait { model.state == .attention })
        let outside = Outside(), (_, ui) = window(outside)
        try await see(ui, "A list in “Projects” cannot be read", "It is the one in “web”.", "Out of iCloud", "web/dist", ready: "Show in Finder")
        #expect(!ui.shows("Not on the list any more") && !ui.shows("Save") && ui.press("Show in Finder") && outside.revealed == [temp["Projects/web/.icloudignore"]])
    }

    /// It is changed where it is. The page says what is new in it, and asks once for all.
    @Test func aListFurtherDownHasChanged() async throws {
        temp.file("Projects/web/.icloudignore", "*.tmp\n"); temp.folder("Projects/node_modules")
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        temp.file("Projects/web/.icloudignore", "*.bak\n"); temp.file("Projects/web/a.bak")
        try #require(await wait { model.state == .attention })
        let outside = Outside(), (_, ui) = window(outside)
        try await see(ui, "A list in “Projects” was changed", "It is the one in “web”.", "From the list in “web”", "*.bak", "New", "Taken off: *.tmp", "If you do not want this, change its file .icloudignore. Press Command-Shift-Period in Finder to see it.",
                      ready: "Accept and Remove 1 Item from iCloud", as: "23-list-further-down")
        #expect(ui.place(of: "web/a.bak").minY > ui.place(of: "node_modules, every folder with this name").minY)   // what the page is about comes first
        #expect(!ui.shows("Undo the Changes") && !ui.isEnabled("web/a.bak") && ui.press("Show in Finder") && outside.revealed == [temp["Projects/web/.icloudignore"]])
        #expect(ui.press("Accept and Remove 1 Item from iCloud"))
        try #require(await wait { temp.isFenced("Projects/web/a.bak") && model.state == .normal })
        try #require(await ui.wait { !ui.shows("If you do not want this") })
    }

    /// Its exceptions are gone with it, so what they kept in iCloud would leave. Nobody has touched the list above.
    @Test func aListFurtherDownIsGone() async throws {
        temp.file("Projects/web/.icloudignore", "!node_modules/\n*.tmp\n"); temp.folder("Projects/web/node_modules")
        try await world.add("Projects")
        try #require(await wait { world.folder("Projects")?.isKnown == true })
        unlink(temp["Projects/web/.icloudignore"])
        try #require(await wait { model.state == .attention })
        let outside = Outside(), (_, ui) = window(outside)
        try await see(ui, "The list in “web” is gone", "From the list in “web”", "node_modules", "Taken off", "every folder with this name stays in iCloud", "*.tmp", "If you do not want this, put the file .icloudignore in “web” back.",
                      ready: "Accept and Remove 1 Item from iCloud", as: "30-list-further-down-gone")
        #expect(ui.texts.filter { $0 == "Taken off" }.count == 2 && ui.press("Show in Finder") && outside.revealed == [temp["Projects/web"]])
        #expect(ui.press("Accept and Remove 1 Item from iCloud"))
        try await see(ui, "is kept out of iCloud. New ones stay out too.")
        #expect(!ui.shows("Taken off"))
    }

    @Test func aMovedFolderIsFollowed() async throws {
        temp.folder("Shop/node_modules")
        try await world.add("Shop")
        try #require(await wait { model.itemCount == 1 })
        rename(temp["Shop"], temp["Shop 2026"])
        let outside = Outside(), (desk, ui) = window(outside)
        try await see(ui, "“Shop” is now “Shop 2026”", "Until you go on with it, new items in it go to iCloud.", "Go on with “Shop 2026”", "Choose another place", as: "12-moved")
        #expect(ui.press("Choose another place, Then everything goes on as before."))   // and none is chosen
        try #require(await ui.wait { outside.asked == [nil] } && desk.paths == [temp["Shop"]])
        #expect(ui.press("Go on with “Shop 2026”, " + shownPath(temp["Shop 2026"])))
        try await see(ui, "Shop 2026", "is kept out of iCloud. New ones stay out too.", "Everything goes on as before.")   // nothing is left to ask
        #expect(model.folders.map(\.path) == [temp["Shop 2026"]] && !ui.shows("Add Folder ") && !ui.shows("is now"))
    }

    @Test func aFolderThatIsGoneCanLeaveTheList() async throws {
        try await world.add("Shop"); try await world.add("Work")
        try FileManager.default.removeItem(atPath: temp["Shop"])
        let (_, ui) = window()
        try await see(ui, "“Shop” was moved or deleted", "New items in it go to iCloud.", "Show iFence where it is", "Shop, Needs attention, Moved or deleted", "Work, Nothing yet", as: "24-deleted")
        #expect(!ui.shows("Go on") && !ui.shows("More") && ui.press("Remove it from iFence, No file changes. What is out of iCloud stays out."))
        try #require(await ui.wait { model.folders.map(\.path) == [temp["Work"]] && !ui.shows("Shop") })
    }

    @Test func aWatchedFolderThatCannotBeRead() async throws {
        try await world.add("Outer/Projects")
        model.setPaused(true); chmod(temp["Outer"], 0)
        defer { chmod(temp["Outer"], 0o700) }
        model.setPaused(false)   // watching cannot start, so no event tells later that it could, as with System Settings
        try #require(await wait { model.state == .attention })
        let (_, ui) = window()
        try await see(ui, "“Projects” cannot be read", "New items in it go to iCloud until iFence can read it.", "Open System Settings", ready: "Try Again")
        #expect(!ui.shows("Cancel") && !ui.shows("Take a tick away"))
        chmod(temp["Outer"], 0o700); temp.folder("Outer/Projects/node_modules")
        #expect(ui.press("Try Again"))
        try await see(ui, "is kept out of iCloud. New ones stay out too.")
        #expect(temp.isFenced("Outer/Projects/node_modules"))
    }

    /// No setting helps with that.
    @Test func aFolderThatIsOnlyInICloud() async throws {
        let ui = UI(AccessSteps(name: "Projects", isOnlyInICloud: true, tryAgain: {}, openSettings: { _ in }))
        try await see(ui, "Control-click “Projects” and choose Download Now.", ready: "Try Again")
        #expect(!ui.shows("Settings") && !ui.shows("Full Disk Access"))
    }

    // MARK: The window as a whole

    @Test func removingAFolderAsksWhatBecomesOfItsItems() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/web/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { model.itemCount == 2 })
        let (desk, ui) = window()
        try await see(ui, "2 items", ready: "More")
        func ask(_ name: String) -> UI { UI(Asking(plan: desk.page(of: temp[name]))) }
        let work = ask("Work")
        try await see(work, "Remove “Work” from iFence?", "New items in it then go to iCloud.", ready: "Remove")
        #expect(!work.shows("Put Back") && work.press("Cancel") && model.folders.count == 2)
        let asked = ask("Projects")
        try await see(asked, "Remove “Projects” from iFence?", "What should become of the 2 items, 0 bytes, that are out of iCloud?", ready: "Leave on This Mac Only")
        #expect(asked.press("Put Back in iCloud"))
        try #require(await wait { model.folders.map(\.name) == ["Work"] && temp.isUntouched("Projects/node_modules") && temp.isUntouched("Projects/web/node_modules") })
        #expect(list == "node_modules/\n")
        try await see(ui, "2 items go back to iCloud", "This can take a while.", ready: "OK")
        #expect(ui.press("OK"))
        try await see(ui, "Nothing has to stay out of iCloud yet.")
        #expect(!ui.shows("Projects"))
    }

    /// What nobody could look at may be out of iCloud as well.
    @Test func removingAFolderThatCannotBeRead() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        chmod(temp["Projects"], 0)
        defer { chmod(temp["Projects"], 0o700) }
        world.launch()
        try #require(await wait { model.state == .attention })
        let ui = UI(Asking(plan: Plan(model: model, reviewing: temp["Projects"])))
        try await see(ui, "New items in it then go to iCloud. What is out of iCloud already stays out, on this Mac only.", ready: "Remove")
        #expect(!ui.shows("Put Back") && ui.press("Remove") && model.folders.isEmpty)
    }

    /// The answer comes up at once, and can turn out to be wrong while it is read.
    @Test func whatCouldNotGoBackIsSaidAfterwards() async throws {
        temp.folder("Projects/a/node_modules"); temp.folder("Projects/b/node_modules")
        try await world.add("Projects"); try await world.add("Work")
        try #require(await wait { model.itemCount == 2 })
        try refuse("Projects/a/node_modules")
        let (_, ui) = window()
        model.outcome = ("2 items go back to iCloud", "This can take a while.")
        try await see(ui, "2 items go back to iCloud", ready: "OK")
        await model.putBack(temp["Projects"])
        try await see(ui, "Not everything went back", "1 item could not be put back: a/node_modules (no permission).", ready: "OK")
        #expect(!ui.shows("2 items go back") && ui.press("OK"))
        try #require(await ui.wait { !ui.shows("Not everything went back") && model.outcome == nil })
    }

    /// Also for whoever uses only the keyboard, and without having to aim well.
    @Test func showsItemsInFinder() async throws {
        temp.folder("Projects/web/node_modules"); temp.folder("Projects/api/node_modules"); temp.file("Projects/clip.mov"); temp.file("Projects/shop/node_modules/.b.icloud")
        try await world.add("Projects", rules: "node_modules/\n/clip.mov\n")
        let outside = Outside(), (_, ui) = window(outside)
        for name in ["web/node_modules", "clip.mov", "shop/node_modules"] {
            try await see(ui, name)
            #expect(ui.press("Show \(name) in Finder") && outside.revealed.last == temp["Projects/" + name])
            let size = ui.place(of: "Show \(name) in Finder").size
            #expect(size.width >= 20 && size.height >= 20, "\(name): \(size)")
        }
        for name in ["Keep Something Else Out…", "Type a Name…", "Add Folder…"] { #expect(ui.place(of: name).height >= 20, "\(name)") }
    }

    /// The app is of little use when it is not open after a restart. That is said until it is settled.
    @Test func thePageLeadsToOpeningAtLogin() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        let outside = Outside(), (_, ui) = window(outside)
        try await see(ui, "After a restart, new items go to iCloud until you open iFence.", ready: "Open at Login")
        #expect(ui.press("Open at Login"))
        try #require(await ui.wait { outside.login == .enabled && !ui.shows("After a restart") && !ui.shows("Open at Login") })
        outside.login = .requiresApproval
        let waiting = window(outside).ui
        try await see(waiting, "macOS waits for your approval", ready: "Open Login Items", as: "25-login-waits")
    }

    @Test func severalFolders() async throws {
        try await addProjects()
        temp.folder("Shop/pictures"); size("Shop/node_modules/a", 52)
        let (desk, ui) = window()
        try await see(ui, "New ones stay out too.", ready: "Add Folder…")
        await desk.open([temp["Shop"]])
        try await see(ui, "Shop, Not added yet", "Projects, 1.45 GB out of iCloud", "Keep “node_modules” out of iCloud?", ready: "Remove 1 Item from iCloud", as: "11-one-more")
        #expect(ui.window.contentLayoutRect.width >= 760)
        desk.selection = temp["Projects"]
        try await see(ui, "5 items, 1.45 GB")
        desk.selection = temp["Shop"]
        try await see(ui, ready: "Remove 1 Item from iCloud")   // still waits
        #expect(ui.press("Remove 1 Item from iCloud"))
        try await see(ui, "“node_modules”, 52 MB, is out of iCloud", ready: "Show List")
        #expect(ui.press("Show List"))
        try await see(ui, "Shop, 52 MB out of iCloud", "is kept out of iCloud", "Only on this Mac", as: "11-two-folders")
        #expect(ui.count(of: "Add Folder…") == 1)   // beside the folders, and not once more on the page
        model.setPaused(true)
        try await see(ui, "Paused, 52 MB out of iCloud")
    }

    /// Whoever starts with all of iCloud Drive can have thousands. The window would stand still if it drew them all at once.
    @Test func thousandsOfItems() async throws {
        for number in 1...3000 { temp.folder("Projects/app\(number)/node_modules") }
        let (desk, ui) = window(), start = Date()
        await desk.open([temp["Projects"]])
        try await see(ui, ready: "Remove 3000 Items from iCloud")
        #expect(ui.texts.filter { $0.hasPrefix("app") }.count == 5 && ui.press("Show All 3000"))
        try #require(await ui.wait { ui.texts.filter { $0.hasPrefix("app") }.count > 5 })
        #expect(ui.texts.filter { $0.hasPrefix("app") }.count < 200 && !ui.shows("Show All"), "\(ui.texts.filter { $0.hasPrefix("app") }.count)")
        #expect(ui.press("Remove 3000 Items from iCloud"))
        try await see(ui, "3000 items, 0 bytes, are out of iCloud")
        #expect(Date().timeIntervalSince(start) < 180)
    }

    /// Whoever says yes to a line has to be able to read all of it.
    @Test func aLongLineIsShownInFull() async throws {
        let long = "/" + (1...9).map { "a folder with a long name \($0)" }.joined(separator: "/"), other = long + "/x"
        temp.file("Projects/.icloudignore", long + "/\ndist/\n"); temp.file("Projects/web/.icloudignore", other + "/\n")
        let (desk, ui) = window()
        ui.grow()
        await desk.open([temp["Projects"]])
        try await see(ui, "dist", ready: "Add Folder")
        try await inView(ui, "Add Folder")
        #expect(ui.height(of: String(other.dropFirst())) > 40 && ui.place(of: long.dropFirst() + ", only this folder").height > 40, "\(ui.texts)")
    }

    /// The second click of a double click must not hit another line than the first one.
    @Test func noLineMovesWithATick() async throws {
        try await world.add("Around", rules: "build/\n"); model.stopWatching(temp["Around"])
        for folder in ["a/node_modules", "b/dist", "web/tmp", "build"] { temp.folder("Around/Projects/" + folder) }
        temp.file("Around/Projects/.icloudignore", "node_modules/\ndist/\n!build/\n"); temp.file("Around/Projects/web/.icloudignore", "tmp/\n!/build/\n")
        let (desk, ui) = window()
        ui.grow()
        await desk.open([temp["Around/Projects"]])
        try await see(ui, "From the list in “web”", "web/tmp", ready: "Remove 3 Items from iCloud")
        let lines = ["node_modules, every folder with this name", "dist, every folder with this name", "b/dist", "Terraform plug-ins, .terraform"]
        func heights() -> [CGFloat] { lines.map { ui.place(of: $0).minY } }
        let before = heights()
        #expect(!before.contains(0) && Set(before).count == lines.count)
        for (line, words) in [(lines[0], "Remove 2 Items from iCloud"), (lines[1], "Remove 1 Item from iCloud"), (lines[1], "Remove 2 Items from iCloud"), (lines[3], "Remove 2 Items from iCloud")] {
            #expect(ui.press(line))
            try await see(ui, ready: words)
            #expect(heights() == before, "\(line)")
        }
    }

    /// Whoever was about to click has not read yet what the button would do now.
    @Test func theButtonWaitsWhenItDoesSomethingElse() async throws {
        temp.folder("Projects/node_modules"); temp.folder("Projects/.venv")
        let (desk, ui) = window()
        await desk.open([temp["Projects"]])
        try await see(ui, ready: "Remove 2 Items from iCloud")
        #expect(ui.press("Python packages and caches, .venv, __pycache__"))
        try #require(await ui.wait { ui.shows("Remove 1 Item from iCloud") })
        #expect(!ui.isEnabled("Remove 1 Item from iCloud"))
        try await see(ui, ready: "Remove 1 Item from iCloud")
    }

    @Test func hundredsOfLines() async throws {
        temp.file("Projects/.icloudignore", (1...300).map { "name\($0)/\n" }.joined())
        let (desk, ui) = window()
        await desk.open([temp["Projects"]])
        try await see(ui, "name1", ready: "Add Folder")
        try await inView(ui, "Add Folder")
        #expect(ui.texts.filter { $0.hasPrefix("name") }.count < 100)
    }

    /// However small the window is and however long the names are, every button can be reached.
    @Test func everyButtonStaysInTheWindow() async throws {
        let long = String(repeating: "a long name ", count: 14) + "end", thai = "โปรเจกต์ลูกค้าปี ๒๕๖๙"
        for number in 1...12 { temp.folder("\(long)/app \(number)/node_modules") }
        temp.folder("\(thai)/เว็บไซต์/node_modules"); temp.folder("Shop")
        let (desk, ui) = window()
        ui.shrink()
        try await inView(ui, "Choose Folder…")
        #expect(ui.window.contentLayoutRect.width >= 560)
        await desk.open([temp[long]])
        try await see(ui, ready: "Remove 12 Items from iCloud", as: "26-long-names")
        try await inView(ui, "Remove 12 Items from iCloud", "Cancel", "Choose Another Folder…")
        #expect(ui.press("Remove 12 Items from iCloud"))
        try await see(ui, ready: "Done", as: "26-done-small")
        try await inView(ui, "Done", "Show List", "Open at Login")
        #expect(ui.press("Show List"))
        try await see(ui, "New ones stay out too.")
        try await inView(ui, "Add Folder…", "Open at Login", "More", "Keep Something Else Out…", "Type a Name…")
        await desk.open([temp[thai], temp["Shop"]])
        ui.shrink()
        for name in [thai, "Shop"] {
            desk.selection = temp[name]
            try await see(ui, name, ready: name == thai ? "Remove 1 Item from iCloud" : "Choose Another Folder…", as: name == thai ? "26-thai" : nil)
            try await inView(ui, "Cancel", name == thai ? "Remove 1 Item from iCloud" : "Choose Another Folder…")
        }
    }
}
