import FenceCore
import Foundation

let usage = """
usage: ifence <command> [folder] [--yes]

  init    write a .icloudignore with rules for Node, Python and Terraform
  check   show what the rules do, without changing anything
  apply   approve the rules and remove what they match from iCloud
  watch   the same, then go on with new items as they appear
  undo    let everything sync to iCloud again and withdraw the approval

The folder is the current one if you name none. Rules come from .icloudignore in this folder and below.
apply, watch and undo ask before they change anything. --yes answers for you.
"""

setvbuf(stdout, nil, _IOLBF, 0)   // so that a log or a pipe gets every line at once

var arguments = Array(CommandLine.arguments.dropFirst())
let isConfirmed = arguments.contains("--yes")
arguments.removeAll { $0 == "--yes" }
let command = arguments.first ?? ""
if command == "help" || arguments.contains("-h") || arguments.contains("--help") {
    print(usage)
    exit(0)
}
if !["init", "check", "apply", "watch", "undo"].contains(command) || arguments.count > 2
    || arguments.contains(where: { $0.hasPrefix("-") }) { fail(usage, status: 2) }

let folder = realPath(arguments.count == 2 ? arguments[1] : ".") ?? ""
if folder.isEmpty { fail("\(clean(arguments.count == 2 ? arguments[1] : "this folder")): not found, or no access to it") }
/// Behind a command in a hint, which somebody may type as it stands.
let named = arguments.count == 2 ? " '" + clean(arguments[1]).replacingOccurrences(of: "'", with: #"'\''"#) + "'" : ""

func fail(_ message: String, status: Int32 = 1) -> Never {
    fputs("ifence: \(message)\n", stderr)
    exit(status)
}

/// Names come from the disk. Control characters in them must not reach the terminal.
func clean(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
}

func ask(_ question: String) {
    if isConfirmed { return }
    print("\(question) [y/N] ", terminator: "")
    fflush(stdout)
    guard ["y", "yes"].contains(readLine()?.lowercased()) else {
        print("\nCancelled. Nothing changed.")
        exit(1)
    }
}

/// `size` is the one of all items together, unless some of them lie in others.
func list(_ title: String, _ items: [Item], size: Int64? = nil) {
    guard !items.isEmpty else { return }
    print("\n\(title): \(count(items.count, "item")), \(sizeText(size ?? items.size))")
    for item in items {
        let size = sizeText(item.size), padding = String(repeating: " ", count: max(0, 10 - size.count))
        let rule = item.rule.map { "  (\($0.text) in \(relativePath($0.file, in: folder)), line \($0.line))" } ?? ""
        print("  \(padding)\(size)  \(clean(relativePath(item.path, in: folder) + rule))")
    }
}

func list(_ title: String, _ skipped: [Skipped]) {
    guard !skipped.isEmpty else { return }
    print("\n\(title):")
    for item in skipped { print("  \(clean(item.name)): \(item.reason.text)") }
}

func show(_ scan: Scan) {
    print("Rules in \(clean(folder)):")
    for file in scan.ruleFiles {
        let state: String
        switch file.state {
        case .approved: state = "approved"
        case .notApproved: state = "not approved"
        case .unreadable(let reason): state = "cannot be used: \(reason.text)"
        }
        print("  \(clean(relativePath(file.path, in: folder))): \(state)")
        // Whoever approves these has to see them.
        if file.state == .notApproved { for line in file.lines where !line.isEmpty { print("      \(line)") } }
    }
    let above = matchedFromAbove(folder)   // approving the rules here can let them reach what an exception protected
    list("To be removed from iCloud", scan.matched)
    list("To be removed as well if a folder further up is watched", above)
    list("Skipped", scan.skipped)
    list("Fenced already", scan.fenced.filter { $0.rule != nil })
    list("No rule \(scan.readsAllRules ? "matches any more" : "that can be read matches"), but they stay fenced", scan.fenced.filter { $0.rule == nil })
    if !scan.renamed.isEmpty {
        print("\nRenamed by iCloud: \(count(scan.renamed.count, "item"))")
        for item in scan.renamed { print("  \(clean(item.name)), before: \(clean(relativePath(item.formerPath, in: folder)))") }
        print("Wait until iCloud has finished syncing. Then keep the folder with your files, delete the others with this name, and give it its old name.")
    }
    list("Folders that could not be searched", scan.unread)
    if scan.matched.isEmpty, above.isEmpty { print("\nNothing to remove from iCloud now.") }
    if let item = ignoredItem(around: folder) {
        print("\nNote: \(clean(item)) is out of iCloud already, with everything in it.")
    } else if !touchesICloud(folder) {
        print("\nNote: this folder is not in iCloud Drive, so the rules have no effect here.")
    }
}

func scanned() throws -> Scan {
    let scan = try Scan(of: folder)
    if scan.ruleFiles.isEmpty { fail("there is no .icloudignore in \(clean(folder)). To write one there: ifence init\(named)") }
    show(scan)
    if !scan.isComplete { fputs("ifence: not everything can be read or changed, so items that match may still sync\n", stderr) }
    return scan
}

/// Shows what will happen, asks, and does it. Returns false if something could not be done.
func apply(_ scan: Scan, thenWatch: Bool) throws -> Bool {
    var actions: [String] = []
    if !scan.matched.isEmpty {
        print("\nFiles stay on this Mac but disappear from iCloud and your other devices.")
        actions.append("remove \(count(scan.matched.count, "item")) from iCloud")
    }
    if scan.ruleFiles.contains(where: { $0.state == .notApproved }) { actions.append("approve these rules") }
    if thenWatch { actions.append("watch for new items") }
    if !actions.isEmpty {
        let question = actions.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        ask(question.prefix(1).uppercased() + question.dropFirst() + "?")
    }

    let done = try scan.apply()
    if !done.fenced.isEmpty { print("Fenced \(count(done.fenced.count, "item")), \(sizeText(done.fenced.size)).") }
    for item in done.skipped { fputs("ifence: not done: \(clean(item.name)): \(item.reason.text)\n", stderr) }
    return done.skipped.isEmpty && scan.isComplete
}

func watch() throws -> FolderWatch {
    let time = { Date().formatted(date: .omitted, time: .shortened) }
    return try FolderWatch(root: folder) { event in
        switch event {
        case .fenced(let item): print("\(time())  Fenced \(clean(item.name))")
        case .skipped(let item): print("\(time())  Not fenced: \(clean(item.name)): \(item.reason.text)")
        case .rules(let waiting, let missing):
            switch missing {
            case .main: print("\(time())  The .icloudignore in \(clean(folder)) is not found any more. Its rules fence nothing new.")
            case .all: print("\(time())  No .icloudignore is left in \(clean(folder)). Nothing new is fenced.")
            case nil: if waiting.isEmpty { print("\(time())  All rules are approved.") }
            }
            for file in waiting {
                let name = clean(relativePath(file.path, in: folder))
                if case .unreadable(let reason) = file.state {
                    print("\(time())  \(name) cannot be used: \(reason.text). Nothing in its folder is fenced.")
                } else {
                    print("\(time())  \(name) is not approved. Nothing in its folder is fenced until you approve it: ifence apply\(named)")
                }
            }
        case .access(let reason?): fail("cannot read \(clean(folder)): \(reason.text). Watching has ended.")
        case .access(nil): break
        case .gone: fail("\(clean(folder)) was moved or deleted. Watching has ended.")
        }
    }
}

func undo() throws -> Bool {
    let undo = try Undo(of: folder)
    var isComplete = undo.unread.isEmpty
    list("Will sync to iCloud again", undo.items, size: undo.size)
    list("Could not be checked", undo.unread)
    if undo.isEmpty {
        if isComplete { print("Nothing is fenced in \(clean(folder)).") }
        if let item = ignoredItem(around: folder) { print("Note: \(clean(item)) is out of iCloud, with everything in it.") }
    } else {
        let outer = ignoredItem(around: (folder as NSString).deletingLastPathComponent).map { "\(clean($0)) is out of iCloud, with everything in it" }
        let obstacle = outer ?? (touchesICloud(folder) ? nil : "This folder is not in iCloud Drive")
        print("\n" + (obstacle.map { $0 + ", so nothing is uploaded now." } ?? "iCloud uploads \(sizeText(undo.size)).")
            + " The approval of \(count(undo.approvals.count, "rule file")) is withdrawn.")
        ask(undo.items.isEmpty ? "Go on?" : "Let \(count(undo.items.count, "item")) sync again?")
        let failures = undo.perform()
        for item in failures { fputs("ifence: not changed: \(clean(item.name)): \(item.reason.text)\n", stderr) }
        if failures.isEmpty { print("Done.") } else { isComplete = false }
        if let rules = approvedRules(above: folder).first {
            print("Note: the approved rules in \(clean(rules)) also cover this folder. If that folder is watched, the items are fenced again.")
        }
    }
    if !undo.unread.isEmpty { fputs("ifence: what could not be checked may still be fenced or approved\n", stderr) }
    return isComplete
}

var running: FolderWatch?   // keeps it alive

do {
    switch command {
    case "init":
        try RuleFile.create(in: folder, text: RuleSet.text(for: RuleSet.allCases))
        print("Wrote \(clean(folder))/\(RuleFile.name). Change it as you like, then see what it does: ifence check\(named)")
    case "check":
        exit(try scanned().isComplete ? 0 : 1)
    case "apply":
        exit(try apply(scanned(), thenWatch: false) ? 0 : 1)
    case "watch":
        _ = try apply(scanned(), thenWatch: true)
        running = try watch()
        running?.rescan()
        print("Watching \(clean(folder)). Press Control-C to stop.")
        dispatchMain()
    default:
        exit(try undo() ? 0 : 1)
    }
} catch let error as RulesChanged {
    fail("\(clean(error.path)) changed in the meantime. Nothing was done. Please try again.")
} catch Reason.system(EEXIST) {
    fail("\(clean(folder))/\(RuleFile.name) already exists. Nothing was changed.")
} catch {
    fail("\(clean(folder)): \((error as? Reason)?.text ?? error.localizedDescription)")
}
