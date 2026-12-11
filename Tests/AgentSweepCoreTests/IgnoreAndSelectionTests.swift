import AgentSweepCore
import Foundation
import XCTest

final class IgnoreListTests: XCTestCase {
    var home: FakeHome!
    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home.remove() }

    let logs = rules([], watch: ["~/Library/Logs"])
    let thresholds = AlertThresholds(bytesPerDay: 1024 * 1024, minimumGrowth: 512 * 1024)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func scan(at date: Date) -> ScanResult {
        Scanner(home: home.context, rules: logs,
                options: ScanOptions(bigFileThreshold: 256 * 1024, now: date)).scan()
    }

    var store: SnapshotStore { SnapshotStore(directory: home.url.appendingPathComponent("store")) }

    /// Records a first snapshot, grows the runaway log by 2 MiB, records a second one a day later.
    func runawayAlerts(day: Double = 1) throws -> [GrowthAlert] {
        try store.record(scan(at: t0.addingTimeInterval((day - 1) * 86_400)), thresholds: thresholds)
        try home.append("Library/Logs/runaway/runaway.log", kib: 2048)
        return try store.record(scan(at: t0.addingTimeInterval(day * 86_400)), thresholds: thresholds)
    }

    func testIgnoreRoundTripPersistsInStore() throws {
        XCTAssertEqual(try store.ignoredPaths(), [])
        try store.ignore(home.abs("b"))
        try store.ignore(home.abs("a"))
        try store.ignore(home.abs("a"))  // no duplicates
        XCTAssertEqual(try SnapshotStore(directory: store.directory).ignoredPaths(), [home.abs("a"), home.abs("b")])
        try store.unignore(home.abs("a"))
        XCTAssertEqual(try store.ignoredPaths(), [home.abs("b")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("ignored.json").path))
    }

    func testIgnoredFileGivesNoAlertForItselfItsFolderOrTheRoot() throws {
        let log = try home.file("Library/Logs/runaway/runaway.log", kib: 300)
        try store.ignore(log)
        XCTAssertEqual(try runawayAlerts(), [], "the ignored file's growth must not bubble up to its folder or the watch root")
        XCTAssertTrue(home.exists("Library/Logs/runaway/runaway.log"), "ignoring never touches the file")
        XCTAssertEqual(try store.alerts(), [])
    }

    func testIgnoredFolderCoversFilesInside() throws {
        try home.file("Library/Logs/runaway/runaway.log", kib: 300)
        try store.ignore(home.abs("Library/Logs/runaway"))
        XCTAssertEqual(try runawayAlerts(), [])
    }

    func testOtherPathsStillAlertWhileOneIsIgnored() throws {
        try home.file("Library/Logs/runaway/runaway.log", kib: 300)
        try home.file("Library/Logs/other/other.log", kib: 300)
        try store.ignore(home.abs("Library/Logs/runaway"))
        try store.record(scan(at: t0), thresholds: thresholds)
        try home.append("Library/Logs/runaway/runaway.log", kib: 2048)
        try home.append("Library/Logs/other/other.log", kib: 2048)
        let alerts = try store.record(scan(at: t0.addingTimeInterval(86_400)), thresholds: thresholds)
        XCTAssertEqual(alerts.map(\.path), [home.abs("Library/Logs/other/other.log")])
    }

    func testAlertsReturnAfterStopIgnoring() throws {
        let log = try home.file("Library/Logs/runaway/runaway.log", kib: 300)
        try store.ignore(log)
        XCTAssertEqual(try runawayAlerts(day: 1), [])
        try store.unignore(log)
        XCTAssertEqual(try runawayAlerts(day: 3).map(\.path), [log])
    }

    func testMatchingIsPathPrefixNotStringPrefix() {
        XCTAssertTrue(IgnoreList.matches("/h/Logs/a", in: ["/h/Logs/a"]))
        XCTAssertTrue(IgnoreList.matches("/h/Logs/a/x.log", in: ["/h/Logs/a"]))
        XCTAssertFalse(IgnoreList.matches("/h/Logs/ab", in: ["/h/Logs/a"]))
        XCTAssertFalse(IgnoreList.matches("/h/Logs", in: ["/h/Logs/a"]))
    }
}

final class CleanupSelectionTests: XCTestCase {
    var home: FakeHome!
    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home.remove() }

    func testPlanIsLargestFirst() throws {
        let old = Date().addingTimeInterval(-30 * 86_400)
        try home.file("Library/Developer/Xcode/DerivedData/Small-1/a.o", kib: 64)
        try home.file("Library/Developer/Xcode/DerivedData/Big-2/a.o", kib: 1024)
        try home.file("Library/Developer/Xcode/DerivedData/Mid-3/a.o", kib: 256)
        try home.file(".claude/shell-snapshots/old.sh", kib: 8, modified: old)
        let set = try bundledRules()
        let plan = CleanupPlanner.plan(scan: Scanner(home: home.context, rules: set).scan(), rules: set)
        XCTAssertGreaterThanOrEqual(plan.items.count, 4)
        XCTAssertEqual(plan.items.map(\.bytes), plan.items.map(\.bytes).sorted(by: >))
        XCTAssertEqual(plan.items.first?.path, home.abs("Library/Developer/Xcode/DerivedData/Big-2"))
    }

    func item(_ id: String, _ bytes: Int64) -> CleanupItem {
        CleanupItem(id: id, ruleID: "r", tool: "T", kind: .cache, path: "/x/" + id, root: "/x/" + id,
                    bytes: bytes, latestModification: nil, reason: nil)
    }

    func testSelectionTotals() {
        let plan = CleanupPlan(items: [item("a", 300), item("b", 200), item("c", 100)])
        XCTAssertEqual(plan.allIDs, ["a", "b", "c"])
        XCTAssertTrue(plan.selection([]) == (0, 0))
        XCTAssertTrue(plan.selection(["a", "c"]) == (2, 400))
        XCTAssertTrue(plan.selection(["a", "gone"]) == (1, 300), "ids not in the plan are not counted")
        XCTAssertTrue(plan.selection(plan.allIDs) == (3, plan.totalBytes))
    }

    func testSummaryCountsOnlyTrashedItems() {
        let s = CleanupSummary([
            CleanupOutcome(id: "a", path: "/x/a", bytes: 300, status: .trashed, detail: nil),
            CleanupOutcome(id: "b", path: "/x/b", bytes: 200, status: .refused, detail: "no longer exists"),
            CleanupOutcome(id: "c", path: "/x/c", bytes: 100, status: .trashed, detail: nil),
            CleanupOutcome(id: "d", path: "/x/d", bytes: 50, status: .failed, detail: "denied"),
        ])
        XCTAssertEqual(s.movedCount, 2)
        XCTAssertEqual(s.movedBytes, 400)
        XCTAssertEqual(s.notMoved.map(\.id), ["b", "d"])
    }

    func testFakeHomeTrashIsInsideFakeHome() {
        XCTAssertEqual(home.context.trashURL.path, home.abs(".Trash"))
    }
}
