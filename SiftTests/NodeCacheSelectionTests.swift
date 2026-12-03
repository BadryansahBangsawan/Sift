import XCTest
@testable import Sift

/// Default-selection rules for developer caches, exercised through the public
/// nodeCache scan with a disposable HOME.
final class NodeCacheSelectionTests: XCTestCase {
    private let fileManager = FileManager.default
    private var home: URL!

    override func setUpWithError() throws {
        home = fileManager.temporaryDirectory
            .appendingPathComponent("Sift-NodeCache-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home, fileManager.fileExists(atPath: home.path) {
            try fileManager.removeItem(at: home)
        }
    }

    func testNpmRowCoversCacacheAndLogsButNeverNpxInstalls() async throws {
        try createFile(".npm/_cacache/content/blob")
        try createFile(".npm/_logs/debug.log")
        try createFile(".npm/_npx/cache/blob")

        let scan = await makeScanner().scanCategory(.nodeCache)
        let byPath = Dictionary(uniqueKeysWithValues: scan.items.map { ($0.path, $0) })

        XCTAssertEqual(byPath[path(".npm/_cacache")]?.isSelected, true)
        XCTAssertEqual(byPath[path(".npm/_logs")]?.isSelected, true)
        XCTAssertNil(
            byPath[path(".npm/_npx")],
            "~/.npm/_npx holds installed npx tools and must not be offered by the npm cache row"
        )
        let npmRoot = path(".npm")
        XCTAssertFalse(
            scan.items.contains {
                $0.path.hasPrefix(npmRoot + "/")
                    && $0.path != path(".npm/_cacache")
                    && $0.path != path(".npm/_logs")
            },
            "Only _cacache and _logs may appear under ~/.npm"
        )
    }

    func testPnpmStoreRowsAreNotPreselected() async throws {
        try createFile("Library/pnpm/store/v10/files/blob")
        try createFile(".cache/pnpm/metadata/registry.json")

        let scan = await makeScanner().scanCategory(.nodeCache)
        let byPath = Dictionary(uniqueKeysWithValues: scan.items.map { ($0.path, $0) })

        let store = try XCTUnwrap(byPath[path("Library/pnpm/store")])
        XCTAssertFalse(store.isSelected, "Wiping the global store forces every project to re-download")
        XCTAssertNotNil(store.note, "The row must point at `pnpm store prune`")
        XCTAssertEqual(
            byPath[path(".cache/pnpm")]?.isSelected,
            true,
            "pnpm's metadata cache is regenerable and safe to preselect"
        )
    }

    // MARK: - Fixtures

    private func makeScanner() -> ScanEngine {
        ScanEngine(homeDirectory: home, tmpRoots: [], isAppRunning: { _ in false })
    }

    private func path(_ relative: String) -> String {
        home.appendingPathComponent(relative).path
    }

    private func createFile(_ relative: String, size: Int = 4096) throws {
        let url = URL(fileURLWithPath: path(relative))
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: size).write(to: url)
    }
}
