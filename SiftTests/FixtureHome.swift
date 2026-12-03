import AppKit
import Foundation
import XCTest
@testable import Sift

/// A temporary home directory with helpers to build and scan app fixtures.
/// Scans are restricted to the fixture so results never depend on the host.
final class FixtureHome {
    let home: URL

    init() throws {
        home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("SiftFixtureHome-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
    }

    func makeDirectories(_ relativePaths: [String]) throws {
        for path in relativePaths {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(path),
                withIntermediateDirectories: true
            )
        }
    }

    func makeFile(_ relativePath: String, contents: Data = Data()) throws {
        let url = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url)
    }

    func app(named name: String, bundleID: String) -> InstalledApp {
        InstalledApp(
            id: UUID(),
            appName: name,
            bundleIdentifier: bundleID,
            path: home.appendingPathComponent("Applications/\(name).app"),
            icon: NSImage(size: NSSize(width: 1, height: 1)),
            size: 1
        )
    }

    func scan(
        app: InstalledApp,
        sensitivity: AppPathFinder.Sensitivity = .enhanced,
        timeout: TimeInterval = 20
    ) -> Set<URL> {
        let locations = Locations(homeDirectory: home.path)
        locations.appSearch.paths = locations.appSearch.paths.filter { $0.hasPrefix(home.path) }
        let info = AppPathFinder.AppInfo(
            appName: app.appName,
            bundleIdentifier: app.bundleIdentifier,
            path: app.path,
            entitlements: nil,
            teamIdentifier: nil
        )
        let finder = AppPathFinder(
            appInfo: info,
            locations: locations,
            sensitivity: sensitivity,
            homeDirectory: home
        )
        let finished = XCTestExpectation(description: "app file scan")
        var result: Set<URL> = []
        finder.findPathsAsync { urls in
            result = urls
            finished.fulfill()
        }
        XCTWaiter.wait(for: [finished], timeout: timeout)
        return result
    }
}
