import Foundation

/// The tool `ifence` for the Terminal, and what the Tab key does there. Nothing about it is stored: the disk tells what is on, because
/// install.sh and the user can change it too. The settings of the shell are only read, never changed.
@MainActor final class TerminalTool: ObservableObject {
    struct Places {
        var home = NSHomeDirectory()
        /// The app brings the tool along. A link to it goes on working after an update.
        var app = source(of: Bundle.main.bundlePath) + "/Contents"
        var shell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell.map { String(cString: $0) } } ?? ""
        /// Homebrew has zsh look into its folder. zsh looks into the second one by itself, and that is the one of Homebrew on an Intel Mac.
        var functions = ["/opt/homebrew/share/zsh/site-functions", "/usr/local/share/zsh/site-functions"]
    }

    enum State { case off, on, foreign }

    @Published private(set) var tool = State.off
    @Published private(set) var completion = State.off
    /// What the settings of zsh seem to lack.
    @Published private(set) var lines: [String] = []
    @Published private(set) var failure: String?
    private let places: Places

    init(_ places: Places = Places()) {
        self.places = places
        refresh()
    }

    /// Not when the app runs without its bundle, as `swift run` starts it.
    var isThere: Bool { FileManager.default.isExecutableFile(atPath: original) }

    private var original: String { places.app + "/Helpers/ifence" }
    private var toolPath: String { places.home + "/.local/bin/ifence" }
    private var ownFolder: String { places.home + "/.local/share/zsh/site-functions" }

    private var completionPaths: [String] { (places.functions + [ownFolder]).map { $0 + "/_ifence" } }

    /// Where the completion is, or where it belongs.
    private var completionPath: String {
        completionPaths.first { state(of: $0) != .off } ?? completionPaths.first { FileManager.default.isWritableFile(atPath: ($0 as NSString).deletingLastPathComponent) }
            ?? ownFolder + "/_ifence"
    }

    private var shell: String { (places.shell as NSString).lastPathComponent }
    var canComplete: Bool { completion == .on || completion == .off && tool == .on && shell == "zsh" }

    var toolText: String {
        switch tool {
        case .off: return "Off. With it, the command ifence does in Terminal what iFence does here."
        case .on: return "On. Type ifence in a new Terminal window." + (shell == "zsh" ? "" : " If your shell does not find it, add ~/.local/bin to its PATH.")
        case .foreign: return "Another program in ~/.local/bin is called ifence too. iFence leaves it alone."
        }
    }

    var completionText: String {
        let words = "the Tab key completes the commands of ifence and the names of your folders.", needs = tool == .on ? "" : " It needs the command line tool."
        switch completion {
        case .on: return "On. In a new Terminal window, " + words + needs
        case .foreign: return "The Tab key completes another program called ifence already. iFence leaves that alone."
        case .off: return shell == "zsh" ? "Off. With it, " + words + needs : "Off. It works only with zsh, the usual shell of a Mac. Yours is \(shell)."
        }
    }

    /// nil when nothing seems to be missing.
    var hint: String? {
        guard let first = lines.first else { return nil }
        return "If " + (first == Self.path ? "a new Terminal window does not know ifence" : "the Tab key does not complete ifence in a new Terminal window") + ", paste this into it, press Return, and open another one."
    }

    /// Adds the lines. An empty one comes first, because the last line in the file may lack its end.
    var command: String { "echo '\n\(lines.joined(separator: "\n"))' >> ${ZDOTDIR:-~}/.zshrc" }

    func refresh() {
        guard isThere else { return }
        let before = (tool, completion)
        (tool, completion) = (state(of: toolPath), state(of: completionPath))
        lines = missingLines
        if before != (tool, completion) { failure = nil }   // the user has done something about it by hand
    }

    func setTool(_ isOn: Bool) {
        change {
            if isOn { return try put(toolPath) { try FileManager.default.createSymbolicLink(atPath: $0, withDestinationPath: original) } }
            try remove([toolPath] + completionPaths)   // in this order: somebody else's account can have installed the completion
        }
    }

    func setCompletion(_ isOn: Bool) {
        change {
            if isOn {
                let words = try Data(contentsOf: URL(fileURLWithPath: places.app + "/Resources/_ifence"))
                return try put(completionPath) { try words.write(to: URL(fileURLWithPath: $0), options: .withoutOverwriting) }
            }
            try remove(completionPaths)   // all of ours: install.sh can have chosen another folder
        }
    }

    /// Looks at each once more: another program can lie there since the window looked last.
    private func remove(_ paths: [String]) throws {
        for path in paths where state(of: path) == .on { try FileManager.default.removeItem(atPath: path) }
    }

    private func change(_ work: () throws -> Void) {
        var refusal: String?
        do { try work() } catch { refusal = error.localizedDescription }
        refresh()
        failure = refusal
    }

    /// Making a link or a copy fails when something is there already. Only a link of ours that leads nowhere goes away for it.
    private func put(_ path: String, _ make: (String) throws -> Void) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if state(of: path) == .off, target(of: path) != nil { try FileManager.default.removeItem(atPath: path) }
        try make(path)
    }

    private func target(of path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: path) }

    /// A mark in the file says whose it is. install.sh looks for the same one. A link is judged by where it leads, and nothing is read
    /// through it: it can lead to where macOS asks the user for permission.
    private func state(of path: String) -> State {
        let isThere = FileManager.default.fileExists(atPath: path)
        if let target = target(of: path) { return !target.hasSuffix("/Contents/Helpers/ifence") ? .foreign : isThere ? .on : .off }   // off: left behind by an app that was moved or deleted
        guard isThere else { return .off }
        return FileManager.default.contents(atPath: path)?.range(of: Data("local.ifence".utf8)) == nil ? .foreign : .on
    }

    private static let path = #"export PATH="$HOME/.local/bin:$PATH""#

    /// Judged by the text of the settings. Running them would tell for sure, but they can do anything. In doubt a line is named: it does no harm.
    private var missingLines: [String] {
        guard shell == "zsh", tool == .on else { return [] }
        let settings = [".zshenv", ".zprofile", ".zshrc"].map { places.home + "/" + $0 }   // in this order zsh reads them
            .filter { target(of: $0) == nil }   // a link can lead to where macOS asks the user for permission
            .compactMap { FileManager.default.contents(atPath: $0) }.flatMap { String(decoding: $0, as: UTF8.self).split(whereSeparator: \.isNewline) }
            .filter { $0.first { !$0.isWhitespace } != "#" }
        var lines: [String] = []
        // The folder itself, and not a program in it. But the file env that the installer of uv puts there is about the PATH.
        if !settings.contains(where: { $0.range(of: #"\.local/bin(?!/(?!env\b)\w)"#, options: .regularExpression) != nil }) { lines.append(Self.path) }
        guard completion == .on else { return lines }
        let folder = (completionPath as NSString).deletingLastPathComponent, isOwn = folder == ownFolder
        func has(_ texts: String...) -> (String.SubSequence) -> Bool { { line in texts.contains { line.contains($0) } } }
        // zsh knows what lay in its folders when completion was started. With -C it looks into them only now and then.
        let start = settings.lastIndex(where: has("compinit", "oh-my-zsh")) ?? -1
        let known = folder == places.functions.last ? -1 : settings.firstIndex(where: isOwn ? has(".local/share/zsh/site-functions") : has("brew shellenv", folder)) ?? .max
        if !settings.contains(where: has("compdef _ifence")), start < 0 || known > start || settings.contains(where: has("compinit -C")) {
            let file = (isOwn ? "~/.local/share/zsh/site-functions" : folder) + "/_ifence"
            // Right in every case. Starting completion a second time would cost time in each window, and other completions. When the file is
            // gone, what comes after this line still finds completion started, and no error: after one, zsh would leave out all the rest.
            lines.append("autoload -Uz compinit; (( $+_comps )) || compinit -i; if [[ -r \(file) ]]; then autoload -Uz \(file); compdef _ifence ifence; fi")
        }
        return lines
    }
}
