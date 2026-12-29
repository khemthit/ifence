import Foundation

/// Why something was left alone.
public enum Reason: Error, Hashable, Sendable {
    case link
    case notDownloaded
    /// It has the ignore attribute, but not our own: some other tool did that.
    case ignoredByOther
    /// A rule file above it cannot be read, and might protect it.
    case rulesNotReadable
    /// A rule file above it is not approved, and might protect it.
    case rulesNotApproved
    /// A rule file above it is gone, and exceptions in there might have protected it.
    case exceptionsGone
    /// macOS itself refuses, for example because of the privacy settings.
    case notAllowed
    /// The owner and mode of the item refuse.
    case noPermission
    case vanished
    case notAFolder
    /// Its name cannot be written as a rule, because of a line break.
    case oddName
    /// Attributes belong to the file and not to a name, so the other name would leave iCloud as well.
    case secondName
    case system(Int32)

    init(errno code: Int32) {
        switch code {
        case ELOOP: self = .link               // from O_NOFOLLOW
        case EDEADLK: self = .notDownloaded    // the answer while downloads are switched off
        case EPERM: self = .notAllowed
        case EACCES: self = .noPermission
        case ENOENT, ENOTDIR: self = .vanished
        default: self = .system(code)
        }
    }

    /// Such items are left alone on purpose. Every other reason is a failure.
    var isIntended: Bool { [.link, .notDownloaded, .ignoredByOther, .secondName].contains(self) }

    /// In words, to be put behind a name.
    public var text: String {
        switch self {
        case .link: return "symbolic link"
        case .notDownloaded: return "not fully downloaded"
        case .ignoredByOther: return "already kept out of iCloud by another tool"
        case .rulesNotReadable: return "the rules there cannot be read"
        case .rulesNotApproved: return "the rules there are not approved"
        case .exceptionsGone: return "a .icloudignore that may have protected it is gone"
        case .notAllowed: return "macOS does not allow access"
        case .noPermission: return "no permission"
        case .vanished: return "not there any more"
        case .notAFolder: return "not a folder"
        case .oddName: return "no rule can be written for its name"
        case .secondName: return "the same file also has another name (hard link)"
        case .system(let code): return String(cString: strerror(code))
        }
    }
}

enum Attribute {
    /// Tells the macOS File Provider to leave an item out of iCloud. Apple does not document it.
    static let ignore = "com.apple.fileprovider.ignore#P"
    /// Marks the items that we fenced. The value is the time.
    static let fenced = "local.ifence"
    /// On a rule file: the fingerprint of the content the user approved.
    static let approved = "local.ifence.approved"
}

