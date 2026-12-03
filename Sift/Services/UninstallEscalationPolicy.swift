import Foundation

/// Decides whether the uninstaller may escalate a root-owned path to the
/// administrator helper.
///
/// The list is deliberately narrow and path-shaped: only the protected roots
/// the uninstaller owns, only their direct children, never the roots. The
/// scanner may still discover deeper or shared paths; those stay unremovable
/// instead of turning the helper into a general root file-deletion tool.
enum UninstallEscalationPolicy {

    /// Vendor folders under `/Library/Application Support` that several apps
    /// share. Removing one app must never take another app's data with it.
    static let sharedVendorFolders: Set<String> = [
        "google", "microsoft", "adobe", "jetbrains", "mozilla", "apple"
    ]

    /// `/Library/Application Support` entries that are system-wide or shared,
    /// so they are never one app's leftovers. `CrashReporter` is scanned by
    /// `Locations` and holds every app's crash reports.
    static let protectedApplicationSupportNames: Set<String> =
        sharedVendorFolders.union(["crashreporter"])

    static func allows(
        _ path: String,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        isDirectory: (String) -> Bool = UninstallEscalationPolicy.isDirectory,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Bool {
        guard !path.isEmpty, path.hasPrefix("/"), !path.contains("\0") else { return false }

        // Refuse traversal outright; collapsing it first would hide the
        // attempt inside an unrelated path.
        if path.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
            return false
        }
        let normalized = normalize(path)
        guard !hasUnexpectedSymlink(in: normalized) else { return false }

        let normalizedHome = normalize(home)
        if isAppBundle(normalized, rootedAt: "/Applications")
            || isAppBundle(normalized, rootedAt: appRoot(normalizedHome)) {
            return true
        }
        if isDirectChild(normalized, of: "/private/var/db/receipts", extensions: ["bom", "plist"])
            || isDirectChild(normalized, of: "/var/db/receipts", extensions: ["bom", "plist"]) {
            return true
        }
        if isDirectChild(normalized, of: "/Library/LaunchDaemons", extensions: ["plist"])
            || isDirectChild(normalized, of: "/Library/LaunchAgents", extensions: ["plist"]) {
            return true
        }
        if directChildName(of: normalized, under: "/Library/PrivilegedHelperTools") != nil {
            // A privileged helper is always a file; a directory of that name
            // could carry another app's payload.
            return !isDirectory(normalized)
        }
        if isDirectChild(normalized, of: "/Library/Extensions", extensions: ["kext"]) {
            return true
        }
        if isDirectChild(normalized, of: "/Library/Internet Plug-Ins", extensions: nil) {
            return true
        }
        if let name = directChildName(of: normalized, under: "/Library/Application Support") {
            let lowered = name.lowercased()
            if lowered == "apple" || lowered.hasPrefix("com.apple.") { return false }
            if protectedApplicationSupportNames.contains(lowered) { return false }
            // Only app folders: an existing direct child that is a file is
            // not an app's support folder.
            return !exists(normalized) || isDirectory(normalized)
        }
        return false
    }

    private static func appRoot(_ home: String) -> String {
        home == "/" ? "/Applications" : home + "/Applications"
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: - Path shape

    /// Collapses duplicate slashes and `.`/`..` lexically. Foundation's
    /// `standardizingPath` must not be used here: on macOS it resolves the
    /// `/private/var` alias only when the path exists, so the same input would
    /// compare differently before and after the file is removed.
    static func normalize(_ path: String) -> String {
        var components: [String] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(String(component))
            }
        }
        return "/" + components.joined(separator: "/")
    }

    /// Any real path component that is a symlink makes the destination
    /// unverifiable; the uninstaller deletes the link target, not the link.
    /// `/tmp` and `/var` are the system's own aliases.
    private static func hasUnexpectedSymlink(in path: String) -> Bool {
        var url = URL(fileURLWithPath: path)
        while url.path != "/" {
            let current = url.path
            if current == "/tmp" || current == "/var" { return false }
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                return true
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == current { break }
            url = parent
        }
        return false
    }

    private static func isAppBundle(_ path: String, rootedAt root: String) -> Bool {
        guard path != root, isInside(path, root: root) else { return false }
        let relative = String(path.dropFirst(root.count + 1))
        return relative.split(separator: "/").contains { $0.lowercased().hasSuffix(".app") }
    }

    /// True when `path` is a direct child of `root` (never `root` itself).
    private static func isDirectChild(
        _ path: String,
        of root: String,
        extensions: Set<String>?
    ) -> Bool {
        guard let name = directChildName(of: path, under: root) else { return false }
        guard let extensions else { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return extensions.contains(ext)
    }

    private static func directChildName(of path: String, under root: String) -> String? {
        guard path != root, isInside(path, root: root) else { return nil }
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != "/", name != "." else { return nil }
        guard path == root + "/" + name else { return nil }
        return name
    }

    private static func isInside(_ path: String, root: String) -> Bool {
        if path == root { return true }
        let rootWithSeparator = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(rootWithSeparator)
    }
}
