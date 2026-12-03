import XCTest
@testable import sift

/// Xcode Archives hold shipped builds and the dSYMs needed to symbolicate
/// crashes, so they are recoverable work: never unlinked, always moved to the
/// user's Trash.
final class CleanerTrashTests: XCTestCase {
    private var root: URL!
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        try super.setUpWithError()
        let provisional = fileManager.temporaryDirectory
            .appendingPathComponent("sift-trash-tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: provisional, withIntermediateDirectories: true)
        root = provisional.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let root { try? fileManager.removeItem(at: root) }
        try super.tearDownWithError()
    }

    func testArchiveItemMovesToTrashInsteadOfBeingUnlinked() throws {
        let name = "SiftTrashTest-\(UUID().uuidString).xcarchive"
        let archive = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: archive, withIntermediateDirectories: true)
        try createFile(archive.appendingPathComponent("Info.plist"))
        let item = ScanItem(
            path: archive.path,
            sizeBytes: 4096,
            modified: Date(),
            movesToTrash: true
        )
        let ignore = try IgnoreStore(fileURL: root.appendingPathComponent("config/ignore"))
        var trashedPathToClean: String?
        addTeardownBlock {
            if let trashedPathToClean { try? self.fileManager.removeItem(atPath: trashedPathToClean) }
        }

        let outcome = Cleaner.remove([item], ignore: ignore, dryRun: false)

        XCTAssertEqual(outcome.failed.map { $0.path }, [])
        XCTAssertEqual(outcome.removed, 0, "a trashed item is not counted as unlinked")
        XCTAssertEqual(outcome.freedBytes, 0, "trashed bytes are not freed until the Trash is emptied")
        XCTAssertEqual(outcome.trashed, 1)
        XCTAssertGreaterThan(outcome.trashedBytes, 0, "trashed bytes free up only when the Trash is emptied")
        XCTAssertFalse(fileManager.fileExists(atPath: archive.path))
        XCTAssertEqual(outcome.trashedPaths.count, 1, "the archive must be recoverable from the Trash")
        let trashedPath = try XCTUnwrap(outcome.trashedPaths.first)
        trashedPathToClean = trashedPath
        XCTAssertTrue(fileManager.fileExists(atPath: trashedPath))
        let trash = try fileManager.url(
            for: .trashDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        XCTAssertTrue(trashedPath.hasPrefix(trash.path + "/"))
        try? fileManager.removeItem(atPath: trashedPath)
    }

    func testDryRunCountsArchiveAsTrashedRatherThanFreed() throws {
        let archive = root.appendingPathComponent("DryRun-\(UUID().uuidString).xcarchive", isDirectory: true)
        try fileManager.createDirectory(at: archive, withIntermediateDirectories: true)
        try createFile(archive.appendingPathComponent("Info.plist"))
        let item = ScanItem(
            path: archive.path,
            sizeBytes: 4096,
            modified: Date(),
            movesToTrash: true
        )
        let ignore = try IgnoreStore(fileURL: root.appendingPathComponent("config/ignore"))

        let outcome = Cleaner.remove([item], ignore: ignore, dryRun: true)

        XCTAssertEqual(outcome.failed.map { $0.path }, [])
        XCTAssertEqual(outcome.removed, 0, "a dry run must not report a future Trash move as removal")
        XCTAssertEqual(outcome.freedBytes, 0, "nothing frees until the Trash is emptied")
        XCTAssertEqual(outcome.trashed, 1)
        XCTAssertGreaterThan(outcome.trashedBytes, 0)
        XCTAssertTrue(fileManager.fileExists(atPath: archive.path), "a dry run never deletes")
    }

    func testXcodeArchivesTargetIsOptInAndUsesTrash() throws {
        let target = try XCTUnwrap(Catalog.junk.first { $0.tool == "Xcode Archives" })
        XCTAssertFalse(target.selectedByDefault, "Archives are user work and must never be pre-selected")
        XCTAssertTrue(target.movesToTrash, "Archives must leave through the Trash, not be unlinked")
    }

    private func createFile(_ url: URL) throws {
        try Data(repeating: 1, count: 4096).write(to: url)
    }
}
