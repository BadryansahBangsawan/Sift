//
//  AppPathFinder.swift
//  Sift
//
//  Heuristic file discovery engine that locates all filesystem artifacts
//  belonging to a given macOS application. Uses multi-level matching
//  against bundle identifiers, app names, entitlements, and team IDs
//  with configurable sensitivity.
//

import Foundation
import AppKit

class AppPathFinder {

    // MARK: - Types

    struct AppInfo {
        let appName: String
        let bundleIdentifier: String
        let path: URL
        let entitlements: [String]?
        let teamIdentifier: String?
    }

    enum Sensitivity {
        case strict    // Exact bundle ID + exact name match only
        case enhanced  // + partial matching, bundle components, stripped version
        case deep      // + company name, entitlements, team ID
    }

    // MARK: - Properties

    private let appInfo: AppInfo
    private let locations: Locations
    private let sensitivity: Sensitivity
    /// The user home the Library-root heuristic compares against. Injectable so
    /// tests can use a fixture home without touching the real one.
    private let homeDirectory: URL
    private var collectionSet: Set<URL> = []
    private let collectionQueue = DispatchQueue(label: "com.sift.pathfinder.collection")

    // Pre-computed cached identifiers (computed once in init, used in hot loop)
    private let normalizedBundleID: String
    private let bundleLastTwo: String
    private let normalizedAppName: String
    private let appNameLettersOnly: String
    private let pathComponentName: String
    private let companyName: String?
    private let baseBundleID: String?
    private let strippedAppName: String?
    private let normalizedEntitlements: [String]
    private let normalizedTeamID: String?

    /// On-disk product prefix used by JetBrains IDEs for their per-product
    /// folders (`IntelliJIdea2025.2`, `IdeaIC2025.2`, `Rider2024.3`, ...).
    /// The bundle id is the only reliable source: the app name often differs
    /// (`IntelliJ IDEA CE` -> `IdeaIC`, `JetBrains Rider` -> `Rider`).
    private static let jetBrainsProductPrefixes: [String: String] = [
        "com.jetbrains.intellij": "IntelliJIdea",
        "com.jetbrains.intellij.ce": "IdeaIC",
        "com.jetbrains.pycharm": "PyCharm",
        "com.jetbrains.pycharm.ce": "PyCharmCE",
        "com.jetbrains.webstorm": "WebStorm",
        "com.jetbrains.goland": "GoLand",
        "com.jetbrains.clion": "CLion",
        "com.jetbrains.rider": "Rider",
        "com.jetbrains.phpstorm": "PhpStorm",
        "com.jetbrains.rubymine": "RubyMine",
        "com.jetbrains.datagrip": "DataGrip",
        "com.jetbrains.dataspell": "DataSpell",
        "com.jetbrains.rustrover": "RustRover",
        "com.jetbrains.appcode": "AppCode",
        "com.jetbrains.fleet": "Fleet"
    ]
    private let jetBrainsProductPrefix: String?

    // MARK: - Initialization

    init(
        appInfo: AppInfo,
        locations: Locations,
        sensitivity: Sensitivity = .enhanced,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.appInfo = appInfo
        self.locations = locations
        self.sensitivity = sensitivity
        self.homeDirectory = homeDirectory

        self.normalizedBundleID = appInfo.bundleIdentifier.normalizedForMatching()
        self.bundleLastTwo = appInfo.bundleIdentifier.bundleLastTwoComponents
        self.jetBrainsProductPrefix = AppPathFinder.jetBrainsProductPrefixes[
            appInfo.bundleIdentifier.lowercased()
        ]?.lowercased()
        self.normalizedAppName = appInfo.appName.normalizedForMatching()
        self.appNameLettersOnly = appInfo.appName.lettersOnly
        self.pathComponentName = appInfo.path.lastPathComponent
            .replacingOccurrences(of: ".app", with: "")
            .normalizedForMatching()
        self.companyName = appInfo.bundleIdentifier.bundleCompanyName
        self.baseBundleID = appInfo.bundleIdentifier.baseBundleIdentifier?.normalizedForMatching()

        let stripped = appInfo.appName.strippingTrailingVersion().normalizedForMatching()
        self.strippedAppName = (stripped != normalizedAppName && !stripped.isEmpty) ? stripped : nil

        self.normalizedEntitlements = appInfo.entitlements?.compactMap { e in
            let n = e.normalizedForMatching()
            return n.isEmpty ? nil : n
        } ?? []

        self.normalizedTeamID = appInfo.teamIdentifier?.normalizedForMatching()
    }

