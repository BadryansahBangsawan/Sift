//
//  Locations.swift
//  Sift
//
//  Defines all macOS filesystem locations where applications leave files.
//  Used by the heuristic scan engine to discover app-related artifacts.
//

import Foundation

let home = FileManager.default.homeDirectoryForCurrentUser.path

class Locations: ObservableObject {

    struct SearchCategory {
        let name: String
        var paths: [String]
    }

    // Standard macOS Library subdirectories.
    // Used to determine if depth=2 matches should add the parent directory (vendor folders)
    // or the matched item itself (standard system folders).
    static let standardLibrarySubdirectories: Set<String> = [
        "Application Scripts", "Application Support", "Caches",
        "Containers", "Group Containers", "HTTPStorages",
        "Internet Plug-Ins", "LaunchAgents", "LaunchDaemons",
        "Logs", "Preferences", "PreferencePanes",
        "PrivilegedHelperTools", "Saved Application State",
        "Services", "WebKit", "Extensions", "Frameworks"
    ]

    let cacheDir: String
    let tempDir: String
    var appSearch: SearchCategory
    var reverseSearch: SearchCategory

    init(homeDirectory: String = home) {
        let (cacheDir, tempDir) = Locations.darwinCT()
        self.cacheDir = cacheDir
        self.tempDir = tempDir

        self.appSearch = SearchCategory(name: "Apps", paths: [
            // User home - bare "\(homeDirectory)" is intentionally NOT scanned.
            // Scanning bare $HOME matches top-level dotfiles like .claude,
            // .ssh, .aws, .kube by normalized app-name ("claude" matching
            // ".claude") and invites data loss when uninstalling unrelated
            // webapps. ~/Documents, ~/Desktop and ~/.config are excluded too:
            // they hold user content (a folder named "Zoom" is meeting
            // recordings), and ~/.config is on the protected home-dotpath
            // list, so offering it here would only promise a removal that is
            // always refused.
            "\(homeDirectory)/Applications",
            // User Library
            "\(homeDirectory)/Library",
            "\(homeDirectory)/Library/Application Scripts",
            "\(homeDirectory)/Library/Application Support",
            "\(homeDirectory)/Library/Application Support/CrashReporter",
            "\(homeDirectory)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments",
            "\(homeDirectory)/Library/Containers",
            "\(homeDirectory)/Library/Caches",
            "\(homeDirectory)/Library/Caches/com.apple.helpd/Generated",
            "\(homeDirectory)/Library/Caches/com.crashlytics",
            "\(homeDirectory)/Library/Caches/com.google.SoftwareUpdate",
            "\(homeDirectory)/Library/Caches/com.google.Keystone",
            "\(homeDirectory)/Library/Caches/org.sparkle-project.Sparkle",
            "\(homeDirectory)/Library/Caches/com.segment.analytics",
            "\(homeDirectory)/Library/Caches/SentryCrash",
            "\(homeDirectory)/Library/Caches/Rollbar",
            "\(homeDirectory)/Library/Caches/Amplitude",
            "\(homeDirectory)/Library/Caches/Realm",
            "\(homeDirectory)/Library/Caches/Parse",
            "\(homeDirectory)/Library/Group Containers",
            "\(homeDirectory)/Library/HTTPStorages",
            "\(homeDirectory)/Library/Internet Plug-Ins",
            "\(homeDirectory)/Library/LaunchAgents",
            "\(homeDirectory)/Library/Logs",
            "\(homeDirectory)/Library/Logs/DiagnosticReports",
            "\(homeDirectory)/Library/Preferences",
            "\(homeDirectory)/Library/PreferencePanes",
            "\(homeDirectory)/Library/Preferences/ByHost",
            "\(homeDirectory)/Library/Saved Application State",
            "\(homeDirectory)/Library/Services",
            "\(homeDirectory)/Library/WebKit",
            // System-wide
            "/Applications",
            "/Users/Shared",
            "/Users/Shared/Library/Application Support",
            "/Library",
            "/Library/Application Support",
            "/Library/Application Support/CrashReporter",
            "/Library/Caches",
            "/Library/Extensions",
            "/Library/Internet Plug-Ins",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/Logs",
            "/Library/Logs/DiagnosticReports",
            "/Library/Preferences",
            "/Library/PrivilegedHelperTools",
            "/private/var/db/receipts",
            "/private/tmp",
            "/usr/local/bin",
            "/usr/local/etc",
            "/usr/local/opt",
            "/usr/local/sbin",
            "/usr/local/share",
            "/usr/local/var",
            cacheDir,
            tempDir
        ])

        // Dynamically append Application Support subfolders for deeper search
        let subfolders = Locations.listAppSupportDirectories(homeDirectory: homeDirectory)
        for folder in subfolders {
            self.appSearch.paths.append("\(homeDirectory)/Library/Application Support/\(folder)")
        }

        self.reverseSearch = SearchCategory(name: "Reverse", paths: [
            "\(homeDirectory)/Library/Application Scripts",
            "\(homeDirectory)/Library/Application Support",
            "\(homeDirectory)/Library/Application Support/Caches",
            "\(homeDirectory)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments",
            "\(homeDirectory)/Library/Containers",
            "\(homeDirectory)/Library/Caches",
            "\(homeDirectory)/Library/HTTPStorages",
            "\(homeDirectory)/Library/Internet Plug-Ins",
            "\(homeDirectory)/Library/LaunchAgents",
            "\(homeDirectory)/Library/Logs",
            "\(homeDirectory)/Library/Preferences",
            "\(homeDirectory)/Library/PreferencePanes",
            "\(homeDirectory)/Library/Preferences/ByHost",
            "\(homeDirectory)/Library/Saved Application State",
            "\(homeDirectory)/Library/WebKit",
            "/Users/Shared/Library/Application Support",
            "/Library/Application Support",
            "/Library/Application Support/CrashReporter",
            "/Library/Internet Plug-Ins",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/PrivilegedHelperTools",
        ])
    }

    static func darwinCT() -> (String, String) {
        var cacheDir = ""
        var tempDir = ""
        if let cfCacheDir = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true).first {
            cacheDir = cfCacheDir
        }
        if let cfTempDir = ProcessInfo.processInfo.environment["TMPDIR"] {
            tempDir = cfTempDir
        }
        return (cacheDir, tempDir)
    }

    static func listAppSupportDirectories(homeDirectory: String = home) -> [String] {
        let appSupportPath = "\(homeDirectory)/Library/Application Support"
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: appSupportPath) else {
            return []
        }
        return contents.filter { item in
            var isDir: ObjCBool = false
            let fullPath = (appSupportPath as NSString).appendingPathComponent(item)
            return FileManager.default.fileExists(atPath: fullPath, isDirectory: &isDir) && isDir.boolValue
        }
    }
}
