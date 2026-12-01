import AgentSweepCore
import Foundation
import XCTest

final class GrowthTests: XCTestCase {
    var home: FakeHome!
    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home.remove() }

    let logs = rules([], watch: ["~/Library/Logs"])
    // Scaled-down thresholds so tests write megabytes, not gigabytes: 1 MiB/day, at least 512 KiB.
    let thresholds = AlertThresholds(bytesPerDay: 1024 * 1024, minimumGrowth: 512 * 1024)

    func scan(at date: Date) -> ScanResult {
        Scanner(home: home.context, rules: logs,
                options: ScanOptions(bigFileThreshold: 256 * 1024, now: date)).scan()
    }

    func testOneAlertAboveThresholdNoneBelow() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try home.file("Library/Logs/runaway/runaway.log", kib: 300)
        try home.file("Library/Logs/quiet/quiet.log", kib: 300)
        let store = SnapshotStore(directory: home.url.appendingPathComponent("store"))
        XCTAssertEqual(try store.record(scan(at: t0), thresholds: thresholds), [], "first snapshot never alerts")

        try home.append("Library/Logs/runaway/runaway.log", kib: 2048)  // +2 MiB in a day: above
        try home.append("Library/Logs/quiet/quiet.log", kib: 256)       // +256 KiB: below
        let alerts = try store.record(scan(at: t0.addingTimeInterval(86_400)), thresholds: thresholds)

        XCTAssertEqual(alerts.count, 1, "\(alerts.map(\.path))")
        XCTAssertEqual(alerts.first?.path, home.abs("Library/Logs/runaway/runaway.log"),
                       "the file is reported, not its folder or the watch root")
        XCTAssertGreaterThanOrEqual(alerts.first?.grownBytes ?? 0, 2048 * 1024)
        XCTAssertEqual(try store.alerts().count, 1)
    }

    func testParentReportedOnlyForUnexplainedGrowth() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let mib: Int64 = 1024 * 1024
        func snap(_ date: Date, _ nodes: [String: (Int64, NodeSnapshot.NodeKind)]) -> NodeSnapshot {
            NodeSnapshot(date: date, coveredRoots: ["/r"],
                         nodes: nodes.mapValues { NodeSnapshot.Node(bytes: $0.0, kind: $0.1) })
        }
        let before = snap(t0, ["/r": (10 * mib, .root), "/r/a": (1 * mib, .child), "/r/b": (1 * mib, .child)])
        // a and b each grow 3 MiB; the root grows 6 MiB + 3 MiB in many small new files (not listed).
        let after = snap(t0.addingTimeInterval(86_400),
                         ["/r": (19 * mib, .root), "/r/a": (4 * mib, .child), "/r/b": (4 * mib, .child)])
        let alerts = GrowthDetector.alerts(previous: before, current: after, thresholds: thresholds)
        XCTAssertEqual(Set(alerts.map(\.path)), ["/r/a", "/r/b", "/r"])
        let explained = snap(t0.addingTimeInterval(86_400),
                             ["/r": (16 * mib, .root), "/r/a": (4 * mib, .child), "/r/b": (4 * mib, .child)])
        XCTAssertEqual(Set(GrowthDetector.alerts(previous: before, current: explained, thresholds: thresholds).map(\.path)),
                       ["/r/a", "/r/b"])
    }

    func testShortIntervalDoesNotInflateRate() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let mib: Int64 = 1024 * 1024
        let before = NodeSnapshot(date: t0, coveredRoots: ["/r"],
                                  nodes: ["/r": .init(bytes: 10 * mib, kind: .root)])
        let after = NodeSnapshot(date: t0.addingTimeInterval(60), coveredRoots: ["/r"],
                                 nodes: ["/r": .init(bytes: 210 * mib, kind: .root)])
        let alerts = GrowthDetector.alerts(previous: before, current: after)  // default thresholds
        XCTAssertEqual(alerts.count, 1)
        // +200 MiB is rated over one hour (4.7 GiB/day), not over 60 s (281 GiB/day).
        XCTAssertEqual(alerts.first?.bytesPerDay ?? 0, Double(200 * mib) * 24, accuracy: 1)
        let small = NodeSnapshot(date: t0.addingTimeInterval(60), coveredRoots: ["/r"],
                                 nodes: ["/r": .init(bytes: 40 * mib, kind: .root)])
        XCTAssertEqual(GrowthDetector.alerts(previous: before, current: small), [], "+30 MiB is below the minimum growth")
    }

    func testNodesPresentAtAllLevels() throws {
        try home.file("Library/Logs/runaway/runaway.log", kib: 300)
        let nodes = NodeSnapshot(scan: scan(at: Date()))
        XCTAssertEqual(nodes.nodes[home.abs("Library/Logs")]?.kind, .root)
        XCTAssertEqual(nodes.nodes[home.abs("Library/Logs/runaway")]?.kind, .child)
        XCTAssertEqual(nodes.nodes[home.abs("Library/Logs/runaway/runaway.log")]?.kind, .bigFile)
    }

    func testRateMattersNotJustSize() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try home.file("Library/Logs/slow/slow.log", kib: 300)
        let first = NodeSnapshot(scan: scan(at: t0))
        try home.append("Library/Logs/slow/slow.log", kib: 2048)
        let tenDaysLater = NodeSnapshot(scan: scan(at: t0.addingTimeInterval(10 * 86_400)))
        XCTAssertEqual(GrowthDetector.alerts(previous: first, current: tenDaysLater, thresholds: thresholds), [],
                       "2 MiB over 10 days is 0.2 MiB/day, below 1 MiB/day")
    }

    func testNewFolderInWatchedRootAlerts() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try home.dir("Library/Logs")
        let first = NodeSnapshot(scan: scan(at: t0))
        try home.file("Library/Logs/new-tool/out.log", kib: 1024)
        let second = NodeSnapshot(scan: scan(at: t0.addingTimeInterval(3600)))
        let alerts = GrowthDetector.alerts(previous: first, current: second, thresholds: thresholds)
        XCTAssertEqual(alerts.map(\.path), [home.abs("Library/Logs/new-tool")])
    }

    func testWeeklyAndDailyGrowth() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func s(_ daysAgo: Double, _ bytes: Int64) -> SnapshotSummary {
            SnapshotSummary(date: now.addingTimeInterval(-daysAgo * 86_400), tools: ["Codex": bytes], totalBytes: bytes)
        }
        let g = GrowthCalculator.growth(history: [s(8, 100), s(3, 400), s(1, 700), s(0, 1000)])
        XCTAssertEqual(g.first?.weekDelta, 900)
        XCTAssertEqual(g.first?.weekPeriodDays ?? 0, 8, accuracy: 0.001)
        XCTAssertEqual(g.first?.dayDelta, 300)
    }

    func testGrowthWithShortHistoryUsesOldest() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let g = GrowthCalculator.growth(history: [
            SnapshotSummary(date: now.addingTimeInterval(-7200), tools: ["npm": 10], totalBytes: 10),
            SnapshotSummary(date: now, tools: ["npm": 50], totalBytes: 50),
        ])
        XCTAssertEqual(g.first?.weekDelta, 40)
        XCTAssertEqual(g.first?.weekPeriodDays ?? 0, 2.0 / 24, accuracy: 0.001)
        XCTAssertNil(GrowthCalculator.growth(history: [SnapshotSummary(date: now, tools: ["npm": 1], totalBytes: 1)]).first?.weekDelta)
    }

    func testStoreLivesInFakeHomeByDefault() {
        XCTAssertTrue(home.context.defaultStoreURL.path.hasPrefix(home.path + "/"))
    }
}
