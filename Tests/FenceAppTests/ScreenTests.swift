import AppKit
import FenceCore
import ServiceManagement
import Testing
@testable import FenceApp

/// Every screen, read and pressed as a person would. One at a time, because alerts and the notifications of macOS belong to the whole app.
@MainActor @Suite(.serialized) struct ScreenTests {
    let world = World()
    private var temp: TempFolder { world.temp }
    private var model: Model { world.model }

    private func size(_ name: String, _ bytes: Int) { temp.file(name, String(repeating: "x", count: bytes)) }

    /// macOS itself is not asked about opening at login.
    private func login(_ status: SMAppService.Status = .notRegistered) -> LoginItem { LoginItem(.init(status: { status }, register: {}, unregister: {}, openSettings: {})) }

    // MARK: start

    /// The window of the disk image shows the app too, and opening it there takes only a double click.
    @Test func openedInTheDiskImageItOnlySaysWhereItBelongs() throws {
        #expect(dragFirst() == nil && dragFirst(from: temp.path) == nil && dragFirst(from: "/Applications") == nil)
        // macOS itself lies on a disk that nobody can write to, as the app does in the disk image.
        let alert = try #require(dragFirst(from: "/System/Library/CoreServices/Finder.app"))
        alert.layout()
        let ui = UI(alert.window)
        #expect(ui.shows("Drag iFence to Applications first") && ui.shows("Then open it there.") && ui.isEnabled("Quit"))
        ui.picture("drag-first")
    }

    /// macOS can start a downloaded app through a hidden disk that nobody can write to, even from Applications. The disk names the
    /// place where the app lies. Only macOS can make one, so this one is as Apple's published source describes it.
    @Test(arguments: [("/Applications", true), ("/System/Library/CoreServices/Finder.app", false), ("/gone", true)])
    func aDownloadedAppIsJudgedByThePlaceWhereItLies(place: String, stays: Bool) {
        var hidden = statfs()
        hidden.f_flags = UInt32(MNT_RDONLY)
        withUnsafeMutableBytes(of: &hidden.f_fstypename) { $0.copyBytes(from: "nullfs".utf8) }
        withUnsafeMutableBytes(of: &hidden.f_mntfromname) { $0.copyBytes(from: place.utf8) }
        #expect(canStay(at: "/hidden") { $0 == "/hidden" ? hidden : disk(of: $0) } == stays)
        #expect(source(of: "/hidden") { _ in hidden } == place && source(of: temp.path) == temp.path)   // the link to the command line tool leads there
    }

    // MARK: menu bar

    @available(macOS 14.4, *)
    private func menu(_ login: LoginItem? = nil, reveal: @escaping (String) -> Void = { _ in }, show: @escaping (Screen) -> Void = { _ in }) -> MenuUI {
        MenuUI(PanelView(model: model, login: login ?? self.login(), show: show, reveal: reveal))
    }

    @available(macOS 14.4, *)
    @Test func theMenuShowsWhatIsGoingOn() async throws {
        var shown: [Screen] = []
        let menu = menu(show: { shown.append($0) })
        let start = ["Set Up iFence… | Choose the folder with your projects", "-"], end = ["-", "Open at Login", "Settings…", "Quit iFence"], stops = ["-", "Open at Login", "Settings…", "Quit iFence | New items then go to iCloud"]
        #expect(menu.lines == start + end.dropFirst())
        #expect(menu.choose("Set Up iFence…") && shown == [.main])
        model.setPaused(true)   // or whoever adds a folder now would wonder why nothing happens
        try #require(await menu.wait { menu.lines == start + ["Resume iFence | New items go to iCloud"] + end }, "\(menu.lines)")
        model.setPaused(false)

        size("Projects/app3/node_modules/a", 3_200_000)
        try await world.add("Projects"); try await world.add("Work")
        try #require(await menu.wait { model.itemCount == 1 })
        let time = try #require(model.recent.first?.fencedAt).formatted(date: .omitted, time: .shortened)
        let middle = ["Open iFence | 1 item · 3.2 MB out of iCloud", "-", "Recent | app3/node_modules · \(time)", "Add Folder…"]
        try #require(await menu.wait { menu.lines == middle + ["Pause iFence"] + stops }, "\(menu.lines)")
        #expect(menu.choose("Pause iFence") && model.isPaused)
        try #require(await menu.wait { menu.lines == middle + ["Resume iFence | New items go to iCloud"] + end }, "\(menu.lines)")
        #expect(menu.choose("Resume iFence") && !model.isPaused)

        for (item, screen) in [("Open iFence", Screen.main), ("Add Folder…", .addFolder), ("Settings…", .settings)] {
            #expect(menu.choose(item) && shown.last == screen)
        }
        let staying = Staying()
        NSApp.delegate = staying
        defer { NSApp.delegate = nil }
        #expect(menu.choose("Quit iFence") && staying.asked == 1)
    }

    /// Counts how often the app would have ended.
    private final class Staying: NSObject, NSApplicationDelegate {
        var asked = 0
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { asked += 1; return .terminateCancel }
    }

