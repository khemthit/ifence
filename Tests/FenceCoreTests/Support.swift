import Foundation
@testable import FenceCore

/// A throw-away folder with its real path, removed when the test lets go of it. At the end of the program all of them are removed once more:
/// the windows of the last test may hold on to theirs until then, and macOS can bring one back when it writes the settings of a test late.
final class TempFolder {
    private static let lock = NSLock()
    private static var place = ProcessInfo.processInfo.environment["FENCE_PLACE"]
    private static var all: Set<String> = []
    private static let cleansUp: Void = { atexit { for path in TempFolder.all { try? FileManager.default.removeItem(atPath: path) } } }()

    /// See `evict`. Set before any test looks at the disk.
    private static let standsIn: Void = { Disk.datalessFlags |= UInt32(UF_NODUMP) }()

    let path: String

    init() {
        _ = Self.standsIn
        // For pictures, the first one lies in a certain place. That has to be new: whatever is there goes with this folder at the end.
        if let place = Self.place, mkdir(place, 0o700) == 0 {
            Self.place = nil
            path = String(cString: realpath(place, nil))
        } else {
            var template = Array((NSTemporaryDirectory() + "ifence-test-XXXXXX").utf8CString)
            path = String(cString: realpath(mkdtemp(&template), nil))
        }
        _ = Self.cleansUp
        Self.lock.withLock { _ = Self.all.insert(path) }
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    subscript(_ name: String) -> String { path + "/" + name }

    @discardableResult
    func folder(_ name: String) -> String {
        try! FileManager.default.createDirectory(atPath: self[name], withIntermediateDirectories: true)
        return self[name]
    }

    @discardableResult
    func file(_ name: String, _ text: String = "x") -> String {
        folder((name as NSString).deletingLastPathComponent)
        try! Data(text.utf8).write(to: URL(fileURLWithPath: self[name]))
        return self[name]
    }
}

/// A small seeded generator, so that a failing random case can be repeated.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Runs a program to its end and returns its exit status and output.
func run(_ program: String, _ arguments: [String], in folder: String? = nil, input: Data = Data(),
         environment: [String: String]? = nil) throws -> (status: Int32, output: Data, errors: String) {
    let temp = TempFolder()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
    if let environment { process.environment = environment }
    // Files instead of pipes: a full pipe would block a program with much output.
    try input.write(to: URL(fileURLWithPath: temp["in"]))
    for name in ["out", "err"] { temp.file(name, "") }
    process.standardInput = FileHandle(forReadingAtPath: temp["in"])
    process.standardOutput = FileHandle(forWritingAtPath: temp["out"])
    process.standardError = FileHandle(forWritingAtPath: temp["err"])
    try process.run()
    let limit = DispatchWorkItem { process.terminate() }   // a program that waits for something must not hold up everything
    DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: limit)
    process.waitUntilExit()
    limit.cancel()
    return (process.terminationStatus, try Data(contentsOf: URL(fileURLWithPath: temp["out"])),
            try String(contentsOfFile: temp["err"], encoding: .utf8))
}

extension TempFolder {
    func link(_ name: String, to target: String) { symlink(target, self[name]) }

    /// Lets an item pass for one that is only in iCloud. The real flag cannot be set, this one has no other meaning here.
    func evict(_ name: String) { lchflags(self[name], UInt32(UF_NODUMP)) }

    /// Fenced earlier, by us.
    func fence(_ item: String, at time: String) {
        folder(item)
        try! Disk.set(Attribute.fenced, to: time, on: self[item])
        try! Disk.set(Attribute.ignore, to: "1", on: self[item])
    }

    /// What iCloud does when it gets a folder from its server while the one here is out already: that one gets a number, and both were made
    /// in the same second. `mark`: when iFence has marked the new one, if it has.
    func bounce(_ item: String, to number: Int, mark: String? = nil) {
        let born = try! FileManager.default.attributesOfItem(atPath: self[item])[.creationDate] as! Date
        rename(self[item], self["\(item) \(number)"])
        if let mark { fence(item, at: mark) } else { folder(item) }
        setBirth(item, Date(timeIntervalSince1970: born.timeIntervalSince1970.rounded(.down)))
    }

    func setBirth(_ item: String, _ date: Date) { try! FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: self[item]) }

    func attribute(_ name: String, _ item: String) -> String? {
        var value = [UInt8](repeating: 0, count: 256)
        let count = getxattr(item.isEmpty ? path : self[item], name, &value, value.count, 0, XATTR_NOFOLLOW)
        return count < 0 ? nil : String(decoding: value[..<count], as: UTF8.self)
    }

    func isFenced(_ item: String) -> Bool {
        attribute("com.apple.fileprovider.ignore#P", item) == "1" && attribute("local.ifence", item) != nil
    }

    func isUntouched(_ item: String) -> Bool {
        attribute("com.apple.fileprovider.ignore#P", item) == nil && attribute("local.ifence", item) == nil
    }

    /// Everything a user could notice about a tree: names, kinds, modes, times, content and attributes.
    /// `changeTimes` also shows writes that put back what was there.
    func snapshot(changeTimes: Bool = false) -> [String] {
        var lines: [String] = []
        func add(_ path: String) {
            var status = stat()
            lstat(path, &status)
            var line = "\(path) mode=\(status.st_mode) flags=\(status.st_flags) size=\(status.st_size) mtime=\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)"
            if changeTimes { line += " ctime=\(status.st_ctimespec.tv_sec).\(status.st_ctimespec.tv_nsec)" }
            var names = [CChar](repeating: 0, count: 4096)
            let count = listxattr(path, &names, names.count, XATTR_NOFOLLOW)
            for name in names[..<max(count, 0)].split(separator: 0).map({ String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }).sorted()
            where name != "com.apple.provenance" {   // macOS sets this one by itself
                var value = [UInt8](repeating: 0, count: 256)
                line += " \(name)=\(value[..<max(getxattr(path, name, &value, value.count, 0, XATTR_NOFOLLOW), 0)])"
            }
            if status.st_mode & S_IFMT == S_IFREG { line += " content=\((try? Data(contentsOf: URL(fileURLWithPath: path)))?.hashValue ?? 0)" }
            lines.append(line)
            guard status.st_mode & S_IFMT == S_IFDIR else { return }
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() { add(path + "/" + name) }
        }
        add(path)
        return lines
    }
}
