import XCTest
@testable import sift

/// Catalog rows must not offer user-owned state for deletion: global Dart
/// tools live in `~/.pub-cache/bin`, and cleaning a directory row without
/// `contents` would remove the folder itself instead of its contents.
final class CatalogSafetyTests: XCTestCase {
    func testFlutterPubTargetSkipsGlobalToolBinAndIsOptIn() throws {
        let target = try XCTUnwrap(Catalog.dev.first { $0.tool == "Flutter / Dart pub" })
        let cache = "\(Catalog.home)/.pub-cache"

        XCTAssertFalse(target.selectedByDefault, "pub cache contents are re-downloadable but opt-in")
        XCTAssertEqual(
            Set(target.paths),
            Set([cache + "/hosted", cache + "/git"]),
            "only pub's download caches are junk; bin and global_packages hold user-installed tools"
        )
        for path in target.paths {
            XCTAssertNotEqual(path, cache + "/bin")
            XCTAssertFalse(path.hasPrefix(cache + "/bin/"))
        }
    }

    func testSavedApplicationStateRemovesContentsNotTheFolder() throws {
        let target = try XCTUnwrap(Catalog.junk.first { $0.tool == "Saved application state" })
        XCTAssertTrue(target.contents, "the row must empty the folder, not remove the folder itself")
        XCTAssertFalse(target.selectedByDefault)
    }
}