    /// With the state that macOS knows, and the way to where it waits for the user.
    @available(macOS 14.4, *)
    @Test func theMenuTurnsOpeningAtLoginOn() async throws {
        var status = SMAppService.Status.notRegistered, opened = 0
        let login = LoginItem(.init(status: { status }, register: { status = .enabled }, unregister: { status = .notRegistered }, openSettings: { opened += 1 }))
        let menu = menu(login)
        #expect(!menu.isOn("Open at Login") && menu.choose("Open at Login"))
        try #require(await menu.wait { menu.isOn("Open at Login") } && status == .enabled)
        #expect(menu.choose("Open at Login"))
        try #require(await menu.wait { !menu.isOn("Open at Login") } && status == .notRegistered)
        status = .requiresApproval
        login.refresh()
        try #require(await menu.wait { menu.lines.contains("Open at Login… | Waits for you in System Settings") })
        #expect(menu.choose("Open at Login…") && opened == 1 && status == .requiresApproval)
    }

    @available(macOS 14.4, *)
    @Test func recentShowsTheNewestFirst() async throws {
        for day in 1...6 { temp.fence("Projects/\(day)/node_modules", at: "2026-01-0\(day)T10:00:00Z") }
        temp.folder("Projects/now/node_modules")
        try await world.add("Projects")
        var revealed: [String] = []
        let menu = menu(reveal: { revealed.append($0) })
        try #require(await menu.wait { model.itemCount == 7 })
        try #require(model.recent.map(\.name) == ["now", "6", "5", "4", "3"].map { $0 + "/node_modules" })
        let times = try model.recent.map { try #require($0.fencedAt) }
        let words = [times[0].formatted(date: .omitted, time: .shortened)] + times.dropFirst().map { $0.formatted(.dateTime.day().month()) }
        let lines = ["Click to show in Finder"] + zip(model.recent, words).map { $0.name + " | " + $1 }
        try #require(await menu.wait { menu.lines(in: "Recent") == lines }, "\(menu.lines(in: "Recent"))")
        #expect(menu.explains(shownPath(temp["Projects/5/node_modules"])) && menu.choose("5/node_modules") && revealed == [temp["Projects/5/node_modules"]])
    }

    /// Below the first item: who clicks that one without looking must not hit something that came up just now.
    @available(macOS 14.4, *)
    @Test func theMenuSaysWhatNeedsAttention() async throws {
        for name in ["Projects", "Old", "Locked", "Bare", "Fine"] { try await world.add(name) }
        temp.file("Projects/.icloudignore", "dist/\n"); unlink(temp["Bare/.icloudignore"])
        try FileManager.default.removeItem(atPath: temp["Old"])
        chmod(temp["Locked"], 0)
        defer { chmod(temp["Locked"], 0o700) }
        model.rescan()
        var shown: [Screen] = []
        let menu = menu(show: { shown.append($0) }), sign = "\u{26A0}\u{FE0E} "
        let lines = ["-", "Check “Projects”… | \(sign)Its list was changed", "Check “Old”… | \(sign)Moved or deleted", "Check “Locked”… | \(sign)Cannot be read", "Check “Bare”… | \(sign)Its list is gone", "-"]
        try #require(await menu.wait { Array(menu.lines.dropFirst().prefix(6)) == lines }, "\(menu.lines)")
        #expect(menu.lines[0].hasPrefix("Open iFence") && menu.explains(shownPath(temp["Locked"])))
        #expect(menu.choose("Check “Projects”…") && menu.choose("Check “Locked”…") && shown == [.folder(temp["Projects"]), .folder(temp["Locked"])])
        rename(temp["Projects/.icloudignore"], temp["Projects/..icloudignore.icloud"])
        try #require(await menu.wait { menu.shows("Its list cannot be read") })
    }

    /// It tells the time of what was fenced today, and the date of everything older.
    @Test func aNewDayDrawsTheMenuAnew() async throws {
        world.launch()
        var changes = 0
        let counting = model.objectWillChange.sink { changes += 1 }
        defer { counting.cancel() }
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        try #require(await wait { changes == 1 })
    }

    /// Here and not with the tests of the model, because there it would hear the notifications that the tests here send.
    @Test func wakingUpAndOpeningAWindowOrTheMenuLookAgain() async throws {
        temp.file("Outer/Projects/node_modules/a", "12345")
        try await world.add("Outer/Projects")
        world.launch()
        try #require(await wait { model.size == 5 })
        try await Task.sleep(nanoseconds: 1_500_000_000)   // until the watch, too, has said what it knows
        temp.file("Outer/Projects/node_modules/b", "12345")   // nobody watches inside a fenced folder
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: NSWindow())
        try #require(await wait { model.size == 10 })
        temp.file("Outer/Projects/node_modules/c", "12345")
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        try #require(await wait { model.size == 15 })
        #expect(world.app.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) == false)

        model.setPaused(true); chmod(temp["Outer"], 0)
        defer { chmod(temp["Outer"], 0o700) }
        model.setPaused(false)
        try #require(await wait { model.state == .attention })
        try await Task.sleep(nanoseconds: 300_000_000)
        chmod(temp["Outer"], 0o700)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try #require(await wait { model.state == .normal })
    }