/// Looks at the disk and changes attributes. Plain system calls on purpose: Foundation may download an item that is
/// only in iCloud to answer a question about it.
///
/// Go from the top down. Asking about a deep path makes macOS download the folders on the way.
enum Disk {
    /// Holds for the whole process from the first look on.
    private static let downloadsAreOff = setiopolicy_np(
        IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0

    /// Set on items whose content is only in iCloud. Nobody but macOS can set it, so the tests add a flag of their own.
    static var datalessFlags = UInt32(SF_DATALESS)

    enum Kind { case folder, file, link, other }

    struct Info {
        let name: String
        let kind: Kind
        let size: Int64
        let device: dev_t
        let inode: ino_t
        /// When it was made, in seconds. iCloud knows no smaller parts.
        let born: Int
        /// Its content is only in iCloud.
        let isDataless: Bool
        let hasSecondName: Bool

        init(name: String, _ status: stat) {
            self.name = name
            switch status.st_mode & S_IFMT {
            case S_IFDIR: kind = .folder
            case S_IFREG: kind = .file
            case S_IFLNK: kind = .link
            default: kind = .other
            }
            size = status.st_size
            device = status.st_dev
            inode = status.st_ino
            born = status.st_birthtimespec.tv_sec
            isDataless = status.st_flags & datalessFlags != 0
            hasSecondName = kind == .file && status.st_nlink > 1
        }

        /// Until macOS 13, `photo.jpg` turned into `.photo.jpg.icloud` when only iCloud had its content.
        var missingName: String? {
            let scalars = name.unicodeScalars, end = ".icloud".unicodeScalars
            guard scalars.count > end.count + 1, scalars.first == ".", scalars.suffix(end.count).elementsEqual(end) else { return nil }
            return String(scalars.dropFirst().dropLast(end.count))
        }
    }

    /// nil when nothing is there.
    static func info(_ path: String) throws -> Info? {
        guard downloadsAreOff else { throw Reason.notDownloaded }
        var status = stat()
        guard lstat(path, &status) == 0 else {
            let reason = Reason(errno: errno)
            if reason == .vanished { return nil }
            throw reason
        }
        return Info(name: names(of: path, below: "")?.last ?? path, status)
    }

    /// Where an item is now, on the same disk as `root`. nil when it is gone.
    static func path(of inode: ino_t, near root: String) -> String? {
        var disk = statfs(), path = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard statfs(root, &disk) == 0, fsgetpath(&path, path.count, &disk.f_fsid, inode) > 0 else { return nil }
        return String(cString: path)
    }

    /// The content of a folder. Items that vanish meanwhile are left out.
    static func list(_ folder: String) throws -> [Info] {
        guard let info = try info(folder) else { throw Reason.vanished }
        guard !info.isDataless else { throw Reason.notDownloaded }   // opening it would download it
        guard info.kind != .link else { throw Reason.link }
        let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Reason(errno: errno) }
        guard let stream = fdopendir(descriptor) else { close(descriptor); throw Reason(errno: errno) }
        defer { closedir(stream) }
        var result: [Info] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw Reason(errno: errno) }
                return result
            }
            let name = UnsafeRawPointer(entry).advanced(by: MemoryLayout<dirent>.offset(of: \.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { continue }
            var status = stat()
            if fstatat(descriptor, name, &status, AT_SYMLINK_NOFOLLOW) == 0 {
                result.append(Info(name: String(cString: name), status))
            } else if errno != ENOENT {
                throw Reason(errno: errno)
            }
        }
    }

    /// Bytes in all files of an item together. `complete` is about what would leave iCloud with it: it insists on having seen
    /// everything, and throws when any part is only in iCloud or cannot be read. Folders in it that are out already do not count.
    static func size(of path: String, complete: Bool) throws -> Int64 {
        guard let item = try info(path) else { throw Reason.vanished }
        var total: Int64 = 0, folders: [String] = []
        func add(_ entry: Info, at path: String) throws {
            if complete, entry.isDataless || entry.missingName != nil { throw Reason.notDownloaded }
            if entry.kind == .file { total += entry.size }
            if entry.kind == .folder, !complete || (try? attribute(Attribute.ignore, of: path)) == nil { folders.append(path) }
        }
        try add(item, at: path)
        while let folder = folders.popLast() {
            do {
                for entry in try list(folder) { try add(entry, at: folder + "/" + entry.name) }
            } catch where !complete || error as? Reason == .vanished {
                continue
            }
        }
        return total
    }

    /// nil when the attribute is not set.
    static func attribute(_ name: String, of path: String) throws -> String? {
        guard downloadsAreOff else { throw Reason.notDownloaded }
        var value = [UInt8](repeating: 0, count: 128)
        let count = getxattr(path, name, &value, value.count, 0, XATTR_NOFOLLOW)
        if count >= 0 { return String(decoding: value[..<count], as: UTF8.self) }
        switch errno {
        case ENOATTR: return nil
        case ERANGE: return ""   // longer than anything we write
        default: throw Reason(errno: errno)
        }
    }

    static func set(_ name: String, to value: String, on path: String, onlyIfMissing: Bool = false) throws {
        let options = XATTR_NOFOLLOW | (onlyIfMissing ? XATTR_CREATE : 0)
        guard setxattr(path, name, value, value.utf8.count, 0, options) == 0 else { throw Reason(errno: errno) }
    }

    static func remove(_ name: String, from path: String) throws {
        guard removexattr(path, name, XATTR_NOFOLLOW) == 0 || errno == ENOATTR else { throw Reason(errno: errno) }
    }
}

/// `app/node_modules` for a path below a folder. Any other path stays as it is.
public func relativePath(_ path: String, in folder: String) -> String {
    guard let names = names(of: path, below: folder), !names.isEmpty else { return path }
    return names.joined(separator: "/")
}

/// The names on the way from a folder down to a path, or nil when the path lies elsewhere. Cuts between bytes:
/// for `Character`, a Thai vowel at the start of a name melts into the slash before it.
func names(of path: String, below root: String) -> [String]? {
    let slash = UInt8(ascii: "/")
    guard path.utf8.starts(with: root.utf8) else { return nil }
    let rest = path.utf8.dropFirst(root.utf8.count)
    guard rest.isEmpty || rest.first == slash else { return nil }
    return rest.split(separator: slash).map { String(decoding: $0, as: UTF8.self) }
}

/// What stands between the slashes, also when that is nothing. Cuts between bytes as well.
func pieces(of path: String) -> [String] {
    path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
}
