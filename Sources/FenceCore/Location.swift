import Foundation

/// The path without links and in the spelling on disk, as folder events report it. nil when nothing is there.
public func realPath(_ path: String) -> String? {
    guard (try? Disk.info(path)) != nil, let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return String(cString: real)
}

/// What an item keeps under every name and in every place on its disk.
public func fileNumber(of path: String) -> Int? { (try? Disk.info(path)).map { Int(truncatingIfNeeded: $0.inode) } }

/// Where a folder is that has left `path`. nil when it was deleted, or lies in the Trash.
public func newPlace(of number: Int, from path: String) -> String? {
    var near = path   // on the same disk
    while near != "/", (try? Disk.info(near)) == nil { near = (near as NSString).deletingLastPathComponent }
    guard let place = Disk.path(of: ino_t(truncatingIfNeeded: number), near: near), place != path, (try? Disk.info(place))?.kind == .folder else { return nil }
    return isInTrash(place) ? nil : place
}

/// Whether a path lies in the Trash. iCloud Drive has one of its own.
public func isInTrash(_ path: String) -> Bool { pieces(of: path).contains { $0 == ".Trash" || $0 == ".Trashes" } }

/// Whether one of two real paths contains the other.
public func overlap(_ first: String, _ second: String) -> Bool {
    names(of: first, below: second) != nil || names(of: second, below: first) != nil
}

/// The item that already keeps a path out of iCloud: the path itself or a folder above it.
public func ignoredItem(around path: String) -> String? {
    var path = path
    while path != "/", !path.isEmpty {
        if (try? Disk.attribute(Attribute.ignore, of: path)) != nil { return path }
        path = (path as NSString).deletingLastPathComponent
    }
    return nil
}

/// The approved rule files further up, the nearest one first. Whoever watches their folders also fences what lies in
/// this one.
public func approvedRules(above path: String) -> [String] {
    var folder = (path as NSString).deletingLastPathComponent, found: [String] = []
    while folder != "/", !folder.isEmpty {
        if let file = RuleFile.load(from: folder), file.state == .approved { found.append(file.path) }
        folder = (folder as NSString).deletingLastPathComponent
    }
    return found
}

/// What rules further up match in a folder, when its own rules count as they are written now, or as they are in `draft`.
public func matchedFromAbove(_ folder: String, draft: RuleFile? = nil) -> [Item] {
    guard let file = approvedRules(above: folder).last,
          let walker = try? Walker(root: (file as NSString).deletingLastPathComponent, measures: true, draft: draft) else { return [] }
    if let place = walker.follow(folder) { walker.search(place) }
    return walker.scan.matched.filter { names(of: $0.rule!.file, below: folder) == nil }.sorted { $0.path < $1.path }
}

/// Whether a real path lies in iCloud Drive.
public func isInICloud(_ path: String, home: String = NSHomeDirectory()) -> Bool {
    let home = realPath(home) ?? home   // it may be a link to another disk
    if names(of: path, below: home + "/Library/Mobile Documents")?.isEmpty == false { return true }
    // These two sync when the user turned that on. Every other place that macOS calls ubiquitous belongs to another
    // provider, such as Google Drive.
    return ["Desktop", "Documents"].contains { folder in
        let folder = home + "/" + folder
        return names(of: path, below: folder) != nil && [path, folder].contains {
            (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false
        }
    }
}

/// Whether something in a real path may lie in iCloud Drive. The home folder is not in there, but contains it.
public func touchesICloud(_ path: String, home: String = NSHomeDirectory()) -> Bool {
    isInICloud(path, home: home) || overlap(path, (realPath(home) ?? home) + "/Library/Mobile Documents")
}

/// `1 item`, `2 items`.
public func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }

/// Like Finder: 3,200,000,000 is "3.2 GB". In English, as everything else the program says.
public func sizeText(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "en_US")))
}
