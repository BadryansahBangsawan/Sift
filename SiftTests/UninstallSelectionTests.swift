import AppKit
import XCTest
@testable import Sift

final class UninstallSelectionTests: XCTestCase {

    private let app = InstalledApp(
        id: UUID(),
        appName: "Fixture",
        bundleIdentifier: "com.example.fixture",
        path: URL(fileURLWithPath: "/Applications/Fixture.app"),
        icon: NSImage(size: NSSize(width: 32, height: 32)),
        size: 1
    )

    func testAppBundleIsSelected() {
        XCTAssertEqual(
            selected(["/Applications/Fixture.app"]),
            [URL(fileURLWithPath: "/Applications/Fixture.app")]
        )
    }

    func testBundleIdentifiedFilesAreSelected() {
        let urls = [
            "/Users/fixture/Library/Preferences/com.example.fixture.plist",
            "/Users/fixture/Library/Preferences/ByHost/com.example.fixture.0E1D2C3B-1111-2222-3333-444455556666.plist",
            "/Users/fixture/Library/Saved Application State/com.example.fixture.savedState",
            "/Users/fixture/Library/HTTPStorages/com.example.fixture.binarycookies",
            "/Users/fixture/Library/LaunchAgents/com.example.fixture.helper.plist",
            "/private/var/db/receipts/com.example.fixture.bom",
            "/Users/fixture/Library/Containers/com.example.fixture"
        ]
        XCTAssertEqual(selected(urls), Set(urls.map(URL.init(fileURLWithPath:))))
    }

    func testNameMatchedFoldersAreListedButNotSelected() {
        let urls = [
            "/Users/fixture/Library/Application Support/Fixture",
            "/Users/fixture/Library/Caches/Fixture",
            "/Users/fixture/Library/Logs/Fixture",
            "/Users/fixture/Library/Preferences/OtherApp.plist"
        ]
        XCTAssertEqual(selected(urls), [])
    }

    func testUnknownSiblingBundleSuffixStaysUnselected() {
        let firefox = InstalledApp(
            id: UUID(),
            appName: "Firefox",
            bundleIdentifier: "org.mozilla.firefox",
            path: URL(fileURLWithPath: "/Applications/Firefox.app"),
            icon: NSImage(size: NSSize(width: 32, height: 32)),
            size: 1
        )
        let urls = Set([
            "/Users/fixture/Library/Preferences/org.mozilla.firefox.nightly.plist",
            "/Users/fixture/Library/Preferences/org.mozilla.firefox.helper.plist",
            "/Users/fixture/Library/Preferences/org.mozilla.firefox.ShipIt.plist",
            "/Users/fixture/Library/Preferences/org.mozilla.firefox.helper-notes.plist",
        ].map(URL.init(fileURLWithPath:)))
        let selection = UninstallSelection.defaultSelection(
            from: urls,
            app: firefox,
            metadata: { _ in nil }
        )

        XCTAssertFalse(
            selection.contains(URL(fileURLWithPath: "/Users/fixture/Library/Preferences/org.mozilla.firefox.nightly.plist")),
            "Another Mozilla product shares the bundle-id prefix"
        )
        XCTAssertTrue(
            selection.contains(URL(fileURLWithPath: "/Users/fixture/Library/Preferences/org.mozilla.firefox.helper.plist"))
        )
        XCTAssertTrue(
            selection.contains(URL(fileURLWithPath: "/Users/fixture/Library/Preferences/org.mozilla.firefox.ShipIt.plist"))
        )
        XCTAssertFalse(
            selection.contains(URL(fileURLWithPath: "/Users/fixture/Library/Preferences/org.mozilla.firefox.helper-notes.plist")),
            "Only an exact helper/ShipIt suffix is high confidence"
        )
    }

    func testContainerWithMatchingMetadataIsSelected() {
        let uuidContainer = URL(fileURLWithPath: "/Users/fixture/Library/Containers/0E1D2C3B-1111-2222-3333-444455556666")
        let metadata: (URL) -> UninstallSelection.ContainerMetadata? = { url in
            url == uuidContainer
                ? UninstallSelection.ContainerMetadata(identifier: "com.example.fixture", creator: nil)
                : nil
        }
        let selection = UninstallSelection.defaultSelection(
            from: [uuidContainer],
            app: app,
            metadata: metadata
        )
        XCTAssertEqual(selection, [uuidContainer])
    }

    func testContainerOwnedByAnotherAppIsNotSelected() {
        let uuidContainer = URL(fileURLWithPath: "/Users/fixture/Library/Containers/0E1D2C3B-1111-2222-3333-444455556666")
        let metadata: (URL) -> UninstallSelection.ContainerMetadata? = { _ in
            UninstallSelection.ContainerMetadata(identifier: "com.other.app", creator: "com.other.app")
        }
        XCTAssertEqual(
            UninstallSelection.defaultSelection(from: [uuidContainer], app: app, metadata: metadata),
            []
        )
    }

    func testContainerMetadataIsReadFromDisk() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("SiftUninstallSelection-\(UUID().uuidString)")
        let container = root.appendingPathComponent("BJ4HAAB9B3.FixtureGroup")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plist: [String: Any] = [
            "MCMMetadataIdentifier": "BJ4HAAB9B3.FixtureGroup",
            "MCMMetadataCreator": "com.example.fixture"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: container.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))

        XCTAssertEqual(
            UninstallSelection.containerMetadata(at: container),
            UninstallSelection.ContainerMetadata(
                identifier: "BJ4HAAB9B3.FixtureGroup",
                creator: "com.example.fixture"
            )
        )
        XCTAssertEqual(
            UninstallSelection.defaultSelection(from: [container], app: app),
            [],
            "A shared group container is never preselected, even when this app created it"
        )
    }

    func testSharedGroupContainerCreatedByTheAppIsNotSelected() {
        let group = URL(fileURLWithPath: "/Users/fixture/Library/Group Containers/UBF8T346G9.Office")
        let metadata: (URL) -> UninstallSelection.ContainerMetadata? = { _ in
            UninstallSelection.ContainerMetadata(
                identifier: "UBF8T346G9.Office",
                creator: "com.microsoft.Word"
            )
        }
        XCTAssertEqual(
            UninstallSelection.defaultSelection(from: [group], app: app, metadata: metadata),
            []
        )
    }

    private func selected(_ paths: [String]) -> Set<URL> {
        UninstallSelection.defaultSelection(
            from: Set(paths.map(URL.init(fileURLWithPath:))),
            app: app,
            metadata: { _ in nil }
        )
    }
}
