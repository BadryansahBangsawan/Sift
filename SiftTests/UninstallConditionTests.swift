import XCTest
@testable import Sift

/// Per-app conditions must not widen an uninstall to the vendor's other
/// products, and must never offer a shared vendor root.
final class UninstallConditionTests: XCTestCase {

    func testChromeDoesNotPullInOtherGoogleProducts() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/Google Chrome.app",
            "Library/Application Support/Google/Chrome/Default",
            "Library/Application Support/Google/DriveFS",
            "Library/Application Support/Google/GoogleUpdater",
            "Library/Google/GoogleSoftwareUpdate",
            "Library/Application Support/Google/Chrome for Testing",
        ])
        try fixture.makeFile("Library/Preferences/com.google.Keystone.plist")
        let found = fixture.scan(app: fixture.app(named: "Google Chrome", bundleID: "com.google.chrome"))
        let paths = found.map(\.path)

        XCTAssertTrue(paths.contains {
            $0.hasPrefix(fixture.home.appendingPathComponent("Library/Application Support/Google/Chrome").path)
        }, "Chrome's own profile is still discovered")
        XCTAssertFalse(paths.contains {
            $0.hasSuffix("Application Support/Google/DriveFS")
        }, "Google Drive is not part of Chrome")
        XCTAssertFalse(paths.contains {
            $0.hasSuffix("Application Support/Google/GoogleUpdater")
        }, "The shared updater is not part of Chrome")
        XCTAssertFalse(paths.contains {
            $0.hasSuffix("Library/Google/GoogleSoftwareUpdate")
        }, "Keystone leftovers are not part of Chrome")
        XCTAssertFalse(paths.contains {
            $0.hasSuffix("Preferences/com.google.Keystone.plist")
        }, "Keystone prefs are not part of Chrome")
        XCTAssertFalse(paths.contains {
            $0.hasSuffix("Application Support/Google/Chrome for Testing")
        }, "Chrome for Testing is a separate install")
    }

    func testChromeForTestingKeepsItsOwnData() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/Google Chrome for Testing.app",
            "Library/Application Support/Google/Chrome for Testing/Default",
            "Library/Application Support/Google/Chrome/Default",
        ])
        try fixture.makeFile("Library/Preferences/com.google.Chrome.plist")
        let app = fixture.app(named: "Google Chrome for Testing", bundleID: "com.google.chrome.for.testing")
        let paths = fixture.scan(app: app).map(\.path)
        XCTAssertTrue(paths.contains { $0.hasSuffix("Application Support/Google/Chrome for Testing") })
        XCTAssertFalse(paths.contains {
            $0.hasSuffix("Application Support/Google/Chrome")
        }, "Stable Chrome's profile is a separate install")
        XCTAssertFalse(paths.contains {
            $0.hasSuffix("Preferences/com.google.Chrome.plist")
        }, "Stable Chrome's preferences are a separate install")
    }

    func testBraveDoesNotOfferTheSharedVendorFolder() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/Brave Browser.app",
            "Library/Application Support/BraveSoftware/Brave-Browser",
            "Library/Caches/BraveSoftware/Brave-Browser",
        ])
        let paths = fixture.scan(app: fixture.app(named: "Brave Browser", bundleID: "com.brave.browser")).map(\.path)

        XCTAssertTrue(paths.contains { $0.hasSuffix("Application Support/BraveSoftware/Brave-Browser") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Caches/BraveSoftware/Brave-Browser") })
        XCTAssertFalse(paths.contains {
            $0 == fixture.home.appendingPathComponent("Library/Application Support/BraveSoftware").path
        }, "The vendor folder is shared and must never be a row")
    }

    func testZoomComponentsStillMatch() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/zoom.us.app",
            "Library/Application Support/ZoomUpdater/data",
            "Library/Preferences/ZoomChat.plist",
            "Library/Logs/zoom.us",
            "Library/Application Support/ZoomWallpaper",
            "Library/Caches/ZoomLy",
        ])
        try fixture.makeFile("Library/Preferences/com.zoomly.app.plist")
        let paths = fixture.scan(app: fixture.app(named: "zoom.us", bundleID: "us.zoom.xos")).map(\.path)

        XCTAssertTrue(paths.contains { $0.hasSuffix("Application Support/ZoomUpdater") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Preferences/ZoomChat.plist") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Logs/zoom.us") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("Application Support/ZoomWallpaper") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("Caches/ZoomLy") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("Preferences/com.zoomly.app.plist") })
    }

    func testUninstallingIntelliJDoesNotOfferOtherJetBrainsIDEs() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/IntelliJ IDEA.app",
            "Library/Application Support/JetBrains/IntelliJIdea2025.2",
            "Library/Application Support/JetBrains/PyCharm2025.1",
            "Library/Caches/JetBrains/IntelliJIdea2025.2",
            "Library/Caches/JetBrains/PyCharm2025.1",
            "Library/Logs/JetBrains/IntelliJIdea2025.2",
            "Library/Logs/JetBrains/PyCharm2025.1",
        ])
        let app = fixture.app(named: "IntelliJ IDEA", bundleID: "com.jetbrains.intellij")
        let paths = fixture.scan(app: app).map(\.path)

        XCTAssertTrue(paths.contains { $0.hasSuffix("Application Support/JetBrains/IntelliJIdea2025.2") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Caches/JetBrains/IntelliJIdea2025.2") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Logs/JetBrains/IntelliJIdea2025.2") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("PyCharm2025.1") })
        for sharedRoot in ["Library/Application Support/JetBrains", "Library/Caches/JetBrains", "Library/Logs/JetBrains"] {
            XCTAssertFalse(
                paths.contains(fixture.home.appendingPathComponent(sharedRoot).path),
                "\(sharedRoot) is shared by every JetBrains IDE"
            )
        }
    }


    func testJetBrainsConditionScopesInsteadOfForceIncluding() {
        let condition = appConditions.first {
            $0.bundleID == "jetbrains".normalizedForMatching()
        }
        XCTAssertNotNil(condition)
        XCTAssertTrue(
            condition?.forceIncludePaths?.isEmpty ?? true,
            "Force-including the shared JetBrains roots deletes every other IDE"
        )
        XCTAssertEqual(condition?.sharedContainerSubtrees, [
            "Library/Application Support/JetBrains",
            "Library/Caches/JetBrains",
            "Library/Logs/JetBrains",
        ])
    }

    func testIntelliJCEUsesTheIdeaICProductPrefix() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/IntelliJ IDEA CE.app",
            "Library/Application Support/JetBrains/IdeaIC2025.2",
            "Library/Caches/JetBrains/IdeaIC2025.2",
            "Library/Logs/JetBrains/IdeaIC2025.2",
            "Library/Application Support/JetBrains/IntelliJIdea2025.2",
            "Library/Application Support/JetBrains/jcef_cache",
        ])
        let app = fixture.app(named: "IntelliJ IDEA CE", bundleID: "com.jetbrains.intellij.ce")
        let paths = fixture.scan(app: app).map(\.path)

        XCTAssertTrue(paths.contains { $0.hasSuffix("Application Support/JetBrains/IdeaIC2025.2") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Caches/JetBrains/IdeaIC2025.2") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Logs/JetBrains/IdeaIC2025.2") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("IntelliJIdea2025.2") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("jcef_cache") })
    }

    func testRiderUsesTheRiderProductPrefix() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/JetBrains Rider.app",
            "Library/Application Support/JetBrains/Rider2024.3",
            "Library/Application Support/JetBrains/GoLand2024.3",
            "Library/Application Support/JetBrains/jcef_cache",
        ])
        let app = fixture.app(named: "JetBrains Rider", bundleID: "com.jetbrains.rider")
        let paths = fixture.scan(app: app).map(\.path)

        XCTAssertTrue(paths.contains { $0.hasSuffix("Application Support/JetBrains/Rider2024.3") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("GoLand2024.3") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("jcef_cache") })
    }

    func testJetBrainsSharedRootIsNeverOfferedInDeepSensitivity() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Applications/JetBrains Rider.app",
            "Library/Application Support/JetBrains/Rider2024.3",
            "Library/Application Support/JetBrains/PyCharm2025.1",
            "Library/Caches/JetBrains/Rider2024.3",
            "Library/Caches/JetBrains/PyCharm2025.1",
        ])
        let app = fixture.app(named: "JetBrains Rider", bundleID: "com.jetbrains.rider")
        let paths = fixture.scan(app: app, sensitivity: .deep).map(\.path)

        XCTAssertTrue(paths.contains { $0.hasSuffix("Application Support/JetBrains/Rider2024.3") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("Caches/JetBrains/Rider2024.3") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("PyCharm2025.1") })
        for sharedRoot in ["Library/Application Support/JetBrains", "Library/Caches/JetBrains"] {
            XCTAssertFalse(
                paths.contains(fixture.home.appendingPathComponent(sharedRoot).path),
                "\(sharedRoot) is shared by every JetBrains IDE"
            )
        }
    }
}
