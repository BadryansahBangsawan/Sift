import AppKit
import XCTest
@testable import Sift

/// The uninstaller scans Library and Applications, never the user's own
/// document folders. A folder named "Zoom" in ~/Documents is meeting
/// recordings, not app support.
final class UninstallLocationTests: XCTestCase {

    func testDefaultSearchDoesNotIncludeUserContentRoots() {
        let home = URL(fileURLWithPath: "/Users/fixture")
        let locations = Locations(homeDirectory: home.path)
        let paths = Set(locations.appSearch.paths)

        XCTAssertFalse(paths.contains(home.appendingPathComponent("Documents").path))
        XCTAssertFalse(paths.contains(home.appendingPathComponent("Desktop").path))
        XCTAssertFalse(paths.contains(home.appendingPathComponent(".config").path))
        XCTAssertTrue(paths.contains(home.appendingPathComponent("Library").path))
        XCTAssertTrue(paths.contains(home.appendingPathComponent("Applications").path))
    }

    func testFolderNamedLikeAppInDocumentsIsNotDiscovered() throws {
        let fixture = try FixtureHome()
        defer { fixture.remove() }
        try fixture.makeDirectories([
            "Documents/Zoom",
            "Desktop/Zoom",
            ".config/zoom-helper",
            "Library/Application Support/zoom.us",
            "Applications/zoom.us.app",
        ])
        let app = fixture.app(named: "zoom.us", bundleID: "us.zoom.xos")
        let found = fixture.scan(app: app)

        XCTAssertFalse(found.contains { $0.path == fixture.home.appendingPathComponent("Documents/Zoom").path })
        XCTAssertFalse(found.contains { $0.path == fixture.home.appendingPathComponent("Desktop/Zoom").path })
        XCTAssertFalse(found.contains { $0.path == fixture.home.appendingPathComponent(".config/zoom-helper").path })
        XCTAssertTrue(found.contains { $0.path == fixture.home.appendingPathComponent("Library/Application Support/zoom.us").path })
    }
}
