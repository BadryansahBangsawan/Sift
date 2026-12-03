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
    /// - a known per-app artifact: `<bundle id>.plist` / `.savedState` /
    ///   `.binarycookies` / `.bom`, ByHost `<id>.<UUID>.plist` (UUID shaped),
    ///   or a `<bundle id>.helper*` / `.ShipIt*` helper;
    /// - a container whose MCM metadata identifier is the bundle id.
    ///
    /// An arbitrary `<bundle id>.*` sibling is *not* high confidence: another
    /// app's identifier can share the prefix (e.g.
    /// `org.mozilla.firefox.nightly`), so it stays listed but unselected.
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
        if isKnownArtifactName(name, bundleID: bundleID) { return true }

        if let metadata = metadata(url),
           metadata.identifier?.lowercased() == bundleID {
            return true
        }

        return false
    }

    /// Suffixes that only this app's own artifacts use. Compared against the
    /// lowercased file name, starting after `<bundle id>.`.
    private static func isKnownArtifactName(_ name: String, bundleID: String) -> Bool {
        guard name.hasPrefix(bundleID + ".") else { return false }
        let suffix = String(name.dropFirst(bundleID.count + 1))

        switch suffix {
        case "plist", "savedstate", "binarycookies", "bom":
            return true
        default:
            break
        }
        for helper in ["helper", "shipit"]
        where suffix == helper || suffix.hasPrefix(helper + ".") || suffix.hasPrefix(helper + " ") {
            return true
        }
        return isByHostUUIDPlist(suffix)
    }

    /// ByHost preferences are `<bundle id>.<UUID>.plist`. Requiring the UUID
    /// shape is what keeps `<bundle id>.nightly.plist` unselected.
    private static func isByHostUUIDPlist(_ suffix: String) -> Bool {
        let plistExtension = ".plist"
        guard suffix.hasSuffix(plistExtension) else { return false }
        let uuid = suffix.dropLast(plistExtension.count)
        let groups = uuid.split(separator: "-", omittingEmptySubsequences: false)
        let expectedLengths = [8, 4, 4, 4, 12]
        guard groups.count == expectedLengths.count else { return false }
        for (group, length) in zip(groups, expectedLengths) {
            guard group.count == length, group.allSatisfy({ $0.isHexDigit }) else { return false }
        }
        return true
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
