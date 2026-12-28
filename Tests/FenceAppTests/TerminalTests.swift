import Foundation
import Testing
@testable import FenceApp

/// The switches for the Terminal, with a home folder and an app that are made up. The real ones are never touched.
@MainActor struct TerminalTests {
    let temp = TempFolder()
    private var link: String? { try? FileManager.default.destinationOfSymbolicLink(atPath: temp["home/.local/bin/ifence"]) }
    private let own = "home/.local/share/zsh/site-functions/_ifence"

    private func tool(shell: String = "/bin/zsh") -> TerminalTool { .madeUp(in: temp, shell: shell) }

    /// Only what zsh itself brings along: the settings are those of the made-up home folder.
    private func zsh(_ arguments: String...) throws -> String {
        let done = try run("/bin/zsh", arguments, environment: ["HOME": temp["home"], "PATH": "/usr/bin:/bin"])
        #expect(done.errors.isEmpty)
        return String(decoding: done.output, as: UTF8.self)
    }

    private func paste(_ command: String) throws { #expect(try zsh("-f", "-c", command) == "") }
    /// `+m`: when the tests run in a real Terminal window, zsh would want that window for itself, and macOS would stop it, because it runs in the background.
    private func newWindow(_ command: String) throws -> String { try zsh("-l", "-i", "+m", "-c", command) }

    @Test func aNewTerminalWindowKnowsTheToolAndCompletesIt() throws {
        let tool = tool()
        #expect(tool.isThere && tool.tool == .off && tool.completion == .off && !tool.canComplete && tool.lines.isEmpty)
        tool.setTool(true)
        #expect(tool.tool == .on && tool.canComplete && tool.lines.count == 1)
        tool.setCompletion(true)
        #expect(tool.completion == .on && tool.failure == nil && tool.lines.count == 2)
        let script = try String(contentsOfFile: URL(fileURLWithPath: #filePath).appendingPathComponent("../../../install.sh").standardizedFileURL.path, encoding: .utf8)
            .replacingOccurrences(of: "FILE", with: "~/.local/share/zsh/site-functions/_ifence")
        #expect(tool.lines.allSatisfy { script.contains("'\($0)'") })   // both name the same lines
        #expect(tool.hint?.hasPrefix("If a new Terminal window does not know ifence, paste this") == true && !FileManager.default.fileExists(atPath: temp["home/.zshrc"]))
        // What the window names is enough, and once it is there, it is not named again.
        temp.file("home/.zshrc", "alias a=b")   // without a line break
        try paste(tool.command)
        #expect(try newWindow("print $commands[ifence] $_comps[ifence] $aliases[a]; ifence") == "\(temp["home/.local/bin/ifence"]) _ifence b\nusage: ifence\n")
        tool.refresh()
        #expect(tool.lines.isEmpty && tool.hint == nil)
        let settings = temp.snapshot(changeTimes: true).filter { $0.contains(".zshrc") }
        tool.setCompletion(false)
        #expect(tool.completion == .off && tool.tool == .on && tool.canComplete)
        #expect(try newWindow("print $? $+functions[compdef]") == "0 1\n")   // the line stays: no error, and what comes after it can still count on completion
        tool.setCompletion(true)
        tool.setTool(false)   // Tab has nothing to complete then
        #expect(tool.tool == .off && tool.completion == .off && tool.failure == nil && link == nil && !FileManager.default.fileExists(atPath: temp[own]))
        #expect(temp.snapshot(changeTimes: true).filter { $0.contains(".zshrc") } == settings && settings.count == 1)
    }

    /// Somebody else starts completion already, for example Docker Desktop. Starting it once more would take time in each new window, and other completions away.
    @Test func whatIsThereAlreadyIsNotStartedAgain() throws {
        let tool = tool()
        temp.file("home/.zshrc", "export PATH=~/.local/bin:$PATH\nautoload -Uz compinit; compinit -i\nfunction _other { }; compdef _other other\n")
        tool.setTool(true); tool.setCompletion(true)
        #expect(tool.lines.count == 1 && tool.hint?.hasPrefix("If the Tab key does not complete ifence in a new Terminal window, paste this") == true)
        try paste(tool.command)
        try paste("echo 'alias later=c' >> ~/.zshrc")   // the next installer adds something as well
        _ = try newWindow("")
        let before = temp.snapshot(changeTimes: true).filter { $0.contains(".zcompdump") }
        #expect(try newWindow("print $_comps[ifence] $_comps[other] $aliases[later]") == "_ifence _other c\n")
        #expect(before.count == 1 && temp.snapshot(changeTimes: true).filter { $0.contains(".zcompdump") } == before)
        tool.setCompletion(false)   // the line stays, and what comes after it has to go on working
        #expect(try newWindow(#"print "($_comps[ifence]) $_comps[other] $aliases[later]""#) == "() _other c\n")
    }

    /// In doubt something is named, because that does no harm.
    @Test func whatTheSettingsOfTheShellMean() {
        temp.folder("brew")
        let tool = tool(), path = "PATH=~/.local/bin:$PATH", brew = "eval \"$(/opt/homebrew/bin/brew shellenv)\"", start = "autoload -Uz compinit && compinit"
        tool.setTool(true); tool.setCompletion(true)
        for (profile, settings, missing) in [
            ("", "", ["PATH", "Tab"]),
            (brew + "\n" + path, start, []), (brew, "path+=(~/.local/bin)\nsource $ZSH/oh-my-zsh.sh", []), (brew, ". \"$HOME/.local/bin/env\"\n" + start, []),
            (brew, "# \(path)\n" + start, ["PATH"]), (brew, "alias vim=~/.local/bin/nvim\n" + start, ["PATH"]), (brew + "\npath=(\n  ~/.local/bin/\n  $path\n)", start, []),
            (path, start, ["Tab"]), (path, start + "\n" + brew, ["Tab"]), (path + "\n" + brew, "#" + start, ["Tab"]), (path + "\n" + brew, start + " -C", ["Tab"]),
            (path, "fpath+=(\(temp["brew"])); " + start, []),
            (path + "\n" + brew, start + " -C\nautoload -Uz \(temp["brew/_ifence"]); compdef _ifence ifence", []),
        ] {
            temp.file("home/.zprofile", profile); temp.file("home/.zshrc", settings)
            tool.refresh()
            #expect(tool.lines.map { $0.contains("PATH") ? "PATH" : "Tab" } == missing, "\(profile) | \(settings)")
        }
    }

    @Test func theFolderOfHomebrewIsUsed() {
        temp.folder("brew"); temp.folder("zsh")
        temp.file("home/.zprofile", "eval \"$(/opt/homebrew/bin/brew shellenv)\"\nexport PATH=~/.local/bin:$PATH")
        temp.file("home/.zshrc", "source $ZSH/oh-my-zsh.sh")
        var tool = tool()
        tool.setTool(true); tool.setCompletion(true)
        #expect(tool.completion == .on && tool.lines.isEmpty && !FileManager.default.fileExists(atPath: temp[own]))
        #expect(FileManager.default.contentsEqual(atPath: temp["brew/_ifence"], andPath: temp["iFence.app/Contents/Resources/_ifence"]))
        temp.file("home/.zprofile", "export PATH=~/.local/bin:$PATH")
        tool.refresh()
        #expect(tool.lines.count == 1 && tool.lines[0].contains(" \(temp["brew/_ifence"]) ]]"))
        // zsh looks into the second folder by itself, but completes nothing before it is told to.
        tool.setCompletion(false)
        try? FileManager.default.removeItem(atPath: temp["brew"])
        tool = self.tool()
        tool.setCompletion(true)
        #expect(tool.completion == .on && tool.lines.isEmpty && FileManager.default.fileExists(atPath: temp["zsh/_ifence"]))
        temp.file("home/.zshrc", "")
        tool.refresh()
        #expect(tool.lines.count == 1 && tool.lines[0].contains(" \(temp["zsh/_ifence"]) ]]"))
        temp.folder("brew"); temp.file(own, "# local.ifence")   // Homebrew came later, and install.sh has chosen another folder: all of ours go
        tool.setCompletion(false)
        #expect(tool.completion == .off && !FileManager.default.fileExists(atPath: temp["zsh/_ifence"]) && !FileManager.default.fileExists(atPath: temp[own]))
    }

    @Test func whatInstallShHasPutThereCounts() {
        temp.file("home/.local/bin/ifence", "a program with local.ifence in it"); temp.file(own, "# local.ifence")
        let tool = tool()
        #expect(tool.tool == .on && tool.completion == .on)
        tool.setTool(false); tool.setTool(true)
        #expect(tool.tool == .on && tool.completion == .off && link == temp["iFence.app/Contents/Helpers/ifence"])
    }

    @Test func whatBelongsToOthersStays() {
        temp.file("home/.local/bin/ifence", "another program"); temp.folder("brew"); temp.file("zsh/_ifence", "another completion")
        let tool = tool(), before = temp.snapshot(changeTimes: true)
        #expect(tool.tool == .foreign && tool.completion == .foreign && !tool.canComplete)
        #expect(tool.toolText.contains("iFence leaves it alone") && tool.completionText.contains("iFence leaves that alone"))
        tool.setTool(true); tool.setCompletion(true)   // the window offers neither
        #expect(tool.failure != nil && temp.snapshot(changeTimes: true) == before)
    }

    /// The window shows what was there when it looked last.
    @Test func whatOthersHavePutThereMeanwhileStays() {
        temp.folder("brew")
        for isFolder in [false, true] {
            let tool = tool()
            tool.setTool(true); tool.setCompletion(true)
            #expect(tool.tool == .on && tool.completion == .on)
            unlink(temp["home/.local/bin/ifence"])
            temp.file("home/.local/bin/ifence" + (isFolder ? "/notes" : ""), "another program"); temp.file("brew/_ifence", "another completion")
            let before = temp.snapshot(changeTimes: true)
            tool.setTool(false)
            #expect(tool.tool == .foreign && tool.completion == .foreign && tool.failure == nil && temp.snapshot(changeTimes: true) == before)
            for path in ["home/.local/bin/ifence", "brew/_ifence"] { try? FileManager.default.removeItem(atPath: temp[path]) }
        }
        let tool = tool()
        tool.setTool(true); tool.setCompletion(true)
        unlink(temp["brew/_ifence"])   // gone already, which is no reason to refuse
        tool.setTool(false)
        #expect(tool.tool == .off && tool.completion == .off && tool.failure == nil && link == nil)
        tool.setTool(true); tool.setCompletion(true)
        chmod(temp["brew"], 0o555)   // Homebrew belongs to another account of this Mac
        defer { chmod(temp["brew"], 0o755) }
        tool.setTool(false)
        #expect(tool.tool == .off && tool.completion == .on && tool.failure?.contains("permission") == true)
    }

    @Test func aLinkThatLeadsNowhere() {
        temp.folder("home/.local/bin")
        temp.link("home/.local/bin/ifence", to: "/gone/iFence.app/Contents/Helpers/ifence"); temp.file(own, "# local.ifence")   // the app was somewhere else before
        var tool = tool()
        #expect(tool.tool == .off && tool.completion == .on && tool.completionText.hasSuffix("It needs the command line tool."))
        tool.setTool(true)
        #expect(tool.tool == .on && tool.failure == nil && link == temp["iFence.app/Contents/Helpers/ifence"])
        tool.setTool(false)
        temp.link("home/.local/bin/ifence", to: "/gone/ifence")
        tool = self.tool()
        #expect(tool.tool == .foreign)
        tool.setTool(true)
        #expect(tool.tool == .foreign && link == "/gone/ifence")
        // The user's own link to what they have built. Nothing is read through it.
        unlink(temp["home/.local/bin/ifence"])
        temp.link("home/.local/bin/ifence", to: temp["iFence.app/Contents/Resources/_ifence"])
        #expect(self.tool().tool == .foreign)
    }

    @Test func aRefusalIsSaidUntilItWorks() {
        temp.folder("home/.local")
        chmod(temp["home/.local"], 0o555)
        let tool = tool()
        tool.setTool(true)
        #expect(tool.tool == .off && tool.failure?.contains("permission") == true)
        tool.refresh()
        #expect(tool.failure != nil)   // nothing has changed
        chmod(temp["home/.local"], 0o755)
        tool.setTool(true)
        #expect(tool.tool == .on && tool.failure == nil)
        chmod(temp["home/.local/bin"], 0o555)
        tool.setTool(false)
        #expect(tool.tool == .on && tool.failure != nil)
        chmod(temp["home/.local/bin"], 0o755)
        try? FileManager.default.removeItem(atPath: temp["home/.local/bin/ifence"])   // by hand, and then back to iFence
        tool.refresh()
        #expect(tool.tool == .off && tool.failure == nil)
    }

    @Test func anotherShell() {
        let tool = tool(shell: "/opt/homebrew/bin/fish")
        tool.setTool(true)
        #expect(tool.tool == .on && !tool.canComplete && tool.lines.isEmpty)
        #expect(tool.toolText.contains("add ~/.local/bin to its PATH") && tool.completionText.contains("Yours is fish."))
    }

    /// Settings that are a link can lie in Documents, and then macOS would ask the user whether iFence may look in there.
    @Test func aLinkIsNotFollowed() {
        temp.file("Documents/zshrc", "export PATH=~/.local/bin:$PATH"); temp.folder("home")
        temp.link("home/.zshrc", to: temp["Documents/zshrc"])
        let tool = tool()
        tool.setTool(true)
        #expect(tool.lines.count == 1)
    }

    @Test func withoutItsBundleTheAppSaysNothingAboutIt() {
        let tool = TerminalTool()
        #expect(!tool.isThere && tool.tool == .off && tool.lines.isEmpty)   // the program that runs the tests brings no tool along
    }
}

extension TerminalTool {
    /// The completion is the real one, the tool only says its name.
    static func madeUp(in temp: TempFolder, home: String = "home", shell: String = "/bin/zsh") -> TerminalTool {
        let app = temp["iFence.app/Contents"]
        temp.file("iFence.app/Contents/Helpers/ifence", "#!/bin/sh\n# local.ifence\necho usage: ifence\n")
        chmod(app + "/Helpers/ifence", 0o755)
        let completion = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../installer/_ifence").standardizedFileURL.path
        temp.folder("iFence.app/Contents/Resources")
        try? FileManager.default.copyItem(atPath: completion, toPath: app + "/Resources/_ifence")
        return TerminalTool(.init(home: temp.folder(home), app: app, shell: shell, functions: [temp["brew"], temp["zsh"]]))
    }
}
