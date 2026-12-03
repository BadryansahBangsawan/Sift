import Foundation

actor ScanEngine {
    private let fileManager = FileManager.default
    private let home: String
    /// Roots whose direct children are treated as system temporary space.
    /// Injected by tests so they never enumerate the real /tmp on the host.
    private let tmpRoots: [String]
    /// Clock for the tmp staleness check, injected by tests.
    private let now: () -> Date
    /// Whether an app with this bundle identifier is running. Injected so the
    /// Claude VM bundle guard can be tested without Claude installed.
    private let isAppRunning: (String) -> Bool
    /// Disk capacity and purgeable space. Injected so the Purgeable Space
    /// category can be tested without a disk that reports purgeable space.
    private let diskInfoProvider: @Sendable () -> DiskInfo

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        tmpRoots: [String] = TmpJunkPolicy.roots,
        now: @escaping () -> Date = Date.init,
        isAppRunning: @escaping (String) -> Bool = { bundleID in
            RunningAppGuard.systemIsRunning(bundleIdentifier: bundleID, appURL: nil)
        },
        diskInfoProvider: @escaping @Sendable () -> DiskInfo = { ScanEngine.readDiskInfo() }
    ) {
        home = XcodeBuildMCPDerivedDataSupport.canonicalHomeDirectory(homeDirectory).path
        self.tmpRoots = tmpRoots
        self.now = now
        self.isAppRunning = isAppRunning
        self.diskInfoProvider = diskInfoProvider
    }

    /// Live path reporter for the dashboard's scanning ticker. Throttled so
    /// a directory with thousands of entries doesn't flood the main actor.
    private var onPath: (@Sendable (String) -> Void)?
    private var lastReport = Date.distantPast

    /// `path` is an autoclosure so the String is only materialized after the
    /// throttle gate passes — a deep home-directory walk enumerates hundreds
    /// of thousands of entries and only ~12/sec are ever displayed.
    private func report(_ path: @autoclosure () -> String) {
        guard let onPath else { return }
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.1 else { return }
        lastReport = now
        onPath(path())
    }

    enum NodeCacheManager: String, CaseIterable {
        case npm
        case yarn
        case pnpm
    }

    // MARK: - Public API

    func scanCategory(
        _ category: CleaningCategory,
        onPath: (@Sendable (String) -> Void)? = nil
    ) async -> CategoryResult {
        self.onPath = onPath
        defer { self.onPath = nil }
        switch category {
        case .smartScan:
            return CategoryResult(category: category, items: [], totalSize: 0)
        case .systemJunk:
            return scanSystemJunk()
        case .userCache:
            return scanUserCache()
        case .aiApps:
            return scanAIApps()
        case .mailAttachments:
            return scanMailAttachments()
        case .largeFiles:
            return scanLargeFiles()
        case .installers:
            return scanInstallers()
        case .trash:
            return scanTrash()
        case .purgeableSpace:
            return scanPurgeableSpace()
        case .xcodeJunk:
            return scanXcodeJunk()
        case .brewCache:
            return await scanBrewCache()
        case .nodeCache:
            return await scanNodeCache()
        case .dockerCache:
            return await scanDockerCache()
        case .universalBinaries:
            return scanUniversalBinaries()
        case .languageFiles:
            return scanLanguageFiles()
        }
    }

    /// Total allocated size of ~/Library/Containers, for the dashboard's
    /// "Containers" figure. Informational only: nothing here becomes a
    /// cleanup item. Unreadable containers are skipped, and the walk stops
    /// early when the calling task is cancelled.
    func containersSize(onPath: (@Sendable (String) -> Void)? = nil) -> Int64 {
        self.onPath = onPath
        defer { self.onPath = nil }
        return directorySize(path: "\(home)/Library/Containers")
    }

    func getDiskInfo() -> DiskInfo {
        diskInfoProvider()
    }

    /// Reads capacity and APFS purgeable space from the startup volume.
    ///
    /// Purgeable is `volumeAvailableCapacityForImportantUsage` minus the plain
    /// free capacity: the extra space macOS can reclaim when something
    /// important needs it. That figure already counts local Time Machine
    /// snapshots, so snapshot sizes must never be added on top.
    nonisolated static func readDiskInfo() -> DiskInfo {
        var info = DiskInfo()
        let fileManager = FileManager.default
        do {
            let attrs = try fileManager.attributesOfFileSystem(forPath: "/")
            if let total = attrs[.systemSize] as? Int64 {
                info.totalSpace = total
            }
            if let free = attrs[.systemFreeSize] as? Int64 {
                info.freeSpace = free
            }
            info.usedSpace = info.totalSpace - info.freeSpace

            // Use URLResourceValues for accurate purgeable space detection
            let rootURL = URL(fileURLWithPath: "/")
            let values = try rootURL.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ])
            if let importantCapacity = values.volumeAvailableCapacityForImportantUsage,
               let freeCapacity = values.volumeAvailableCapacity {
                // Purgeable = important capacity (free + purgeable) minus actual free
                let purgeable = importantCapacity - Int64(freeCapacity)
                if purgeable > 10 * 1024 * 1024 { // Only report if > 10 MB
                    info.purgeableSpace = purgeable
                }
            }
        } catch {
            Logger.shared.log("Disk info unavailable: \(error.localizedDescription)", level: .warning)
        }
        return info
    }

    // MARK: - Scanners

    private func scanSystemJunk() -> CategoryResult {
        var items: [CleanableItem] = []
        var totalSize: Int64 = 0

        let systemPaths = [
            "/Library/Caches",
            "/Library/Logs",
            "/private/var/log",
            "\(home)/Library/Logs",
        ]

        // AI tool log folders under ~/Library/Logs are rows in the AI tools
        // category. Listing them here as well made the dashboard count the
        // same bytes twice and offered the same folder for deletion twice.
        let excludedHomeLogs = Self.rootsClaimedByAITools(home: home, under: "\(home)/Library/Logs")

        for path in systemPaths {
            let excluded = path == "\(home)/Library/Logs" ? excludedHomeLogs : []
            let scanned = scanDirectory(
                path: path,
                category: .systemJunk,
                recursive: true,
                maxDepth: 3,
                excluding: excluded
            )
            items.append(contentsOf: scanned)
        }

        for root in tmpRoots {
            items.append(contentsOf: scanTmpEntries(root: root))
        }

        totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .systemJunk, items: items, totalSize: totalSize)
    }

    /// Direct children of a system temp root are offered only when they are
    /// provably unused (see `TmpJunkPolicy`) and always start unselected: the
    /// user opts in, the scheduler and the auto clean never touch them.
    private func scanTmpEntries(root: String) -> [CleanableItem] {
        guard fileManager.fileExists(atPath: root),
              fileManager.isReadableFile(atPath: root) else { return [] }

        let entries = (try? fileManager.contentsOfDirectory(atPath: root)) ?? []
        let clock = now()
        var items: [CleanableItem] = []

        for name in entries {
            if Task.isCancelled { break }
            let path = (root as NSString).appendingPathComponent(name)
            report(path)
            let inspection = TmpJunkPolicy.inspect(path: path, now: clock, fileManager: fileManager)
            guard inspection.isOfferable, inspection.size > 1024 else { continue }
            items.append(CleanableItem(
                name: name,
                path: path,
                size: inspection.size,
                category: .systemJunk,
                isSelected: false,
                lastModified: inspection.newestModification
            ))
        }

        return items
    }

    private func scanUserCache() -> CategoryResult {
        var items: [CleanableItem] = []
        // Exclude cache roots claimed by dedicated categories to avoid double-counting,
        // plus cloud File Provider state, which lives under Caches but is a live
        // database rather than reclaimable junk (issue #142).
        //
        // Two of those roots (com.apple.dt.Xcode and org.swift.swiftpm) belong
        // to Xcode Junk, and every AI tool cache under ~/Library/Caches is
        // already a row in the AI tools category. Without them here the same
        // bytes were counted twice on the dashboard and cleaned twice.
        let cachesRoot = "\(home)/Library/Caches"
        let dedicatedCacheRoots = [
            "\(cachesRoot)/Homebrew",
            "\(cachesRoot)/npm",
            "\(cachesRoot)/Yarn",
            "\(cachesRoot)/dev.kdrag0n.MacVirt",
            "\(cachesRoot)/com.apple.dt.Xcode",
            "\(cachesRoot)/org.swift.swiftpm",
        ] + AIToolCleanupCatalog.specs(home: home)
            .map(\.path)
            .filter { $0.hasPrefix(cachesRoot + "/") }
        let excludedRootPaths = Set(
            (dedicatedCacheRoots
                + ProviderPaths.deniedRoots(homeDirectory: URL(fileURLWithPath: home, isDirectory: true)))
                .map(normalizePath)
        )

        // Dynamically enumerate ~/Library/Caches/ so every subdirectory is visible
        let cachePath = "\(home)/Library/Caches"
        let scanned = scanDirectory(
            path: cachePath,
            category: .userCache,
            recursive: false,
            maxDepth: 1,
            excluding: excludedRootPaths
        )
        items.append(contentsOf: scanned)

        // Also scan for npm/pip/yarn caches
        let devCaches = [
            "\(home)/.cache/pip",
            "\(home)/Library/Caches/pip",
        ]

        for path in devCaches {
            if let item = makeCleanupItem(
                name: URL(fileURLWithPath: path).lastPathComponent,
                path: path,
                category: .userCache
            ) {
                items.append(item)
            }
        }

        // Sandboxed apps keep their caches inside per-app containers, not
        // ~/Library/Caches — on modern macOS this is where most of the
        // "user cache" gigabytes actually live. One item per container,
        // skipping near-empty caches (< 1 MB).
        let containerRoots = [
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
        ]
        for root in containerRoots {
            guard let containers = try? fileManager.contentsOfDirectory(atPath: root) else { continue }
            // App containers nest caches under Data/; group containers don't.
            let cacheSubpath = root.hasSuffix("Group Containers")
                ? "Library/Caches"
                : "Data/Library/Caches"
            for container in containers {
                let cachePath = (root as NSString)
                    .appendingPathComponent(container)
                    .appending("/" + cacheSubpath)
                // Same symlink defense as scanDirectory: an app at this UID
                // could plant Data or Data/Library as a symlink into an
                // allow-listed root and have the target sized here and later
                // deleted. Only accept paths that resolve to themselves.
                let resolvedCachePath = URL(fileURLWithPath: cachePath).resolvingSymlinksInPath().path
                guard normalizePath(resolvedCachePath) == normalizePath(cachePath) else { continue }

                // Apple's own containers back Spotlight, Photos analysis and
                // geolocation; third-party caches are live while the app runs.
                // Both stay visible but start unselected so a default clean
                // never pulls the rug from under a running system daemon.
                let isGroupContainer = root.hasSuffix("Group Containers")
                let owner = Self.containerOwnerIdentifier(
                    container: container,
                    at: root,
                    isGroupContainer: isGroupContainer,
                    fileManager: fileManager
                )
                let isAppleOwned = Self.isAppleOwnedContainerIdentifier(owner)
                    || Self.isAppleOwnedContainerIdentifier(container)
                let isRunning = !isAppleOwned && isAppRunning(owner)
                let note: String?
                if isRunning {
                    note = String(localized: "Quit the app to clean this cache.")
                } else if isAppleOwned {
                    note = String(localized: "macOS system cache — not selected by default")
                } else {
                    note = nil
                }
                if let item = makeCleanupItem(
                    name: "\(container) (sandbox cache)",
                    path: cachePath,
                    category: .userCache,
                    isSelected: !isAppleOwned && !isRunning,
                    minimumSize: 1024 * 1024,
                    note: note
                ) {
                    items.append(item)
                }
            }
        }

        // Per-app HTTP cookie/response storage — one entry per app, same
        // non-recursive shape as the top-level Caches pass above. CFNetwork
        // keeps each native app's cookies and HSTS state here, i.e. live
        // login sessions rather than regenerable cache, so these entries
        // start unselected and the user opts in per app.
        let httpStorages = scanDirectory(
            path: "\(home)/Library/HTTPStorages",
            category: .userCache,
            recursive: false,
            maxDepth: 1,
            isSelected: false
        )
        items.append(contentsOf: httpStorages)

        let uniqueItems = deduplicatedItems(items)
        let totalSize = uniqueItems.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .userCache, items: uniqueItems, totalSize: totalSize)
    }

    /// The bundle identifier that owns a sandbox container: a UUID-named app
    /// container's `MCMMetadataIdentifier`, a group container's
    /// `MCMMetadataCreator`, or the container name itself when the metadata
    /// plist is missing or unreadable.
    nonisolated static func containerOwnerIdentifier(
        container: String,
        at root: String,
        isGroupContainer: Bool,
        fileManager: FileManager
    ) -> String {
        let metadataURL = URL(fileURLWithPath: root)
            .appendingPathComponent(container)
            .appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        let metadata = NSDictionary(contentsOf: metadataURL)
        if isGroupContainer {
            return metadata?["MCMMetadataCreator"] as? String ?? container
        }
        // Only UUID-named app containers need the plist; named containers are
        // already the bundle identifier.
        guard container.count == 36, container.contains("-") else { return container }
        return metadata?["MCMMetadataIdentifier"] as? String ?? container
    }

    /// Whether a sandbox container identifier belongs to macOS itself:
    /// `com.apple.*` app containers, `group.com.apple.*` group containers,
    /// and Apple-team-prefixed group containers such as
    /// `243LU875E5.groups.com.apple.podcasts`.
    nonisolated static func isAppleOwnedContainerIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix("com.apple.")
            || identifier.hasPrefix("group.com.apple.")
            || identifier.contains(".com.apple.")
    }

    /// Roots under `root` that a dedicated AI tools row already claims, in the
    /// normalized form `scanDirectory(excluding:)` compares against.
    nonisolated static func rootsClaimedByAITools(home: String, under root: String) -> Set<String> {
        Set(
            AIToolCleanupCatalog.specs(home: home)
                .map(\.path)
                .filter { $0.hasPrefix(root + "/") }
                .map { ($0 as NSString).standardizingPath }
        )
    }

    private func scanAIApps() -> CategoryResult {
        var entries: [(item: CleanableItem, tool: AIToolCleanupCatalog.AITool)] = []

        for spec in AIToolCleanupCatalog.specs(home: home) {
            var note = spec.note
            if let bundleID = spec.requiresQuitBundleID, isAppRunning(bundleID) {
                // Still offered (it is opt-in either way) but says why it is
                // currently skipped; the cleaner re-checks the guard.
                note = String(localized: "Quit Claude to remove this.")
            }
            guard let item = makeCleanupItem(
                name: spec.name,
                path: spec.path,
                category: .aiApps,
                isSelected: !spec.isOptIn,
                minimumSize: spec.isOptIn ? 0 : 1024,
                companionPaths: spec.companionPaths,
                note: note,
                movesToTrash: spec.isOptIn
            ) else { continue }
            entries.append((item, spec.tool))
        }

        entries.append(contentsOf: scanAISessions())

        // Group by tool in the rail's order, largest first inside a tool.
        let items = entries.sorted { left, right in
            if left.tool.order != right.tool.order { return left.tool.order < right.tool.order }
            if left.item.size != right.item.size { return left.item.size > right.item.size }
            return left.item.name.localizedStandardCompare(right.item.name) == .orderedAscending
        }.map { $0.item }
        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .aiApps, items: items, totalSize: totalSize)
    }

    /// One item per Claude Code and omp transcript, with its companion folder
    /// folded into the same item. A session modified within the last ten
    /// minutes is treated as open and not offered at all.
    private func scanAISessions() -> [(item: CleanableItem, tool: AIToolCleanupCatalog.AITool)] {
        var results: [(item: CleanableItem, tool: AIToolCleanupCatalog.AITool)] = []
        let timestamp = now()

        for location in AIToolCleanupCatalog.sessionLocations(home: home) {
            let projects = (try? fileManager.contentsOfDirectory(atPath: location.root)) ?? []
            for project in projects.sorted() where !project.hasPrefix(".") && project != "memory" {
                let projectPath = location.root + "/" + project
                let names = (try? fileManager.contentsOfDirectory(atPath: projectPath)) ?? []
                for name in names.sorted() where name.hasSuffix(".jsonl") {
                    let path = projectPath + "/" + name
                    guard let spec = AIToolCleanupCatalog.sessionSpec(for: path, home: home),
                          let modified = fileModDate(path: path),
                          timestamp.timeIntervalSince(modified) > AIToolCleanupCatalog.openSessionWindow,
                          let fileSize = fileSize(path: path)
                    else { continue }

                    let companionSize = spec.companionPaths.reduce(Int64(0)) { total, companion in
                        total.saturatedSum(itemSize(atPath: companion))
                    }
                    let display = AIToolCleanupCatalog.projectDisplayName(fromEncodedDirectory: project)
                    let name = "\(display) — \(AIToolCleanupCatalog.sessionDateText(modified))"
                    results.append((
                        CleanableItem(
                            name: name,
                            path: path,
                            size: fileSize.saturatedSum(companionSize),
                            category: .aiApps,
                            isSelected: false,
                            lastModified: modified,
                            companionPaths: spec.companionPaths,
                            note: location.note,
                            movesToTrash: true
                        ),
                        location.tool
                    ))
                }
            }
        }
        return results
    }

    /// File or directory size for a path that may not exist (a session's
    /// companion folder is optional).
    private func itemSize(atPath path: String) -> Int64 {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { return 0 }
        if isDirectory.boolValue { return directorySize(path: path) }
        return fileSize(path: path) ?? 0
    }

    private func scanMailAttachments() -> CategoryResult {
        var items: [CleanableItem] = []

        let mailPaths = [
            "\(home)/Library/Mail Downloads",
            "\(home)/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
        ]

        for path in mailPaths {
            let scanned = scanDirectory(path: path, category: .mailAttachments, recursive: true, maxDepth: 3)
            items.append(contentsOf: scanned)
        }

        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .mailAttachments, items: items, totalSize: totalSize)
    }

    private func scanLargeFiles() -> CategoryResult {
        var items: [CleanableItem] = []

        // Honor the thresholds the user set in Settings → Cleaning. These keys
        // were previously surfaced in the UI but never read here, so the sliders
        // did nothing; defaults match the old hardcoded 100 MB / 12-month values.
        let defaults = UserDefaults.standard
        let thresholdMB = defaults.object(forKey: "settings.cleaning.largeFileThreshold") as? Int ?? 100
        let oldFileMonths = defaults.object(forKey: "settings.cleaning.oldFileMonths") as? Int ?? 12
        let minSize = Int64(max(1, thresholdMB)) * 1024 * 1024
        let oldCutoff = Calendar.current.date(byAdding: .month, value: -max(1, oldFileMonths), to: Date())
            ?? Date.distantPast

        // Folders the user excluded from the large-file scan (issue #121) —
        // e.g. VM images, media libraries, project assets they never want
        // surfaced. Files anywhere inside an excluded folder are skipped, and
        // the directory subtree is pruned so we don't even walk it.
        let excludedFolders = (defaults.stringArray(forKey: "settings.cleaning.largeFileExcludedFolders") ?? [])
            .map(normalizePath)
            .filter { !$0.isEmpty }

        // Honor the "Skip hidden files during scan" toggle, which was a dead
        // control until now (no scanner read it). Default true preserves the
        // previous always-skip behavior.
        let skipHidden = defaults.object(forKey: "settings.cleaning.skipHiddenFiles") as? Bool ?? true
        let treatPlaceholdersAsFiles = defaults.bool(forKey: Self.treatICloudPlaceholdersAsFilesKey)
        var enumerationOptions: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if skipHidden { enumerationOptions.insert(.skipsHiddenFiles) }

        func isExcluded(_ path: String) -> Bool {
            let normalized = normalizePath(path)
            return excludedFolders.contains { normalized == $0 || normalized.hasPrefix($0 + "/") }
        }

        let searchPaths = [
            "\(home)/Downloads",
            "\(home)/Documents",
            "\(home)/Desktop",
        ]

        for basePath in searchPaths {
            guard let enumerator = fileManager.enumerator(
                at: URL(fileURLWithPath: basePath),
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                options: enumerationOptions
            ) else { continue }

            // No entry cap. A 5k cap was here previously and meant any user
            // with hundreds of thousands of small files (e.g. node_modules
            // checkouts) would never see anything past entry 5k — the
            // scattered 100+ MB files were always past that bound.
            for case let fileURL as URL in enumerator {
                // Prune excluded subtrees: hitting the excluded directory itself
                // skips its whole contents; for files the call is a harmless no-op.
                // Skip the path normalization entirely when nothing is excluded.
                if !excludedFolders.isEmpty, isExcluded(fileURL.path) {
                    enumerator.skipDescendants()
                    continue
                }
                report(fileURL.path)
                guard let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                      let isFile = resourceValues.isRegularFile, isFile,
                      let fileSize = resourceValues.fileSize
                else { continue }

                let size = Int64(fileSize)
                let modDate = resourceValues.contentModificationDate

                // Installers get their own category, so a `.dmg` or `.pkg` must
                // not show up here too — otherwise the same bytes are counted
                // twice and one listing goes stale when the other is cleaned.
                let isInstaller = InstallerScan.extensions.contains(fileURL.pathExtension.lowercased())

                if !isInstaller,
                   size > minSize || (modDate != nil && modDate! < oldCutoff && size > 10 * 1024 * 1024),
                   includesFile(fileURL, treatICloudPlaceholdersAsFiles: treatPlaceholdersAsFiles) {
                    items.append(CleanableItem(
                        name: fileURL.lastPathComponent,
                        path: fileURL.path,
                        size: size,
                        category: .largeFiles,
                        isSelected: false, // Don't auto-select large files
                        lastModified: modDate,
                        // The user's own file: it leaves through the Trash.
                        movesToTrash: true
                    ))
                }
            }
        }

        items.sort { $0.size > $1.size }
        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .largeFiles, items: items, totalSize: totalSize)
    }

    /// Disk images and flat packages the user downloaded and never deleted.
    ///
    /// Scoped to the same three user folders as `scanLargeFiles()` so the two
    /// categories agree about what "the user's own files" means. Nothing is
    /// auto-selected: an installer is a deliberate download, and deleting one
    /// the user still means to run is not recoverable from here.
    private func scanInstallers() -> CategoryResult {
        var items: [CleanableItem] = []

        let defaults = UserDefaults.standard

        // Same folder exclusions and hidden-file toggle as the large-file
        // sweep: a folder the user opted out of must stay opted out no matter
        // which category is looking at it.
        let excludedFolders = (defaults.stringArray(forKey: "settings.cleaning.largeFileExcludedFolders") ?? [])
            .map(normalizePath)
            .filter { !$0.isEmpty }
        let skipHidden = defaults.object(forKey: "settings.cleaning.skipHiddenFiles") as? Bool ?? true
        let treatPlaceholdersAsFiles = defaults.bool(forKey: Self.treatICloudPlaceholdersAsFilesKey)

        var enumerationOptions: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if skipHidden { enumerationOptions.insert(.skipsHiddenFiles) }

        func isExcluded(_ path: String) -> Bool {
            let normalized = normalizePath(path)
            return excludedFolders.contains { normalized == $0 || normalized.hasPrefix($0 + "/") }
        }

        let searchPaths = [
            "\(home)/Downloads",
            "\(home)/Documents",
            "\(home)/Desktop",
        ]
        let now = Date()

        for basePath in searchPaths {
            guard let enumerator = fileManager.enumerator(
                at: URL(fileURLWithPath: basePath),
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                options: enumerationOptions
            ) else { continue }

            for case let fileURL as URL in enumerator {
                if !excludedFolders.isEmpty, isExcluded(fileURL.path) {
                    enumerator.skipDescendants()
                    continue
                }
                report(fileURL.path)
                guard let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                      let isFile = resourceValues.isRegularFile, isFile,
                      let fileSize = resourceValues.fileSize
                else { continue }

                let size = Int64(fileSize)
                let modDate = resourceValues.contentModificationDate
                guard size > 0,
                      InstallerScan.isCandidate(extension: fileURL.pathExtension, modified: modDate, now: now),
                      includesFile(fileURL, treatICloudPlaceholdersAsFiles: treatPlaceholdersAsFiles)
                else { continue }

                items.append(CleanableItem(
                    name: fileURL.lastPathComponent,
                    path: fileURL.path,
                    size: size,
                    category: .installers,
                    isSelected: false,
                    lastModified: modDate,
                    movesToTrash: true
                ))
            }
        }

        items.sort { $0.size > $1.size }
        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .installers, items: items, totalSize: totalSize)
    }

    /// Measures ~/.Trash only: one row per top-level entry, none selected.
    ///
    /// These rows are for display. Nothing here is ever unlinked — the user
    /// empties the Trash in Finder, and CleaningEngine refuses `.trash` items
    /// outright. Reading ~/.Trash needs
    /// Full Disk Access; without it the listing fails and the category reads
    /// as empty, like any other unreadable location.
    private func scanTrash() -> CategoryResult {
        let trashURL = URL(fileURLWithPath: "\(home)/.Trash", isDirectory: true)
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
            .fileSizeKey, .contentModificationDateKey,
        ]
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: keys)
        } catch {
            Logger.shared.log("Cannot read Trash: \(error.localizedDescription)", level: .warning)
            return CategoryResult(category: .trash, items: [], totalSize: 0)
        }

        var items: [CleanableItem] = []
        for entry in entries where entry.lastPathComponent != ".DS_Store" {
            if Task.isCancelled { break }
            report(entry.path)
            let values = try? entry.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory == true && values?.isSymbolicLink != true
            let size = isDirectory
                ? directorySize(path: entry.path)
                : Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
            items.append(CleanableItem(
                name: entry.lastPathComponent,
                path: entry.path,
                size: size,
                category: .trash,
                isSelected: false,
                lastModified: values?.contentModificationDate
            ))
        }

        items.sort { $0.size > $1.size }
        let totalSize = items.reduce(Int64(0)) { $0.saturatedSum($1.size) }
        return CategoryResult(category: .trash, items: items, totalSize: totalSize)
    }

    private func scanPurgeableSpace() -> CategoryResult {
        var items: [CleanableItem] = []
        var totalSize: Int64 = 0

        // Detect APFS purgeable space via URLResourceValues (no admin needed)
        let diskInfo = getDiskInfo()
        if diskInfo.purgeableSpace > 0 {
            // Purgeable space is reclaimed via `diskutil apfs purgePurgeable /`
            // (see CleaningEngine.purgePurgeableSpace), it is NOT a file that
            // gets unlinked. Using "/" as the path made the UI render the root
            // directory as the deletion target and triggered a bogus
            // "couldn't remove /" error after cleaning. Use an empty path so
            // the row shows no misleading filesystem location and the reveal-
            // in-Finder action stays disabled for this entry. (See issue #112.)
            items.append(CleanableItem(
                name: "APFS Purgeable Space",
                path: "",
                size: diskInfo.purgeableSpace,
                category: .purgeableSpace,
                isSelected: true,
                lastModified: nil
            ))
            totalSize = diskInfo.purgeableSpace
        }

        // Local Time Machine snapshots are not listed here. APFS purgeable
        // space already counts them, so a snapshot row would either repeat
        // bytes the purge row claims or make the category total disagree with
        // the rows on screen. The Performance page lists snapshots with their
        // own delete action.
        return CategoryResult(category: .purgeableSpace, items: items, totalSize: totalSize)
    }

    private func scanXcodeJunk() -> CategoryResult {
        var items: [CleanableItem] = []

        let xcodePaths = [
            "\(home)/Library/Developer/Xcode/DerivedData",
            "\(home)/Library/Developer/Xcode/Archives",
            "\(home)/Library/Developer/CoreSimulator/Caches",
            "\(home)/Library/Caches/com.apple.dt.Xcode",
            // Per-OS symbol caches, regenerated on next device connect.
            // These alone are often tens of GB on active dev machines.
            "\(home)/Library/Developer/Xcode/iOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/watchOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/tvOS DeviceSupport",
            // Simulator clones spun up by xcodebuild test runs
            "\(home)/Library/Developer/XCTestDevices",
            // SwiftUI preview build products
            "\(home)/Library/Developer/Xcode/UserData/Previews",
            // Swift Package Manager download + build caches
            "\(home)/Library/Caches/org.swift.swiftpm",
            "\(home)/Library/org.swift.swiftpm",
        ]

        // Archives hold the shipped builds and the dSYMs needed to symbolicate
        // crash reports. They are the user's work and cannot be regenerated, so
        // the row is opt-in, says what is lost, and leaves through the Trash
        // instead of an unlink. That also keeps them out of an unattended
        // scheduled clean, which only touches pre-selected rows.
        let archivesPath = "\(home)/Library/Developer/Xcode/Archives"

        for path in xcodePaths {
            if fileManager.fileExists(atPath: path) {
                let size = directorySize(path: path)
                if size > 0 {
                    let isArchives = path == archivesPath
                    items.append(CleanableItem(
                        name: URL(fileURLWithPath: path).lastPathComponent,
                        path: path,
                        size: size,
                        category: .xcodeJunk,
                        isSelected: !isArchives,
                        lastModified: fileModDate(path: path),
                        note: isArchives
                            ? String(localized: "Shipped builds and dSYMs — not selected by default")
                            : nil,
                        movesToTrash: isArchives
                    ))
                }
            }
        }

        // XcodeBuildMCP DerivedData requires explicit user selection.
        // Scheduled cleanup also applies age and lifecycle-lock guards.
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        for discovered in XcodeBuildMCPDerivedDataSupport.discoverDerivedDataDirectories(
            homeDirectory: homeURL,
            fileManager: fileManager
        ) {
            if let item = makeCleanupItem(
                name: discovered.name,
                path: discovered.url.path,
                category: .xcodeJunk,
                isSelected: false
            ) {
                items.append(item)
            }
        }

        // Downloaded simulator runtimes (often multi-GB each). Listed via
        // `xcrun simctl runtime list -j` and deleted via
        // `xcrun simctl runtime delete <id>` — not a plain filesystem unlink,
        // so paths use the simctl-runtime: prefix (see CleaningEngine).
        // Runtime downloads are always opt-in because restoring one requires
        // downloading multiple gigabytes again.
        items.append(contentsOf: scanSimulatorRuntimes())

        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .xcodeJunk, items: items, totalSize: totalSize)
    }

    /// Enumerate installed simulator runtime disk images via simctl.
    /// When `xcrun` is missing (no Xcode / CLT), returns an empty list —
    /// Xcode Junk still surfaces DerivedData and the rest of the filesystem
    /// targets; runtime rows are simply omitted.
    private func scanSimulatorRuntimes() -> [CleanableItem] {
        guard SimulatorRuntimeSupport.isXcrunAvailable() else {
            Logger.shared.log(SimulatorRuntimeSupport.missingXcrunMessage, level: .info)
            return []
        }
        guard let runtimes = listSimulatorRuntimes() else { return [] }
        let items = SimulatorRuntimeSupport.makeCleanableItems(from: runtimes)
        for item in items {
            report(item.name)
        }
        return items
    }

    /// Parse `xcrun simctl runtime list -j` into per-image rows.
    private func listSimulatorRuntimes() -> [SimulatorRuntimeSupport.RuntimeInfo]? {
        let result = SimulatorRuntimeSupport.runXcrun(["simctl", "runtime", "list", "-j"])
        guard result.status == 0, !result.stdout.isEmpty else {
            if !result.stderr.isEmpty {
                Logger.shared.log("simctl runtime list failed: \(result.stderr)", level: .warning)
            }
            return nil
        }
        guard let runtimes = SimulatorRuntimeSupport.parseRuntimeListJSON(result.stdout) else {
            Logger.shared.log("simctl runtime list: could not parse JSON", level: .warning)
            return nil
        }
        return runtimes
    }

    private func scanBrewCache() async -> CategoryResult {
        var items: [CleanableItem] = []

        // Default Homebrew download cache
        var brewCachePaths = [
            "\(home)/Library/Caches/Homebrew",
        ]

        // Known-good Homebrew cache roots. Any path returned by `brew --cache`
        // that is NOT inside one of these is refused - prevents an attacker
        // setting HOMEBREW_CACHE=$HOME/Documents from steering our cleanup.
        let knownBrewRoots = [
            "\(home)/Library/Caches/Homebrew",
            "/opt/homebrew/Library/Caches",
            "/usr/local/Homebrew/Library/Caches",
            "/Library/Caches/Homebrew",
        ]

        // Detect custom HOMEBREW_CACHE via `brew --cache`. Strip HOMEBREW_*
        // from the child env so an attacker can't steer the output via
        // launchctl setenv, then validate the output against knownBrewRoots.
        let brewBinPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        var detectedCustomCache = false
        for brewBin in brewBinPaths {
            guard fileManager.fileExists(atPath: brewBin) else { continue }
            var sanitizedEnv = ProcessInfo.processInfo.environment
            for key in Array(sanitizedEnv.keys) where key.hasPrefix("HOMEBREW_") {
                sanitizedEnv.removeValue(forKey: key)
            }
            do {
                let result = try await BrewProcessRunner.run(
                    executableURL: URL(fileURLWithPath: brewBin),
                    arguments: ["--cache"],
                    timeout: 10,
                    environment: sanitizedEnv
                )
                if result.status == 0,
                   let output = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !output.isEmpty {
                    let normalized = normalizePath(output)
                    let isKnown = knownBrewRoots.contains { root in
                        normalized == root || normalized.hasPrefix(root + "/")
                    }
                    guard isKnown else {
                        Logger.shared.log("Refusing suspicious brew cache path: \(output)", level: .warning)
                        break
                    }
                    if !brewCachePaths.map(normalizePath).contains(normalized) {
                        brewCachePaths.append(output)
                    }
                    detectedCustomCache = true
                }
            } catch is CancellationError {
                return CategoryResult(category: .brewCache, items: items, totalSize: 0)
            } catch {
                Logger.shared.log("Failed to run \(brewBin) --cache: \(error.localizedDescription)", level: .warning)
            }
            break // Only need the first available brew binary
        }

        if !detectedCustomCache {
            Logger.shared.log("Homebrew not found at standard paths; scanning default cache location only", level: .info)
        }

        for path in brewCachePaths {
            if fileManager.fileExists(atPath: path) {
                let size = directorySize(path: path)
                if size > 0 {
                    items.append(CleanableItem(
                        name: URL(fileURLWithPath: path).lastPathComponent,
                        path: path,
                        size: size,
                        category: .brewCache,
                        isSelected: true,
                        lastModified: fileModDate(path: path)
                    ))
                }
            }
        }

        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .brewCache, items: items, totalSize: totalSize)
    }

    private func scanNodeCache() async -> CategoryResult {
        struct ManagerCache {
            let name: String
            let manager: NodeCacheManager
            let detectionCommand: (cli: String, args: [String])?
        }

        let managers: [ManagerCache] = [
            ManagerCache(
                name: String(localized: "npm cache"),
                manager: .npm,
                detectionCommand: (cli: "npm", args: ["config", "get", "cache"])
            ),
            ManagerCache(
                name: String(localized: "yarn classic cache"),
                manager: .yarn,
                detectionCommand: (cli: "yarn", args: ["cache", "dir"])
            ),
            // Yarn Berry / v2+ uses a per-project .yarn/cache. We don't try to
            // chase those — they're inside user projects and shouldn't be
            // touched by a system cleaner. The classic cache above remains the
            // global, safe-to-clean location.
            ManagerCache(
                name: String(localized: "pnpm content-addressable store"),
                manager: .pnpm,
                detectionCommand: (cli: "pnpm", args: ["store", "path"])
            ),
        ]

        var items: [CleanableItem] = []

        // Common $PATH locations on macOS where these CLIs land.
        let cliSearchPaths = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.volta/bin",
            "\(home)/.nvm/versions/node",
        ]

        for manager in managers {
            if Task.isCancelled { break }
            var paths = Self.approvedNodeCacheRoots(for: manager.manager, home: home)
                .compactMap {
                    Self.validatedNodeCachePath($0, manager: manager.manager, home: home)
                }

            if let cmd = manager.detectionCommand,
               let cliPath = locateExecutable(named: cmd.cli, searchPaths: cliSearchPaths),
               let detected = await runCommandReadingStdout(executable: cliPath, args: cmd.args) {
                if let validated = Self.validatedNodeCachePath(
                    detected,
                    manager: manager.manager,
                    home: home
                ) {
                    if !paths.contains(validated) {
                        paths.append(validated)
                    }
                } else if !Self.isParentOfApprovedNodeCacheRoot(
                    detected,
                    manager: manager.manager,
                    home: home
                ) {
                    // npm reports its default `~/.npm` root, which is now a
                    // parent of the `_cacache`/`_logs` rows rather than a
                    // cleanable root itself. That is expected, not hostile.
                    Logger.shared.log(
                        "Refusing untrusted \(manager.manager.rawValue) cache path",
                        level: .warning
                    )
                }
            }

            if Task.isCancelled { break }
            paths = Self.prunedNodeCachePaths(paths)

            for path in paths {
                guard fileManager.fileExists(atPath: path) else { continue }
                let size = directorySize(path: path)
                guard size > 0 else { continue }
                items.append(CleanableItem(
                    name: manager.name,
                    path: path,
                    size: size,
                    category: .nodeCache,
                    isSelected: Self.isPreselectedNodeCacheRoot(path, manager: manager.manager),
                    lastModified: fileModDate(path: path),
                    note: Self.nodeCacheRootNote(path, manager: manager.manager)
                ))
            }
        }

        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .nodeCache, items: items, totalSize: totalSize)
    }

    nonisolated static func approvedNodeCacheRoots(
        for manager: NodeCacheManager,
        home: String
    ) -> [String] {
        let normalizedHome = (home as NSString).standardizingPath
        switch manager {
        case .npm:
            // Never the whole ~/.npm: `_npx` holds installed npx tools and
            // `_prebuilds`/`_libvips` are reusable artifacts. Only npm's
            // tarball cache and its logs are regenerable junk.
            return [
                "\(normalizedHome)/.npm/_cacache",
                "\(normalizedHome)/.npm/_logs",
                "\(normalizedHome)/Library/Caches/npm",
            ]
        case .yarn:
            return [
                "\(normalizedHome)/Library/Caches/Yarn",
                "\(normalizedHome)/.cache/yarn",
            ]
        case .pnpm:
            return [
                "\(normalizedHome)/Library/pnpm/store",
                "\(normalizedHome)/.local/share/pnpm/store",
                "\(normalizedHome)/.pnpm-store",
                "\(normalizedHome)/.cache/pnpm",
            ]
        }
    }

    /// Whether a node cache root is safe to preselect. pnpm's global store
    /// holds packages that active projects still reference; the official safe
    /// reclaim path is `pnpm store prune`. Only pnpm's metadata cache
    /// (`~/.cache/pnpm`) is preselected.
    nonisolated static func isPreselectedNodeCacheRoot(
        _ path: String,
        manager: NodeCacheManager
    ) -> Bool {
        guard manager == .pnpm else { return true }
        return (path as NSString).standardizingPath.hasSuffix("/.cache/pnpm")
    }

    /// Why a node cache row starts unselected, or nil when it is preselected.
    nonisolated static func nodeCacheRootNote(
        _ path: String,
        manager: NodeCacheManager
    ) -> String? {
        guard !isPreselectedNodeCacheRoot(path, manager: manager) else { return nil }
        return String(localized: "Deleting the store forces every project to re-download packages. Run `pnpm store prune` to remove only unreferenced ones — not selected by default")
    }

    /// A detected cache path may be the parent of the approved roots: npm
    /// reports its default `~/.npm`, while only `_cacache` and `_logs` are
    /// cleanable. That is expected, not an untrusted path.
    nonisolated static func isParentOfApprovedNodeCacheRoot(
        _ candidate: String,
        manager: NodeCacheManager,
        home: String
    ) -> Bool {
        let standardized = (candidate.trimmingCharacters(in: .whitespacesAndNewlines) as NSString)
            .standardizingPath
        guard let defaultParent = Self.defaultNodeCacheParent(for: manager, home: home) else {
            return false
        }
        return standardized == (defaultParent as NSString).standardizingPath
    }

    /// The single parent directory a manager reports as its default cache
    /// root but that is not cleanable itself.
    nonisolated static func defaultNodeCacheParent(
        for manager: NodeCacheManager,
        home: String
    ) -> String? {
        switch manager {
        case .npm:
            return "\((home as NSString).standardizingPath)/.npm"
        case .yarn, .pnpm:
            return nil
        }
    }

    nonisolated static func validatedNodeCachePath(
        _ candidate: String,
        manager: NodeCacheManager,
        home: String
    ) -> String? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.hasPrefix("/"),
              !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }

        let standardized = (trimmed as NSString).standardizingPath
        let resolved = URL(fileURLWithPath: standardized, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        let approvedRoots = approvedNodeCacheRoots(for: manager, home: home)
            .map { ($0 as NSString).standardizingPath }

        guard approvedRoots.contains(where: { root in
            resolved == root || resolved.hasPrefix(root + "/")
        }) else { return nil }

        return resolved
    }

    nonisolated static func prunedNodeCachePaths(_ paths: [String]) -> [String] {
        var kept: [String] = []
        for path in paths.sorted(by: {
            if $0.count != $1.count { return $0.count < $1.count }
            return $0.localizedStandardCompare($1) == .orderedAscending
        }) {
            if kept.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                continue
            }
            kept.append(path)
        }
        return kept
    }

    // -- Process helpers (used by scanNodeCache) --

    private func locateExecutable(named name: String, searchPaths: [String]) -> String? {
        for dir in searchPaths {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
            // For nvm: ~/.nvm/versions/node/<version>/bin/<name>
            if dir.hasSuffix("/.nvm/versions/node"),
               let versions = try? fileManager.contentsOfDirectory(atPath: dir) {
                for v in versions {
                    let nested = (dir as NSString).appendingPathComponent("\(v)/bin/\(name)")
                    if fileManager.isExecutableFile(atPath: nested) {
                        return nested
                    }
                }
            }
        }
        return nil
    }

    private func runCommandReadingStdout(executable: String, args: [String]) async -> String? {
        do {
            let result = try await BrewProcessRunner.run(
                executableURL: URL(fileURLWithPath: executable),
                arguments: args,
                timeout: 10
            )
            guard result.status == 0 else { return nil }
            return String(data: result.stdout, encoding: .utf8)
        } catch is CancellationError {
            return nil
        } catch {
            Logger.shared.log("\(executable) \(args.joined(separator: " ")) failed: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    private func scanDockerCache() async -> CategoryResult {
        var items: [CleanableItem] = []

        // Docker Desktop on macOS keeps its VM disk + caches under
        // ~/Library/Containers/com.docker.docker/Data. The caches we
        // surface here are *recoverable* — they will be regenerated by
        // Docker on next pull/build, and `docker system prune` is the
        // CLI equivalent of cleaning them.
        let dockerDataDirs = [
            // Build cache (BuildKit), per-user
            "\(home)/Library/Containers/com.docker.docker/Data/cache",
            // Vmnetd / vpnkit log + telemetry caches
            "\(home)/Library/Containers/com.docker.docker/Data/log",
            "\(home)/Library/Containers/com.docker.docker/Data/tmp",
            // Group containers caches (Docker Desktop helper apps)
            "\(home)/Library/Group Containers/group.com.docker/Caches",
            // CLI plugin download cache
            "\(home)/.docker/cli-plugins/.cache",
            // Buildx / containerd inline cache
            "\(home)/.docker/buildx/cache",
            // OrbStack (Docker Desktop alternative) keeps its daemon logs and
            // caches outside ~/Library/Containers. The VM data disk itself
            // (~/.orbstack/data) is intentionally NOT listed — image/container
            // space inside the VM is only reclaimable via `docker system
            // prune`, surfaced as the virtual entry below.
            "\(home)/.orbstack/log",
            "\(home)/Library/Caches/dev.kdrag0n.MacVirt",
            "\(home)/Library/Logs/OrbStack",
        ]

        for path in dockerDataDirs {
            guard fileManager.fileExists(atPath: path) else { continue }
            let size = directorySize(path: path)
            guard size > 0 else { continue }
            items.append(CleanableItem(
                name: URL(fileURLWithPath: path).lastPathComponent,
                path: path,
                size: size,
                category: .dockerCache,
                isSelected: true,
                lastModified: fileModDate(path: path)
            ))
        }

        // If the `docker` CLI is available and the daemon answers, surface
        // reclaimable space reported by `docker system df` as a single
        // virtual entry. Cleaning it runs `docker system prune -f` (see
        // CleaningEngine.pruneDockerSystem) — stopped containers, dangling
        // images, unused networks, and build cache; running containers and
        // tagged images are untouched. The empty path mirrors the purgeable-
        // space convention: this is an action, not a file unlink, so the UI
        // must not offer reveal-in-Finder or attempt removeItem on it.
        // Works for both Docker Desktop and OrbStack (both ship a docker CLI
        // at these locations).
        let dockerBinPaths = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker"]
        for dockerBin in dockerBinPaths where fileManager.fileExists(atPath: dockerBin) {
            if Task.isCancelled { break }
            if let reclaimable = await reclaimableDockerSpace(dockerBin: dockerBin), reclaimable > 0 {
                items.append(CleanableItem(
                    name: String(localized: "Docker prune (stopped containers, dangling images, build cache)"),
                    path: "",
                    size: reclaimable,
                    category: .dockerCache,
                    isSelected: false,
                    lastModified: nil
                ))
            }
            break
        }

        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .dockerCache, items: items, totalSize: totalSize)
    }

    private func scanUniversalBinaries() -> CategoryResult {
        var items: [CleanableItem] = []

        // One item per app bundle. The item path is the BUNDLE path (not the
        // executable) so reveal-in-Finder works; CleaningEngine re-derives
        // the per-binary lipo work list from that path via BinaryThinner.
        // Every finding starts unselected: thinning replaces the app's
        // Developer ID signature with an ad-hoc one (auto-update and
        // keychain impact), so it is per-app opt-in, never part of a
        // default Clean All.
        let findings = UniversalBinaryScanner().scan()
        for finding in findings {
            report(finding.appPath)
            items.append(CleanableItem(
                name: "\(finding.appName) (\(finding.removableArchs.joined(separator: ", ")))",
                path: finding.appPath,
                size: finding.reclaimableBytes,
                category: .universalBinaries,
                isSelected: false,
                lastModified: fileModDate(path: finding.appPath)
            ))
        }

        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .universalBinaries, items: items, totalSize: totalSize)
    }

    private func scanLanguageFiles() -> CategoryResult {
        // One item per removable .lproj so the user can keep individual
        // languages. Every finding starts unselected: removal re-signs the
        // bundle ad-hoc (see BinaryThinner), so stripping localizations is
        // per-app opt-in, never part of a default Clean All.
        let scanner = LanguageFilesScanner()
        let findings = scanner.scan(applicationDirs: ["/Applications", "\(home)/Applications"])
        let items = scanner.flatten(findings).map { entry in
            report(entry.path)
            return CleanableItem(
                name: entry.name,
                path: entry.path,
                size: entry.size,
                category: .languageFiles,
                isSelected: false,
                lastModified: fileModDate(path: entry.path)
            )
        }

        let totalSize = items.reduce(0) { $0 + $1.size }
        return CategoryResult(category: .languageFiles, items: items, totalSize: totalSize)
    }

    /// Sum the reclaimable bytes reported by `docker system df --format json`.
    /// Returns nil when Docker isn't running or the command fails — callers
    /// should treat that as "no reclaimable info available", not as an error.
    private func reclaimableDockerSpace(dockerBin: String) async -> Int64? {
        let result: BrewProcessOutput
        do {
            result = try await BrewProcessRunner.run(
                executableURL: URL(fileURLWithPath: dockerBin),
                arguments: ["system", "df", "--format", "{{.Reclaimable}}"],
                timeout: 10
            )
        } catch is CancellationError {
            return nil
        } catch {
            Logger.shared.log("docker system df failed: \(error.localizedDescription)", level: .warning)
            return nil
        }
        guard result.status == 0,
              let output = String(data: result.stdout, encoding: .utf8)
        else { return nil }
        // Each line looks like e.g. "1.234GB (45%)" — parse the leading number.
        var total: Int64 = 0
        for line in output.split(separator: "\n") {
            let raw = line.split(separator: " ").first.map(String.init) ?? ""
            if let bytes = parseHumanBytes(raw) {
                total += bytes
            }
        }
        return total
    }

    /// Parse Docker's compact size format ("1.23GB", "456MB", "789kB") into bytes.
    private func parseHumanBytes(_ s: String) -> Int64? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let units: [(String, Double)] = [
            ("TB", 1_000_000_000_000),
            ("GB", 1_000_000_000),
            ("MB", 1_000_000),
            ("kB", 1_000),
            ("KB", 1_000),
            ("B", 1),
        ]
        for (suffix, multiplier) in units {
            if trimmed.hasSuffix(suffix) {
                let numberPart = String(trimmed.dropLast(suffix.count))
                if let value = Double(numberPart) {
                    return Int64(value * multiplier)
                }
            }
        }
        return nil
    }
    // MARK: - Helpers

    /// Settings key for counting iCloud Drive files that are not downloaded.
    /// Default false: such a placeholder occupies no local space, and deleting
    /// it removes the file from iCloud on every device.
    nonisolated static let treatICloudPlaceholdersAsFilesKey = "settings.cleaning.treatICloudPlaceholdersAsFiles"

    /// Whether a file found by the large-file or installer sweep is listed.
    /// Only a not-downloaded iCloud item is a placeholder; local files and
    /// downloaded iCloud copies always count.
    nonisolated static func includesFile(
        isUbiquitous: Bool?,
        downloadingStatus: URLUbiquitousItemDownloadingStatus?,
        treatICloudPlaceholdersAsFiles: Bool
    ) -> Bool {
        if treatICloudPlaceholdersAsFiles { return true }
        return !(isUbiquitous == true && downloadingStatus == .notDownloaded)
    }

    /// Asked only for files that already passed the size and age checks, so
    /// the iCloud lookup stays off the hot path of the folder walk.
    private func includesFile(_ url: URL, treatICloudPlaceholdersAsFiles: Bool) -> Bool {
        if treatICloudPlaceholdersAsFiles { return true }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        return Self.includesFile(
            isUbiquitous: values?.isUbiquitousItem,
            downloadingStatus: values?.ubiquitousItemDownloadingStatus,
            treatICloudPlaceholdersAsFiles: false
        )
    }

    private func scanDirectory(
        path: String,
        category: CleaningCategory,
        recursive: Bool,
        maxDepth: Int,
        isSelected: Bool = true,
        excluding excludedPaths: Set<String> = []
    ) -> [CleanableItem] {
        var items: [CleanableItem] = []

        guard fileManager.fileExists(atPath: path),
              fileManager.isReadableFile(atPath: path) else { return [] }

        do {
            let contents = try fileManager.contentsOfDirectory(atPath: path)
            for item in contents {
                if Task.isCancelled { break }
                let fullPath = (path as NSString).appendingPathComponent(item)
                report(fullPath)
                if excludedPaths.contains(normalizePath(fullPath)) {
                    continue
                }

                var isDir: ObjCBool = false
                guard fileManager.fileExists(atPath: fullPath, isDirectory: &isDir) else { continue }

                // Security: skip symlinks to prevent symlink-following attacks
                if let attrs = try? fileManager.attributesOfItem(atPath: fullPath),
                   let fileType = attrs[.type] as? FileAttributeType,
                   fileType == .typeSymbolicLink {
                    continue
                }

                // Skip SIP-protected/immutable entries — they fail even
                // admin rm and only produce "Couldn't clean everything"
                // alerts (e.g. /private/var/log/wifi.log).
                if FileProtection.isProtectedFromDeletion(path: fullPath) {
                    continue
                }

                if isDir.boolValue {
                    let size = directorySize(path: fullPath)
                    if size > 1024 { // Skip tiny entries
                        items.append(CleanableItem(
                            name: item,
                            path: fullPath,
                            size: size,
                            category: category,
                            isSelected: isSelected,
                            lastModified: fileModDate(path: fullPath)
                        ))
                    }
                } else {
                    if let attrs = try? fileManager.attributesOfItem(atPath: fullPath),
                       let size = attrs[.size] as? Int64, size > 1024 {
                        items.append(CleanableItem(
                            name: item,
                            path: fullPath,
                            size: size,
                            category: category,
                            isSelected: isSelected,
                            lastModified: attrs[.modificationDate] as? Date
                        ))
                    }
                }
            }
        } catch {
            Logger.shared.log("Cannot enumerate \(path): \(error.localizedDescription)", level: .warning)
        }

        return items
    }

    private func makeCleanupItem(
        name: String,
        path: String,
        category: CleaningCategory,
        isSelected: Bool = true,
        minimumSize: Int64 = 1024,
        companionPaths: [String] = [],
        note: String? = nil,
        movesToTrash: Bool = false
    ) -> CleanableItem? {
        report(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
              fileManager.isReadableFile(atPath: path) else { return nil }

        if isDirectory.boolValue {
            let size = directorySize(path: path)
            guard size > minimumSize else { return nil }
            return CleanableItem(
                name: name,
                path: path,
                size: size,
                category: category,
                isSelected: isSelected,
                lastModified: fileModDate(path: path),
                companionPaths: companionPaths,
                note: note,
                movesToTrash: movesToTrash
            )
        }

        guard let attrs = try? fileManager.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64,
              size > minimumSize else { return nil }

        return CleanableItem(
            name: name,
            path: path,
            size: size,
            category: category,
            isSelected: isSelected,
            lastModified: attrs[.modificationDate] as? Date,
            companionPaths: companionPaths,
            note: note,
            movesToTrash: movesToTrash
        )
    }

    private func deduplicatedItems(_ items: [CleanableItem]) -> [CleanableItem] {
        var seenPaths: Set<String> = []
        var uniqueItems: [CleanableItem] = []

        for item in items {
            let normalizedPath = normalizePath(item.path)
            if seenPaths.insert(normalizedPath).inserted {
                uniqueItems.append(item)
            }
        }

        return uniqueItems
    }

    private func normalizePath(_ path: String) -> String {
        (path as NSString).standardizingPath
    }

    private func directorySize(path: String) -> Int64 {
        var totalSize: Int64 = 0

        // errorHandler returns true so unreadable entries are skipped
        // instead of aborting the walk partway through the tree.
        //
        // Hidden entries are counted. This size is what the cleaner reports
        // as freed after removing the whole subtree — hidden files included —
        // so skipping them under-reported every directory item. The Settings
        // "Skip hidden files during scan" toggle only governs which files
        // scanLargeFiles surfaces, where each row is a single undeletable-by-
        // subtree file.
        guard let enumerator = fileManager.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        // No entry cap. A 10k cap was here previously and made huge trees
        // like Xcode DerivedData (millions of files) report a fraction of
        // their real size. report() is throttled, so display stays cheap.
        // A DerivedData/DeviceSupport walk can hold this loop for minutes,
        // so honor task cancellation to let an aborted scan stop promptly.
        for case let fileURL as URL in enumerator {
            if Task.isCancelled { break }
            report(fileURL.path)
            guard let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]),
                  let isFile = values.isRegularFile, isFile else { continue }
            // Allocated size counts actual on-disk blocks (accurate for
            // sparse/cloned files); fall back to logical size when the
            // volume doesn't report it.
            if let size = values.totalFileAllocatedSize ?? values.fileSize {
                totalSize += Int64(size)
            }
        }

        return totalSize
    }

    private func fileModDate(path: String) -> Date? {
        try? fileManager.attributesOfItem(atPath: path)[.modificationDate] as? Date
    }

    private func fileSize(path: String) -> Int64? {
        guard let size = try? fileManager.attributesOfItem(atPath: path)[.size] as? Int64 else { return nil }
        return size
    }

}
