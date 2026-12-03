import Foundation

/// Decides which discovered uninstall leftovers start selected.
///
/// Everything the scanner finds is still listed, but only leftovers whose
/// identity is provable from the app's bundle identifier start selected. A
/// name-matched folder is a guess, and a guessed row must never be one click
/// away from the Trash.
enum UninstallSelection {

    /// The owning identifiers stored in a container's
    /// `.com.apple.containermanagerd.metadata.plist`.
    struct ContainerMetadata: Equatable {
        let identifier: String?
        let creator: String?
    }

    /// High-confidence leftovers from `discovered`; see `isHighConfidence`.
    /// `metadata` is injectable so the rule can be exercised without touching
    /// the file system.
    static func defaultSelection(
        from discovered: Set<URL>,
        app: InstalledApp,
        metadata: (URL) -> ContainerMetadata? = UninstallSelection.containerMetadata(at:)
    ) -> Set<URL> {
        Set(discovered.filter { isHighConfidence($0, app: app, metadata: metadata) })
    }

    /// True when the item provably belongs to `app`:
    /// - the app bundle itself;
    /// - a file or folder named exactly the bundle id;
    /// - a file or folder whose name starts with `<bundle id>.` (prefs plist,
    ///   `.savedState`, `.binarycookies`, ByHost `<id>.<UUID>.plist`, helper /
    ///   ShipIt / receipt names);
    /// - a container whose MCM metadata identifier is the bundle id.
    ///
    /// The metadata *creator* is deliberately not used: group containers are
    /// shared (e.g. `UBF8T346G9.Office`), and the creator is the app that
    /// happened to create the container first, not the app that owns its data.
    static func isHighConfidence(
        _ url: URL,
        app: InstalledApp,
        metadata: (URL) -> ContainerMetadata? = UninstallSelection.containerMetadata(at:)
    ) -> Bool {
        if url.standardizedFileURL == app.path.standardizedFileURL { return true }

        let bundleID = app.bundleIdentifier.lowercased()
        guard !bundleID.isEmpty else { return false }

        let name = url.lastPathComponent.lowercased()
        if name == bundleID { return true }
        if name.hasPrefix(bundleID + ".") { return true }

        if let metadata = metadata(url),
           metadata.identifier?.lowercased() == bundleID {
            return true
        }

        return false
    }

    /// Reads the container manager metadata plist that every sandbox
    /// container, group container and application-script directory carries.
    /// Returns nil when the item is not a container or the plist is unreadable.
    static func containerMetadata(at url: URL) -> ContainerMetadata? {
        let plist = url.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        guard let dictionary = NSDictionary(contentsOf: plist) else { return nil }
        return ContainerMetadata(
            identifier: dictionary["MCMMetadataIdentifier"] as? String,
            creator: dictionary["MCMMetadataCreator"] as? String
        )
    }
}
