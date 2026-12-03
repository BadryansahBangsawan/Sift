import XCTest
@testable import sift

/// The CLI must search the same project folders as the GUI; `~/Developer` is
/// a default root there and was missing from `Purger.defaultRoots`.
final class PurgerRootsTests: XCTestCase {
    func testPurgerSearchesTheDeveloperFolderToo() {
        XCTAssertTrue(
            Purger.defaultRoots.contains("\(Safety.home)/Developer"),
            "the GUI searches ~/Developer by default; the CLI must agree"
        )
    }
}
