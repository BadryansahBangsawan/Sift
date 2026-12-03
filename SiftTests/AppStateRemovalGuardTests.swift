import XCTest
@testable import Sift

/// Every removal entry point funnels through removeSelectedFiles, so a path
/// that resolves into a high-risk home dotdir must be refused there even when
/// the selection slipped past the scanner-side filters.
@MainActor
final class AppStateRemovalGuardTests: XCTestCase {
    func testRemovalRefusesAHighRiskHomeDotPath() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // ~/.pypirc is in highRiskHomeDotPaths. The guard runs before any
        // filesystem change, so this test only uses the path's resolved name
        // and never creates, trashes or deletes it.
        let guarded = (home as NSString).appendingPathComponent(".pypirc")
        let state = AppState(performStartupTasks: false)

        state.removeSelectedFiles(confirmedURLs: [URL(fileURLWithPath: guarded)])

        XCTAssertFalse(state.isRemovingAppFiles, "the refused batch never starts a removal")
        XCTAssertEqual(
            state.removalError?.contains("protected item"),
            true,
            "expected the protected-item refusal, got \(state.removalError ?? "nil")"
        )
        XCTAssertTrue(state.selectedFiles.isEmpty)
    }

    func testAdministratorEscalationCoversEveryAllowedRootWithoutFullDiskAccess() {
        let home = URL(fileURLWithPath: "/Users/fixture")
        let allowed = [
            "/Applications/Fixture.app",
            "/Users/fixture/Applications/Fixture.app",
            "/Library/PrivilegedHelperTools/com.example.fixture.helper",
            "/Library/Extensions/FixtureDriver.kext",
            "/Library/Internet Plug-Ins/FixturePlugin.plugin",
            "/Library/Application Support/FixtureApp",
            "/Library/LaunchDaemons/com.example.fixture.plist",
            "/Library/LaunchAgents/com.example.fixture.plist",
            "/private/var/db/receipts/com.example.fixture.bom",
        ]
        for path in allowed {
            XCTAssertTrue(
                AppState.isLikelyAdministratorRemovalPath(URL(fileURLWithPath: path), home: home),
                path
            )
        }

        let refused = [
            "/Library/Application Support/Google",
            "/Library/Application Support/CrashReporter",
            "Library/PrivilegedHelperTools/com.example.fixture.helper",
        ]
        for path in refused {
            XCTAssertFalse(
                AppState.isLikelyAdministratorRemovalPath(URL(fileURLWithPath: path), home: home),
                path
            )
        }
    }
}