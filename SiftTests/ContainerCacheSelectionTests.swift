import XCTest
@testable import Sift

/// Sandbox-container cache rows must never be preselected for macOS system
/// daemons or for an app that is currently running.
final class ContainerCacheSelectionTests: XCTestCase {
    private let fileManager = FileManager.default
    private var home: URL!

    override func setUpWithError() throws {
        home = fileManager.temporaryDirectory
            .appendingPathComponent("Sift-Containers-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home, fileManager.fileExists(atPath: home.path) {
            try fileManager.removeItem(at: home)
        }
    }

    func testAppleOwnedContainerCachesAreListedUnselected() async throws {
        let appleCaches = [
            "Library/Containers/com.apple.photoanalysisd/Data/Library/Caches",
            "Library/Group Containers/group.com.apple.Photos/Library/Caches",
            "Library/Group Containers/243LU875E5.groups.com.apple.podcasts/Library/Caches",
        ]
        for cache in appleCaches {
            try createFile("\(cache)/blob")
        }

        let scan = await makeScanner(isRunning: { _ in false }).scanCategory(.userCache)

        for cache in appleCaches {
            let row = try XCTUnwrap(
                scan.items.first { $0.path == path(cache) },
                "\(cache) should still be listed for an explicit opt-in"
            )
            XCTAssertFalse(row.isSelected, "\(cache) belongs to macOS itself and must not be preselected")
            XCTAssertNotNil(row.note, "\(cache) needs to say why it is not selected")
        }
    }

    func testRunningAppContainerCacheIsUnselectedWithANote() async throws {
        let running = "Library/Containers/com.example.running/Data/Library/Caches"
        let stopped = "Library/Containers/com.example.stopped/Data/Library/Caches"
        try createFile("\(running)/blob", size: 2 * 1024 * 1024)
        try createFile("\(stopped)/blob", size: 2 * 1024 * 1024)

        let scan = await makeScanner(isRunning: { $0 == "com.example.running" }).scanCategory(.userCache)
        let byPath = Dictionary(uniqueKeysWithValues: scan.items.map { ($0.path, $0) })

        let runningRow = try XCTUnwrap(byPath[path(running)])
        XCTAssertFalse(runningRow.isSelected, "A running app may still be writing its cache")
        XCTAssertNotNil(runningRow.note)

        let stoppedRow = try XCTUnwrap(byPath[path(stopped)])
        XCTAssertTrue(stoppedRow.isSelected)
        XCTAssertNil(stoppedRow.note)
    }

    func testThirdPartyGroupContainerCacheStaysSelected() async throws {
        let cache = "Library/Group Containers/group.com.example.app/Library/Caches"
        try createFile("\(cache)/blob", size: 2 * 1024 * 1024)

        let scan = await makeScanner(isRunning: { _ in false }).scanCategory(.userCache)
        let row = try XCTUnwrap(scan.items.first { $0.path == path(cache) })

        XCTAssertTrue(row.isSelected)
    }

    // MARK: - Fixtures

    private func makeScanner(isRunning: @escaping (String) -> Bool) -> ScanEngine {
        ScanEngine(homeDirectory: home, tmpRoots: [], isAppRunning: isRunning)
    }

    private func path(_ relative: String) -> String {
        home.appendingPathComponent(relative).path
    }

    private func createFile(_ relative: String, size: Int = 2 * 1024 * 1024) throws {
        let url = URL(fileURLWithPath: path(relative))
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: size).write(to: url)
    }
}
