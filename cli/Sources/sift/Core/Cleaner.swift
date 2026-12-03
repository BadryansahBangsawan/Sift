import Foundation

struct CleanOutcome {
    var removed: Int = 0
    var freedBytes: Int64 = 0
    var trashed: Int = 0
    var trashedBytes: Int64 = 0
    var trashedPaths: [String] = []
    var skipped: [(path: String, reason: String)] = []
    var failed: [(path: String, error: String)] = []
    var hadFailures: Bool { !failed.isEmpty || !skipped.isEmpty }
}

enum Cleaner {
    static func remove(
        _ items: [ScanItem],
        ignore: IgnoreStore,
        dryRun: Bool,
        allowingAppBundles: Bool = false
    ) -> CleanOutcome {
        var out = CleanOutcome()
        let fm = FileManager.default
        for item in items {
            if Safety.hasSymlinkComponent(item.path) {
                out.skipped.append((item.path, "symlink"))
                continue
            }
            let verdict = Safety.canRemove(item.path, ignore: ignore, allowingAppBundles: allowingAppBundles)
            guard verdict.ok else {
                out.skipped.append((item.path, verdict.reason ?? "protected"))
                continue
            }
            guard let expectedIdentity = item.identity,
                  Safety.fileIdentity(at: item.path) == expectedIdentity else {
                out.skipped.append((item.path, "changed since scan"))
                continue
            }
            let measurement = DirSizer.measure(of: item.path)
            guard measurement.status == .complete else {
                out.skipped.append((item.path, "could not measure safely"))
                continue
            }
            if dryRun {
                if item.movesToTrash {
                    out.trashed += 1
                    out.trashedBytes = adding(measurement.bytes, to: out.trashedBytes)
                } else {
                    out.removed += 1
                    out.freedBytes = adding(measurement.bytes, to: out.freedBytes)
                }
                continue
            }
            if Safety.hasSymlinkComponent(item.path) {
                out.skipped.append((item.path, "became a symlink"))
                continue
            }
            guard Safety.fileIdentity(at: item.path) == expectedIdentity else {
                out.skipped.append((item.path, "changed since scan"))
                continue
            }
            do {
                if item.movesToTrash {
                    var trashedURL: NSURL?
                    try fm.trashItem(
                        at: URL(fileURLWithPath: item.path),
                        resultingItemURL: &trashedURL
                    )
                    guard Safety.fileIdentity(at: item.path) != expectedIdentity else {
                        out.failed.append((item.path, "item survived removal"))
                        continue
                    }
                    out.trashed += 1
                    out.trashedBytes = adding(measurement.bytes, to: out.trashedBytes)
                    if let trashedURL = trashedURL as URL? {
                        out.trashedPaths.append(trashedURL.path)
                    }
                } else {
                    try fm.removeItem(atPath: item.path)
                    guard Safety.fileIdentity(at: item.path) != expectedIdentity else {
                        out.failed.append((item.path, "item survived removal"))
                        continue
                    }
                    out.removed += 1
                    out.freedBytes = adding(measurement.bytes, to: out.freedBytes)
                }
            } catch {
                let ns = error as NSError
                let hint = (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError)
                    ? "locked or in use — close the owning app and retry" : ns.localizedDescription
                out.failed.append((item.path, hint))
            }
        }
        return out
    }

    private static func adding(_ bytes: Int64, to total: Int64) -> Int64 {
        let (sum, overflow) = total.addingReportingOverflow(bytes)
        return overflow ? .max : sum
    }
}