    // MARK: - Public API

    /// Find all files related to this app with parallel location processing.
    func findPathsAsync(completion: @escaping (Set<URL>) -> Void) {
        collectionSet.insert(appInfo.path)

        let group = DispatchGroup()
        for location in locations.appSearch.paths {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let isLibRoot = self.isLibraryDirectory(location)
                let maxDepth = isLibRoot ? 2 : 1
                self.processLocation(location, currentDepth: 0, maxDepth: maxDepth, isLibraryRootSearch: isLibRoot)
                group.leave()
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            let containers = self.discoverContainers()
            self.collectionQueue.sync {
                self.collectionSet.formUnion(containers)
            }
            self.applyConditions()
            let result = self.filterSubpaths(self.collectionSet)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    // MARK: - Location Processing

    private func processLocation(_ location: String, currentDepth: Int, maxDepth: Int, isLibraryRootSearch: Bool) {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: location) else {
            return
        }

        var localResults: [URL] = []
        var subdirs: [URL] = []

        for item in contents {
            let itemURL = URL(fileURLWithPath: location).appendingPathComponent(item)
            let normalizedName: String

            if itemURL.hasDirectoryPath || itemURL.pathExtension.isEmpty {
                normalizedName = item.normalizedForMatching()
            } else {
                normalizedName = (item as NSString).deletingPathExtension.normalizedForMatching()
            }

            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: itemURL.path, isDirectory: &isDir) else { continue }

            // A symlink is listed as the link itself when its name matches, but
            // never descended into: the entries behind it belong to another
            // directory and must not be auto-selected for this app.
            let isSymlink = (try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true

            if shouldSkipItem(normalizedName, at: itemURL) { continue }

            if matchesApp(normalizedName: normalizedName, itemURL: itemURL) {
                // Add the matched item itself. Do not promote a depth-2 match to
                // its parent: that parent is often a vendor folder shared by
                // other installed apps from the same vendor, so removing it
                // would take another app's data with it.
                let itemToAdd = itemURL

                localResults.append(itemToAdd)
            }

            // Recurse into real subdirectories up to maxDepth
            if isDir.boolValue && !isSymlink && currentDepth < maxDepth {
                if isLibraryRootSearch && currentDepth == 0 {
                    if !skipDeepSearch.contains(itemURL.lastPathComponent) {
                        subdirs.append(itemURL)
                    }
                } else {
                    subdirs.append(itemURL)
                }
            }
        }

        collectionQueue.sync {
            collectionSet.formUnion(localResults)
        }

        for subdir in subdirs {
            processLocation(subdir.path, currentDepth: currentDepth + 1, maxDepth: maxDepth, isLibraryRootSearch: isLibraryRootSearch)
        }
    }

    // MARK: - Matching Engine

    // Minimum token length required for a name-based match to pass. Prevents
    // a malicious app named "s-s-h" (normalized "ssh", 3 chars) from
    // short-name-bombing home dotfiles like ~/.ssh into the uninstall list.
    private static let minMatchTokenLength = 5

    /// Anchored check for whether the app's bundle identifier belongs to the
    /// family identified by `conditionBundleID`. Both sides are normalized
    /// (dots removed), so the raw identifier's dot components are compared as
    /// contiguous runs: `jetbrains` matches `com.jetbrains.intellij` but not
    /// `com.evil.jetbrainsapp`.
    private func bundleIDMatchesCondition(_ conditionBundleID: String) -> Bool {
        guard !conditionBundleID.isEmpty else { return false }
        if normalizedBundleID == conditionBundleID { return true }

        let components = appInfo.bundleIdentifier
            .split(separator: ".")
            .map { String($0).normalizedForMatching() }
        guard components.count > 1 else { return false }

        for start in components.indices {
            var joined = ""
            for index in start..<components.count {
                joined += components[index]
                if joined == conditionBundleID { return true }
                if joined.count > conditionBundleID.count { break }
            }
        }
        return false
    }

    /// Multi-level heuristic matcher. Returns true if the normalized filename
    /// belongs to the target app at the current sensitivity level.
    private func matchesApp(normalizedName: String, itemURL: URL) -> Bool {
        // JetBrains products share three roots. Only this IDE's own product
        // folder (a direct child whose name starts with the product prefix and
        // a version) belongs to it; the shared root and its shared caches
        // (jcef*) never do, in any sensitivity.
        if let scoped = jetBrainsScopeMatch(itemURL) { return scoped }

        // Per-app condition overrides take priority. An exact bundle-id rule
        // wins over family rules: Chrome for Testing must not inherit Chrome's
        // exclusions just because its identifier ends with Chrome's.
        let matching = appConditions.filter { bundleIDMatchesCondition($0.bundleID) }
        let exact = matching.filter { $0.bundleID == normalizedBundleID }
        for condition in exact.isEmpty ? matching : exact {
            if condition.excludeTerms.contains(where: { normalizedName.contains($0) }) {
                return false
            }
            if condition.includeTerms.contains(where: { normalizedName.contains($0) }) {
                return true
            }
        }

        // Entitlement-based matching
        for entitlement in normalizedEntitlements {
            let match = sensitivity == .strict
                ? normalizedName == entitlement
                : normalizedName.contains(entitlement)
            if match { return true }
        }

        // Level 1: Full bundle identifier
        let fullBundleMatch = normalizedName.contains(normalizedBundleID)

        // Level 2: App name
        let isStrict = sensitivity == .strict
        let minLen = AppPathFinder.minMatchTokenLength
        let appNameMatch = normalizedAppName.count >= minLen && (isStrict
            ? normalizedName == normalizedAppName
            : normalizedName.contains(normalizedAppName))

        // Level 3: Path component name (the .app directory name without extension)
        let pathMatch = pathComponentName.count >= minLen && (isStrict
            ? normalizedName == pathComponentName
            : normalizedName.contains(pathComponentName))

        // Level 4: Letters-only app name
        let lettersMatch = appNameLettersOnly.count >= minLen && (isStrict
            ? normalizedName == appNameLettersOnly
            : normalizedName.contains(appNameLettersOnly))

        if (normalizedBundleID.count >= 5 && fullBundleMatch) || appNameMatch || pathMatch || lettersMatch {
            return true
        }

        // Enhanced mode: additional partial matching strategies
        if sensitivity != .strict {
            // Level 5: Last two bundle ID components
            if bundleLastTwo.count >= minLen, normalizedName.contains(bundleLastTwo) { return true }

            // Level 6: Base bundle ID (strips .helper/.agent/.daemon suffixes)
            if let base = baseBundleID, base.count >= minLen, normalizedName.contains(base) { return true }

            // Level 7: Version-stripped app name
            if let stripped = strippedAppName, stripped.count >= minLen, normalizedName.contains(stripped) { return true }
        }

        // Deep mode: broadest matching heuristics
        if sensitivity == .deep {
            // Level 8: Company name extracted from bundle ID
            if let company = companyName, company.count >= minLen, normalizedName.contains(company) { return true }

            // Level 9: Team identifier from code signature
            if let teamID = normalizedTeamID, teamID.count >= minLen, normalizedName.contains(teamID) { return true }
        }

        return false
    }

    /// Returns nil when `itemURL` is not inside a shared JetBrains root, so
    /// every other path keeps the normal matching rules.
    private func jetBrainsScopeMatch(_ itemURL: URL) -> Bool? {
        guard let prefix = jetBrainsProductPrefix else { return nil }
        let itemPath = itemURL.standardizedFileURL.path

        for condition in appConditions where bundleIDMatchesCondition(condition.bundleID) {
            guard let subtrees = condition.sharedContainerSubtrees else { continue }
            for subtree in subtrees {
                let root = homeDirectory
                    .appendingPathComponent(subtree)
                    .standardizedFileURL
                    .path
                guard itemPath == root || itemPath.hasPrefix(root + "/") else { continue }
                guard itemPath != root else { return false }

                let relative = String(itemPath.dropFirst(root.count + 1))
                let components = relative.split(separator: "/")
                guard components.count == 1 else { return false }

                let name = components[0].lowercased()
                guard name.hasPrefix(prefix) else { return false }
                let remainder = name.dropFirst(prefix.count)
                return remainder.first.map { $0.isNumber } ?? false
            }
        }
        return nil
    }

    // MARK: - Skip Logic

    private func shouldSkipItem(_ normalizedName: String, at url: URL) -> Bool {
        if collectionQueue.sync(execute: { collectionSet.contains(url) }) { return true }

        for skip in skipConditions {
            for path in skip.skipPaths {
                if url.path.hasPrefix(path) { return true }
            }
            if skip.skipPrefixes.contains(where: { normalizedName.hasPrefix($0) }) {
                if !skip.allowPrefixes.contains(where: { normalizedName.hasPrefix($0) }) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Container Discovery

    /// Discovers sandboxed app containers that belong to this app by checking
    /// both UUID-named containers (via metadata plist) and name-matched containers.
    private func discoverContainers() -> [URL] {
        var containers: [URL] = []

        let containersPath = homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Containers", isDirectory: true)

        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: containersPath, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return containers }

        for dir in dirs {
            let dirName = dir.lastPathComponent

            // UUID-named containers: read the metadata plist for the owning bundle ID
            if dirName.count == 36 && dirName.contains("-") {
                let metaPlist = dir.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
                if let meta = NSDictionary(contentsOf: metaPlist),
                   let bundleID = meta["MCMMetadataIdentifier"] as? String,
                   bundleID == appInfo.bundleIdentifier {
                    containers.append(dir)
                }
            }

            // Named containers matching the bundle ID directly. Require the
            // bundle ID itself to be at least 5 chars to avoid picking up a
            // container owned by an app with a degenerate bundle identifier.
            if normalizedBundleID.count >= 5,
               dirName.normalizedForMatching() == normalizedBundleID {
                containers.append(dir)
            }
        }

        return containers
    }

    // MARK: - Condition Application

    /// Applies per-app force-include and force-exclude path overrides after
    /// the main scan has completed.
    private func applyConditions() {
        for condition in appConditions {
            guard bundleIDMatchesCondition(condition.bundleID) else { continue }
            if let subtrees = condition.sharedContainerSubtrees {
                for subtree in subtrees {
                    let root = homeDirectory.appendingPathComponent(subtree)
                    let children = (try? FileManager.default.contentsOfDirectory(
                        at: root,
                        includingPropertiesForKeys: nil,
                        options: []
                    )) ?? []
                    for child in children {
                        let name = child.lastPathComponent.normalizedForMatching()
                        if matchesApp(normalizedName: name, itemURL: child) {
                            collectionSet.insert(child)
                        }
                    }
                }
            }
            if let paths = condition.forceIncludePaths {
                for path in paths {
                    if FileManager.default.fileExists(atPath: path.path) {
                        collectionSet.insert(path)
                    }
                }
            }
            if let paths = condition.forceExcludePaths {
                for path in paths {
                    collectionSet.remove(path)
                }
            }
        }
    }

    // MARK: - Helpers

    private func isLibraryDirectory(_ location: String) -> Bool {
        location == "\(homeDirectory.path)/Library" || location == "/Library"
    }

    /// Removes child paths when a parent is already in the set, and discards
    /// results that consist solely of a Trash item.
    private func filterSubpaths(_ urls: Set<URL>) -> Set<URL> {
        let sorted = urls.map { $0.standardizedFileURL }.sorted { $0.path < $1.path }
        var filtered: [URL] = []

        for url in sorted {
            // Remove any existing entries that are children of this URL
            filtered.removeAll { $0.path.hasPrefix(url.path + "/") }

            // Only add if this URL is not a child of an existing entry
            if !filtered.contains(where: { url.path.hasPrefix($0.path + "/") }) {
                filtered.append(url)
            }
        }

        // A single result pointing into the Trash is not meaningful
        if filtered.count == 1, let first = filtered.first, first.path.contains(".Trash") {
            return []
        }

        return Set(filtered)
    }
}