    /// The menu can be opened again and again while a look takes long. Each time from the beginning, it would never end.
    @Test func openingTheMenuDoesNotBeginALookAnew() async throws {
        temp.slowFolder("Slow")
        world.defaults.set([temp["Slow"]], forKey: "folders"); world.defaults.set(true, forKey: "paused")
        world.launch()
        #expect(await wait(10) {
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
            return model.folders[0].isKnown
        })
    }

    /// Half of it done would be worse than a moment more, and after a removal nobody would do the rest.
    @Test func quittingWaitsForWhatIsUnderWay() async throws {
        for number in 0..<200 { temp.folder("Projects/\(number)/node_modules") }
        world.launch()
        let model = world.model!, path = temp["Projects"], plan = Plan(model: model)
        var answers: [Bool] = []
        world.app.reply = { answers.append($0) }
        await plan.choose(path)
        for work in [{ await plan.confirm() }, { _ = await wait { model.itemCount == 200 }; await model.putBack(path); return model.outcome?.title == "200 items go back to iCloud" }] {
            answers = []
            #expect(world.app.applicationShouldTerminate(.shared) == .terminateNow)
            let working = Task { await work() }
            #expect(await glimpse { model.changes > 0 })
            #expect(world.app.applicationShouldTerminate(.shared) == .terminateLater && answers.isEmpty)
            #expect(await working.value && answers == [true])
        }
        #expect(temp.isUntouched("Projects/199/node_modules") && world.app.applicationShouldTerminate(.shared) == .terminateNow && world.app.windows.main == nil)
    }

    /// That is said only once, and nobody could read it.
    @Test func whatCouldNotGoBackKeepsTheAppOpen() async throws {
        temp.folder("Projects/node_modules")
        world.launch()
        try await world.add("Projects")
        try #require(await wait { model.itemCount == 1 })
        try #require(run("/bin/chmod", ["+a", "everyone deny writeextattr", temp["Projects/node_modules"]]).status == 0)
        var answers: [Bool] = []
        world.app.reply = { answers.append($0) }
        let work = Task { await model.putBack(temp["Projects"]) }
        #expect(await Task { world.app.applicationShouldTerminate(.shared) == .terminateLater && world.app.windows.main == nil }.value)
        await work.value
        #expect(answers == [false] && world.app.windows.main != nil && model.outcome?.title == "Not everything went back")
    }

    /// Without this, macOS refuses to quit as long as a question is open. One that has come down while another app is in front never gets the keys.
    @Test(arguments: [NSWindow.didBecomeKeyNotification, NSMenu.didBeginTrackingNotification]) func aQuestionDoesNotHoldUpQuitting(opening: Notification.Name) {
        world.launch()
        let window = NSWindow()
        #expect(window.preventsApplicationTerminationWhenModal)
        NotificationCenter.default.post(name: opening, object: nil)
        #expect(!window.preventsApplicationTerminationWhenModal)
    }

    /// The items at the bottom have to stay on the screen.
    @available(macOS 14.4, *)
    @Test func manyProblemsDoNotMakeTheMenuTooHigh() async throws {
        world.defaults.set((1...20).map { temp["Old \($0)"] }, forKey: "folders")
        world.launch()
        var shown: [Screen] = []
        let menu = menu(show: { shown.append($0) })
        try #require(await menu.wait { menu.lines(in: "15 More Folders").count == 15 })
        #expect(menu.lines[6].hasPrefix("Check “Old 5”…") && menu.lines[7] == "15 More Folders" && menu.lines[8] == "-")
        #expect(menu.lines(in: "15 More Folders").count == 15 && menu.choose("Check “Old 20”…") && shown == [.folder(temp["Old 20"])])
    }

    /// A menu is as wide as its longest line, and a line break makes it higher. Finder itself makes files with one at the end.
    @available(macOS 14.4, *)
    @Test func namesDoNotMakeTheMenuTooWideOrTooHigh() async throws {
        let long = "a-project-with-a-name-that-does-not-end-soon", broken = "two\nlines\r"
        temp.folder("Projects/\(long)/node_modules")
        for name in ["Projects", long, broken] { try await world.add(name) }
        temp.file("\(long)/.icloudignore", "dist/\n"); temp.file("\(broken)/.icloudignore", "dist/\n")
        let menu = menu()
        try #require(await menu.wait { menu.shows("Check “a-project-with-a…es-not-end-soon”…") && menu.shows("node_modules") && menu.shows("Check “two lines”…") })
        #expect(menu.shows("a-project-with-a…on/node_modules") && !menu.shows(long))
        #expect(menu.explains(shownPath(temp[long])) && menu.explains(shownPath(temp["Projects/\(long)/node_modules"])))
    }

    /// Something may be out of iCloud, but nobody has seen it yet or can see it.
    @available(macOS 14.4, *)
    @Test func onlyWhatIsKnownIsCalledNothing() async throws {
        temp.folder("Projects/node_modules")
        try await world.add("Projects")
        chmod(temp["Projects"], 0)
        defer { chmod(temp["Projects"], 0o700) }
        #expect(Model(defaults: world.defaults, notify: { _ in }).nothing == "Looking through your folders…")
        world.launch()
        let menu = menu()
        try #require(await menu.wait { menu.shows("Cannot be read") })
        #expect(menu.lines[0] == "Open iFence | Not known right now" && !menu.shows("Nothing") && !menu.shows("Recent"))
        chmod(temp["Projects"], 0o700)
        model.rescan()
        try #require(await menu.wait { menu.lines[0].hasPrefix("Open iFence | 1 item") })
    }

    /// How opaque a drawing is at each of 144 x 144 points. The menu bar takes nothing else from an icon.
    private func opacity(_ draw: (NSRect) -> Void) -> [CGFloat] { points(draw).map(\.alphaComponent) }

    private func points(_ draw: (NSRect) -> Void) -> [NSColor] {
        let side = 144, bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        draw(NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return (0..<side * side).map { bitmap.colorAt(x: $0 % side, y: $0 / side)! }
    }

    private var icons: URL { URL(fileURLWithPath: #filePath).appendingPathComponent("../../../Icon").standardizedFileURL }

    /// The picture beside the entry in Finder, taken out of the compiled file as macOS does it, which wants a bundle with an identifier.
    private func pictureInFinder() throws -> NSImage {
        temp.file("Action.bundle/Info.plist", "<plist><dict><key>CFBundleIdentifier</key><string>\(UUID())</string></dict></plist>")
        try FileManager.default.copyItem(atPath: icons.appendingPathComponent("FinderAction/Assets.car").path, toPath: temp["Action.bundle/Assets.car"])
        return try #require(Bundle(path: temp["Action.bundle"])?.image(forResource: "FinderAction"))
    }

    @Test func theIconHasThreeShapes() async throws {
        let states: [Model.State] = [.normal, .paused, .attention]
        let images = states.map { MenuBarIcon.image($0) }
        // Most icons of other apps are 16 to 18 points high. With one size for all states nothing moves when the state changes.
        #expect(images.allSatisfy { $0.isTemplate && $0.size == NSSize(width: 17, height: 18) })
        let drawn = images.map { image in opacity { image.draw(in: $0) } }
        // How opaque each state is at one point of the icon, in percent. The signs are holes: a faded color alone would not be enough.
        for (part, x, y, percent) in [
            ("left bar of the pause sign", 8, 5, [100, 0, 100]), ("right bar", 11.5, 5, [100, 0, 100]),
            ("exclamation mark", 9.75, 3, [100, 100, 0]), ("its dot", 9.75, 6.75, [100, 100, 0]),
            ("between the bars, above the dot", 9.75, 5.5, [100, 100, 100]), ("foot of the cloud", 3, 8.5, [100, 100, 100]),
            ("upper long brick", 5.5, 11.5, [100, 55, 100]), ("upper short brick", 14.5, 11.5, [100, 55, 0]),
            ("lower long brick", 5.5, 15.5, [100, 55, 100]), ("lower short brick", 14.5, 15.5, [100, 55, 100]),
            ("upper joint", 11.5, 11.5, [0, 0, 0]), ("lower joint", 11.5, 15.5, [0, 0, 0]), ("gap below the cloud", 5.5, 9.5, [0, 0, 0]),
            ("gap between the rows", 5.5, 13.5, [0, 0, 0]), ("free point at the bottom", 5.5, 17.5, [0, 0, 0]),
        ] {
            #expect(drawn.map { Int(($0[Int(y * 8) * 144 + Int(x * 144 / 17)] * 100).rounded()) } == percent, "\(part)")
        }
        #expect(images.map(\.accessibilityDescription) == states.map(\.spoken))
        for (state, words) in [(Model.State.normal, "on"), (.paused, "paused"), (.attention, "needs attention")] {
            #expect(state.spoken == "iFence: " + words)
        }
        let ui = UI(MenuBarIcon(model: model))
        try #require(await ui.wait { ui.shows("iFence: on") })
        model.setPaused(true)
        try #require(await ui.wait { ui.shows("iFence: paused") })
    }

    /// Those in the menu bar and in Finder are drawn anew for their few pixels, so they are only nearly the same.
    @Test func theIconIsTheAppIcon() throws {
        let layers = try ["cloud", "upper-row", "lower-row"].map { try #require(NSImage(contentsOf: icons.appendingPathComponent("AppIcon.icon/Assets/\($0).svg"))) }
        let appIcon = opacity { all in   // of the 1024 units, the cloud and the wall take 710 in each direction
            let unit = all.width / 710
            for layer in layers { layer.draw(in: NSRect(x: -157 * unit, y: -163.8 * unit, width: 1024 * unit, height: 1024 * unit)) }
        }
        let inFinder = try pictureInFinder()
        #expect(inFinder.size == NSSize(width: 16, height: 16))   // Finder stretches every other size to this one
        for (icon, shapes, least) in [(MenuBarIcon.image(.normal), NSRect(x: 0, y: 1, width: 17, height: 17), 0.93), (inFinder, NSRect(x: 2, y: 2, width: 12, height: 12), 0.9)] {
            let drawn = opacity { icon.draw(in: $0, from: shapes, operation: .sourceOver, fraction: 1) }
            let both = zip(appIcon, drawn).filter { min($0, $1) > 0.5 }.count, either = zip(appIcon, drawn).filter { max($0, $1) > 0.5 }.count
            #expect(Double(both) / Double(either) > least)
        }
    }

    /// macOS colors only its own pictures in this menu to fit the text. Ours stays as it is, so there is a white one for the dark look.
    @Test(arguments: [(NSAppearance.Name.darkAqua, "dark", 1.0), (.aqua, "light", 0.0)])
    func thePictureInFinderFitsTheMenu(look: NSAppearance.Name, drawing: String, brightness: CGFloat) throws {
        let picture = try pictureInFinder(), original = try #require(NSImage(contentsOf: icons.appendingPathComponent("FinderAction/Assets.xcassets/FinderAction.imageset/\(drawing).svg")))
        var drawn: [NSColor] = []
        NSAppearance(named: look)!.performAsCurrentDrawingAppearance { drawn = points { picture.draw(in: $0) } }
        let visible = drawn.filter { $0.alphaComponent > 0.5 }
        #expect(!visible.isEmpty && visible.allSatisfy { abs($0.brightnessComponent - brightness) < 0.02 })
        #expect(zip(drawn, points { original.draw(in: $0) }).allSatisfy { abs($0.alphaComponent - $1.alphaComponent) < 0.02 }, "compiled from another drawing")
    }

    // MARK: opening the app

    /// Whoever opens the app wants to see something. At login nobody has asked for it.
    @Test func openedByTheUserItShowsItsWindow() async throws {
        world.launch(byUser: true)
        #expect(world.app.windows.main != nil && world.app.windows.desk?.paths == [])
        temp.folder("Drive/Movies")
        world.launch(byUser: true, with: ["Drive/Movies"])
        try #require(await wait { world.app.windows.desk?.paths == [temp["Drive"]] })
        world.launch()
        #expect(world.app.windows.main == nil)
        #expect(!world.app.applicationShouldHandleReopen(.shared, hasVisibleWindows: false) && world.app.windows.main == nil)   // macOS may open it twice at login
        world.app.quietUntil = Date()
        #expect(!world.app.applicationShouldHandleReopen(.shared, hasVisibleWindows: false) && world.app.windows.main != nil)
    }

    /// With a second folder, the window grows to the right, and the settings grow downwards. That is where their buttons are.
    @Test func theWindowStaysOnTheScreenWhenItGrows() throws {
        let windows = Windows(model: model)
        windows.bringToFront = { _ in }
        windows.show(.main)
        let window = try #require(windows.main), screen = try #require(NSScreen.main).visibleFrame
        window.setFrame(NSRect(x: screen.maxX - 600, y: screen.minY + 40, width: 600, height: 600), display: false)
        window.setFrame(NSRect(x: screen.maxX - 600, y: screen.minY + 40, width: 800, height: 600), display: false)
        #expect(window.frame == NSRect(x: screen.maxX - 800, y: screen.minY + 40, width: 800, height: 600))
        window.setFrame(NSRect(x: screen.minX - 100, y: screen.minY + 40, width: 700, height: 600), display: false)
        #expect(window.frame.minX == screen.minX - 100)   // where the user has put it
        window.setFrame(NSRect(x: screen.minX, y: screen.minY - 90, width: 700, height: 500), display: false)
        #expect(window.frame == NSRect(x: screen.minX, y: screen.minY, width: 700, height: 500))
        window.setFrame(NSRect(x: screen.minX, y: screen.minY - 90, width: 700, height: screen.height + 50), display: false)
        #expect(window.frame.maxY == screen.maxY)   // the title bar stays below the menu bar
        // Beside another app in full screen. A Dock on the right leaves less room than such a window has.
        let full = FullScreen(contentRect: NSRect(x: screen.midX, y: screen.minY, width: screen.width / 2 + 90, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        let before = full.frame
        windows.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: full))
        #expect(full.frame == before && before.maxX > screen.maxX && full.screen != nil)
    }

    private final class FullScreen: NSWindow {
        override var styleMask: StyleMask { get { super.styleMask.union(.fullScreen) } set { super.styleMask = newValue } }
    }

    @Test func macOSTellsWhenItOpensTheAppAtLogin() {
        func start(_ reason: OSType?, event: AEEventID = kAEOpenApplication) -> NSAppleEventDescriptor {
            let start = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: event, targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let reason { start.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: keyAEPropData) }
            return start
        }
        #expect(AppDelegate.isLogin(start(keyAELaunchedAsLogInItem)) && !AppDelegate.isLogin(start(keyAELaunchedAsServiceItem)))
        #expect(!AppDelegate.isLogin(start(nil)) && !AppDelegate.isLogin(nil) && !AppDelegate.isLogin(start(keyAELaunchedAsLogInItem, event: kAEOpenDocuments)))
    }

    // MARK: Finder

    /// "Keep Out of iCloud…" in Finder, or a folder that somebody drops on the app.
    @Test func aFolderFromFinderIsShownBeforeAnythingHappens() async throws {
        size("Drive/Movies/a.mov", 4_000); temp.folder("Drive/Music"); temp.folder("Work/dist"); temp.folder("Outside")
        world.launch()
        let windows = world.app.windows, action = "Remove 1 Item from iCloud"
        var shown = 0
        windows.bringToFront = { _ in shown += 1 }   // the real one would show it on the screen
        world.app.application(.shared, open: [URL(fileURLWithPath: temp["Drive/Movies"], isDirectory: true)])
        try #require(await wait { windows.desk?.paths == [temp["Drive"]] } && shown > 0)
        let window = try #require(windows.main), desk = try #require(windows.desk), ui = UI(window)
        try #require(await ui.wait { ui.shows(action) })
        #expect(!ui.isEnabled(action))   // a click may be on its way that was meant for Finder
        try #require(await ui.wait { ui.isEnabled(action) } && ui.shows("Keep “Movies” out of iCloud?"))

        // Again, and three others. One of them is not in iCloud.
        world.app.application(.shared, open: ["Drive/Movies", "Work/dist", "Drive/Music", "Outside"].map { URL(fileURLWithPath: temp[$0], isDirectory: true) })
        world.app.application(.shared, open: [URL(string: "other:" + temp["Real"])!])   // no file
        try #require(await ui.wait { Set(desk.paths) == Set(["Drive", "Work", "Outside"].map { temp[$0] }) && ui.shows("Outside, Not added yet") })
        #expect(windows.main === window && temp.isUntouched("Drive/Movies") && model.folders.isEmpty)
        desk.selection = temp["Outside"]
        try #require(await ui.wait { ui.shows("“Outside” is not in iCloud Drive") && ui.press("OK") } && desk.paths.count == 2)
        desk.selection = temp["Drive"]
        try #require(await ui.wait { ui.shows("Remove 2 Items from iCloud") })
        #expect(!ui.isEnabled("Remove 2 Items from iCloud"))   // the question is another one now
        try #require(await ui.wait { ui.press("Remove 2 Items from iCloud") })
        try #require(await ui.wait { ui.press("Show List") })
        #expect(temp.isFenced("Drive/Movies") && temp.isFenced("Drive/Music") && temp.isUntouched("Work/dist") && model.folders.map(\.path) == [temp["Drive"]])
        #expect(RuleFile.load(from: temp["Drive"])?.ruleTexts == ["/Movies/", "/Music/"])
    }

    // MARK: settings

    @Test func openAtLoginShowsWhatMacOSSays() async throws {
        var status = SMAppService.Status.notFound, calls: [String] = [], refusal: Error?
        let login = LoginItem(.init(status: { status }, register: {
            calls.append("on")
            if let refusal { throw refusal }
            status = .requiresApproval
            throw NSError(domain: "SMAppServiceErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        }, unregister: {
            calls.append("off")
            if let refusal { throw refusal }
            status = .notRegistered
        }, openSettings: { calls.append("settings") }))
        func comeBack() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil) }
        let usual = announce
        var heard: [String] = []
        announce = { heard.append($0) }
        defer { announce = usual }
        let ui = UI(SettingsView(login: login, terminal: TerminalTool()))
        try #require(await ui.wait { ui.shows("Off.") } && !ui.isEnabled("Open Login Items"))
        #expect(!ui.isOn("Open at login") && ui.press("Open at login"))
        try #require(await ui.wait { ui.shows("macOS waits for your approval") && ui.press("Open Login Items") } && !ui.shows("refused"))
        #expect(ui.isOn("Open at login"))
        #expect(await ui.wait { heard == [login.text] })
        ui.picture("settings-waiting")
        status = .enabled   // the user went to System Settings and came back
        comeBack()
        try #require(await ui.wait { ui.shows("On. iFence opens") })
        #expect(ui.press("Open at login"))
        try #require(await ui.wait { ui.shows("Off.") && !ui.isOn("Open at login") } && calls == ["on", "settings", "off"])
        refusal = NSError(domain: "SMAppServiceErrorDomain", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid signature"])
        #expect(ui.press("Open at login"))
        try #require(await ui.wait { ui.shows("macOS refused: Invalid signature") && ui.isEnabled("Open Login Items") } && !login.isOn)
        status = .enabled   // added there by hand, as the text says
        comeBack()
        try #require(await ui.wait { ui.shows("On. iFence opens") && !ui.shows("refused") })
        #expect(ui.press("Open at login"))
        comeBack()   // this refusal still stands
        try #require(await ui.wait { ui.shows("macOS refused: Invalid signature") } && login.isOn)
        #expect(ui.shows("You can change this yourself in System Settings > General > Login Items."))
        status = .requiresApproval   // turned off there
        comeBack()
        try #require(await ui.wait { !ui.shows("refused") && ui.shows("does not open when you log in") })
        #expect(ui.press("Open at login"))   // refused while it still waits
        comeBack()
        try #require(await ui.wait { ui.shows("macOS refused: Invalid signature") } && login.isOn)
    }

    /// The entry is off until the user turns it on, and only macOS can do that.
    @Test func theSettingsSayHowToGetTheEntryInFinder() async throws {
        var opened: [URL] = []
        let ui = UI(SettingsView(login: login(), terminal: TerminalTool()) { opened.append($0) })
        try #require(await ui.wait { ui.shows("Quick Actions > Keep Out of iCloud") && ui.shows("Quick Actions > Customize") })
        #expect(!ui.shows("Terminal"))   // the program that runs the tests brings no tool along
        ui.picture("settings")
        #expect(ui.press("Open Finder Extensions"))
        #expect(opened.map(\.absoluteString) == ["x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.finder-quick-actions"])
    }

    @Test func theSettingsConfigureShellCompletions() async throws {
        let terminal = TerminalTool.madeUp(in: temp), usual = announce
        var copied: [String] = [], heard: [String] = [], status = SMAppService.Status.notRegistered
        announce = { heard.append($0) }
        defer { announce = usual }
        func comeBack() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil) }
        let ui = UI(SettingsView(login: LoginItem(.init(status: { status }, register: {}, unregister: {}, openSettings: {})), terminal: terminal, copy: { copied.append($0) }, room: nil))
        try #require(await ui.wait { ui.shows("It needs the command line tool.") } && !ui.isEnabled("Configure shell completions") && !ui.isOn("Command line tool"))
        #expect(ui.press("Command line tool"))
        try #require(await ui.wait { ui.shows("Type ifence in a new Terminal window.") && ui.isEnabled("Configure shell completions") } && ui.isOn("Command line tool"))
        #expect(!ui.isOn("Configure shell completions") && ui.press("Configure shell completions"))
        try #require(await ui.wait { ui.shows("On. In a new Terminal window, the Tab key completes") && ui.isOn("Configure shell completions") })
        #expect(ui.shows("If a new Terminal window does not know ifence, paste this into it") && ui.shows(terminal.command) && ui.isInView("Copy") && ui.press("Copy") && copied == [terminal.command])
        #expect(await ui.wait { heard == [terminal.hint] })
        ui.picture("settings-terminal")
        #expect(UI(SettingsView(login: login(), terminal: terminal, room: 500)).window.contentLayoutRect.height == 500)   // on a small screen it scrolls
        status = .requiresApproval   // more than this never stands above it
        comeBack()
        #expect(await ui.wait { ui.shows("macOS waits for your approval") && ui.isInView("Copy") })
        ui.picture("settings-terminal-all")
        status = .notRegistered
        temp.file("home/.zshrc", copied[0])   // the user went to the Terminal and came back
        comeBack()
        try #require(await ui.wait { !ui.shows(".zshrc") && !ui.shows("macOS waits") })
        ui.picture("settings-terminal-on")
        chmod(temp["home/.local/bin"], 0o555)
        defer { chmod(temp["home/.local/bin"], 0o755) }
        #expect(ui.press("Command line tool"))
        try #require(await ui.wait { ui.shows("macOS refused: ") } && ui.isOn("Command line tool"))
        #expect(await ui.wait { heard.last == terminal.failure })
        temp.file("Other/home/.local/bin/ifence", "another program")
        let other = UI(SettingsView(login: login(), terminal: .madeUp(in: temp, home: "Other/home")))
        try #require(await other.wait { other.shows("iFence leaves it alone.") } && !other.isEnabled("Command line tool") && !other.isOn("Command line tool"))
    }

    // MARK: windows

    @Test func theMenuLeadsToTheWindows() async throws {
        try await world.add("Projects"); try await world.add("Work"); temp.folder("New")
        let windows = Windows(model: model)
        var shown: [NSWindow] = [], asked = 0
        windows.bringToFront = { shown.append($0) }
        windows.choose = { folder in asked += 1; return folder == nil ? [temp["New"]] : [] }
        windows.show(.folder(temp["Work"]))
        let main = try #require(windows.main), desk = try #require(windows.desk)
        #expect(main.title == "iFence" && desk.selection == temp["Work"] && shown == [main])
        windows.show(.main)
        #expect(windows.main === main && desk.selection == temp["Work"])   // as it was
        windows.show(.folder("/dismissed"))   // from an old notification
        #expect(desk.selection == temp["Projects"])
        windows.show(.addFolder)
        try #require(await wait { desk.selection == temp["New"] } && asked == 1)
        windows.show(.settings)
        let settings = try #require(windows.settings)
        #expect(settings.title == "iFence Settings" && settings !== main)
        for window in [main, settings] {
            UI(window).shrink()
            #expect(!window.isVisible && window.styleMask.contains(.closable) && (360...900).contains(window.frame.width) && (180...800).contains(window.frame.height), "\(window.title) \(window.frame.size)")
        }
        // Closed and opened again: at the same place, and without the folder that was never added.
        main.setFrame(NSRect(x: 40, y: 50, width: 800, height: 700), display: false)
        let frame = main.frame
        main.close()
        #expect(windows.main == nil && windows.desk == nil)
        windows.show(.main)
        #expect(windows.main?.frame == frame && windows.desk?.paths == [temp["Projects"], temp["Work"]])
        // Notifications are about how things are now, and not about what was done before.
        temp.folder("Shop/node_modules")
        let later = try #require(windows.desk)
        await later.open([temp["Shop"]])
        await later.confirm(later.page(of: temp["Shop"]))
        #expect(later.page(of: temp["Shop"]).done != nil)
        windows.show(.folder(temp["Shop"]))
        #expect(await wait { later.page(of: temp["Shop"]).done == nil } && later.selection == temp["Shop"])
    }

    /// Seen for five minutes on 2026-12-28, an hour after 10.6 GB had left iCloud Drive. A click that does nothing looks like a broken app.
    @Test func whenMacOSHasNoPanelTheWindowSaysSo() async throws {
        let method = try #require(class_getClassMethod(NSOpenPanel.self, NSSelectorFromString("openPanel")))
        let none: @convention(block) (AnyObject) -> NSOpenPanel? = { _ in nil }
        let usual = method_setImplementation(method, imp_implementationWithBlock(none))
        defer { method_setImplementation(method, usual) }
        let windows = Windows(model: model)
        windows.bringToFront = { _ in }
        windows.show(.addFolder)
        #expect(await wait { model.outcome?.title == "macOS cannot show your folders right now" })
        #expect(model.outcome?.words == "This can happen for a while after many files have left iCloud. Try again in a few minutes, or drag the folder from Finder onto this window.")
        #expect(windows.desk?.paths == [])
    }

    /// Command-Q in a window. Most people only want to get rid of that.
    @Test func quittingInAWindowAsksFirst() async throws {
        let windows = Windows(model: model), staying = Staying()
        NSApplication.shared.delegate = staying
        defer { NSApplication.shared.delegate = nil }
        var asked: [NSAlert] = [], isAgreed = true
        windows.bringToFront = { _ in }
        windows.isAgreed = { asked.append($0); return isAgreed }
        windows.show(.main)
        windows.quit(from: windows.main)   // nothing is lost by it
        #expect(asked.isEmpty && staying.asked == 1 && windows.main != nil)
        try await world.add("Projects")
        windows.quit(from: windows.main)
        #expect(asked.count == 1 && staying.asked == 1 && windows.main == nil && windows.desk == nil)
        let alert = try #require(asked.first)
        alert.layout()
        let ui = UI(alert.window)
        #expect(ui.shows("Quit iFence?") && ui.shows("New items then go to iCloud until you open it again.") && ui.isEnabled("Close Window Only") && ui.isEnabled("Quit iFence"))
        isAgreed = false
        windows.show(.main)
        windows.quit(from: windows.main)
        #expect(asked.count == 2 && staying.asked == 2)
        // Without a window, the keys may have been meant for another app: nothing on the screen shows that iFence gets them.
        isAgreed = true
        windows.quit(from: nil)
        #expect(asked.count == 3 && staying.asked == 2 && asked.last?.buttons.map(\.title) == ["Keep iFence Open", "Quit iFence"])
        // A question goes together with its window.
        windows.show(.main)
        let sheet = Sheet(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.window = windows.main
        windows.quit(from: sheet)
        #expect(asked.count == 4 && windows.main == nil && windows.desk == nil)
        model.setPaused(true)   // new items go to iCloud anyway
        windows.show(.main)
        windows.quit(from: windows.main)
        #expect(asked.count == 4 && staying.asked == 3)
    }

    private final class Sheet: NSWindow {
        weak var window: NSWindow?
        override var sheetParent: NSWindow? { window }
    }

    @Test func pathsReadAsTheUserKnowsThem() {
        #expect(shownPath(iCloudDrive + "/ีProjects") == "iCloud Drive/ีProjects" && shownPath(iCloudDrive) == "iCloud Drive")
        #expect(shownPath(realPath(NSHomeDirectory())! + "/Desktop/x") == "~/Desktop/x" && shownPath("/tmp/x") == "/tmp/x")
        #expect(Model.Folder(path: iCloudDrive).name == "iCloud Drive")
        #expect(shortName(iCloudDrive + "/node_modules") == "iCloud Drive/node_modules" && shortName("/a/b/c") == "b/c")
    }

    /// Looking can take long, and the app has to go on answering meanwhile. The last test of all: only then nothing else needs the main thread.
    @Test func looksOffTheMainThread() async throws {
        /// More than one try, because the Mac may be busy with something else.
        func staysResponsive(during work: () async -> Void) async -> Bool {
            for _ in 0..<5 {
                let start = Date()
                let longestSilence = Task {
                    var last = start, longest = 0.0
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        longest = max(longest, Date().timeIntervalSince(last))
                        last = Date()
                    }
                    return longest
                }
                await work()
                longestSilence.cancel()
                if await longestSilence.value < Date().timeIntervalSince(start) / 2 { return true }
            }
            return false
        }
        temp.slowFolder("Projects")
        let plan = Plan(model: model)
        #expect(await staysResponsive { await plan.choose(temp["Projects"]) })
        world.defaults.set([temp["Projects"]], forKey: "folders")
        #expect(await staysResponsive {
            let model = Model(defaults: world.defaults, notify: { _ in })
            model.refresh()
            _ = await wait { model.folders.allSatisfy(\.isKnown) }
        })
    }
}
