import AppKit

/// "Keep Out of iCloud…" among the Quick Actions of Finder. It only hands the folders to the app around it, which shows what would happen.
@objc(FinderAction) final class FinderAction: NSObject, NSExtensionRequestHandling {
    /// macOS starts the app if it does not run yet, and tells the user if that fails.
    var open = NSWorkspace.shared.open(_:withApplicationAt:configuration:completionHandler:)
    /// Where this program lies: iFence.app/Contents/PlugIns/FinderAction.appex
    var place = Bundle.main.bundleURL

    func beginRequest(with context: NSExtensionContext) {
        let app = place.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var folders: [URL] = []
        let all = DispatchGroup()
        for item in (context.inputItems as? [NSExtensionItem] ?? []).flatMap({ $0.attachments ?? [] }) {
            all.enter()
            // Finder gives no address of a folder, only the folder itself.
            _ = item.loadInPlaceFileRepresentation(forTypeIdentifier: "public.folder") { folder, isInPlace, _ in
                DispatchQueue.main.async {
                    if let folder, isInPlace { folders.append(folder) }   // not a copy of it
                    all.leave()
                }
            }
        }
        // Without a folder it ends quietly: Finder can ask even though the selection does not fit the rule in the Info.plist, and an
        // error so soon ends this program with a crash. No list goes back: Finder can take that for "this is left of what was selected".
        all.notify(queue: .main) { [open] in
            let end = { context.completeRequest(returningItems: nil) }
            folders.isEmpty ? end() : open(folders, app, .init()) { _, _ in end() }
        }
    }
}

/// The start of every app extension. No header of macOS declares it, because Xcode names it to the linker.
@_silgen_name("NSExtensionMain") func extensionMain(_ count: Int32, _ arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
exit(extensionMain(CommandLine.argc, CommandLine.unsafeArgv))
