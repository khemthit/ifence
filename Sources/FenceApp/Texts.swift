import FenceCore
import SwiftUI

/// Without links, as all paths here. A home can lie on another disk.
private let home = realPath(NSHomeDirectory()) ?? NSHomeDirectory()
let iCloudDrive = home + "/Library/Mobile Documents/com~apple~CloudDocs"

/// A path as the user knows it. On disk, iCloud Drive has a name that nobody has seen.
func shownPath(_ path: String) -> String {
    for (folder, name) in [(iCloudDrive, "iCloud Drive"), (home, "~")] {
        if path == folder { return name }
        let rest = relativePath(path, in: folder)
        if rest != path { return name + "/" + rest }
    }
    return path
}

/// `app3/node_modules`: most items share their own name, so the folder around them has to help.
func shortName(_ path: String) -> String { (shownPath(path) as NSString).pathComponents.suffix(2).joined(separator: "/") }

/// What a folder is called here. Where others have the same name, the folder around it has to help.
func folderName(_ path: String, among others: [String] = []) -> String {
    func name(_ path: String) -> String { path == iCloudDrive ? "iCloud Drive" : isOfApp(path) ? FileManager.default.displayName(atPath: path) : (path as NSString).lastPathComponent }
    return others.contains { $0 != path && name($0) == name(path) } ? shortName(path) : name(path)
}

/// A name for a menu, which is as wide as its longest line and would show every line break, as in the `Icon\r` of Finder.
func shortened(_ name: String) -> String {
    let line = name.split(whereSeparator: \.isNewline).joined(separator: " ")
    return line.count > 32 ? "\(line.prefix(16))…\(line.suffix(15))" : line
}

/// Whether an app such as Pages keeps its documents there, beside iCloud Drive. Finder shows that folder with the name of the app.
func isOfApp(_ path: String) -> Bool {
    let around = (path as NSString).deletingLastPathComponent
    return (around as NSString).deletingLastPathComponent.hasSuffix("/Library/Mobile Documents") && !around.hasSuffix("/com~apple~CloudDocs")
}

/// What Finder shows as one file. A photo library is a folder on the disk, and no list belongs in there. `path` must not be a link.
func isFile(_ path: String) -> Bool {
    let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    return values.map { $0.isDirectory != true || $0.isPackage == true } == true
}

/// Finder does not show what begins with a dot, and would mark something else.
func showInFinder(_ path: String) {
    if let folder = folderToOpen(for: path) { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) } else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
}

/// For something that Finder does not show: itself, or the folder around it. Never a package, because opening one could start a program.
func folderToOpen(for path: String) -> String? {
    guard (path as NSString).lastPathComponent.hasPrefix(".") else { return nil }
    var isFolder: ObjCBool = false
    let opensItself = FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path)
    return opensItself ? path : (path as NSString).deletingLastPathComponent
}

/// One item in a list, with a few words about it.
struct Line: View {
    let path: String
    let name: String
    let words: String

    var body: some View {
        HStack {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(words).foregroundStyle(.secondary).monospacedDigit()
        }
        .help(shownPath(path))
    }
}
