import Foundation

/// Ties scanning, the snapshot store and cleanup together for the CLI and the app.
public struct AgentSweepEngine: Sendable {
    public let home: HomeContext
    public let rules: RuleSet
    public let store: SnapshotStore
    public var thresholds: AlertThresholds

    public init(home: HomeContext, rules: RuleSet, storeDirectory: URL? = nil,
                thresholds: AlertThresholds = AlertThresholds()) {
        self.home = home
        self.rules = rules
        self.store = SnapshotStore(directory: storeDirectory ?? home.defaultStoreURL)
        self.thresholds = thresholds
    }

    public struct Report: Sendable {
        public var scan: ScanResult
        public var growth: [ToolGrowth]
        public var newAlerts: [GrowthAlert]
    }

    public func scan(now: Date = Date()) -> ScanResult {
        Scanner(home: home, rules: rules, options: ScanOptions(now: now)).scan()
    }

    /// Scans, records the snapshot (unless `save` is false) and returns growth and new alerts.
    public func scanAndRecord(now: Date = Date(), save: Bool = true) throws -> Report {
        let result = scan(now: now)
        var alerts: [GrowthAlert] = []
        var history = try store.history()
        if save {
            alerts = try store.record(result, thresholds: thresholds)
            history = try store.history()
        } else {
            history.append(SnapshotSummary(date: result.date,
                                           tools: Dictionary(uniqueKeysWithValues: result.tools.map { ($0.tool, $0.bytes) }),
                                           totalBytes: result.totalBytes))
        }
        return Report(scan: result, growth: GrowthCalculator.growth(history: history), newAlerts: alerts)
    }

    public func plan(for scan: ScanResult, now: Date = Date()) -> CleanupPlan {
        CleanupPlanner.plan(scan: scan, rules: rules, now: now)
    }

    public func executor(trasher: Trasher? = nil) -> CleanupExecutor {
        CleanupExecutor(home: home, rules: rules, trasher: trasher ?? home.defaultTrasher())
    }
}

public enum Format {
    /// Human size, 1000-based like Finder.
    public static func bytes(_ b: Int64) -> String {
        b == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    public static func signed(_ b: Int64) -> String {
        b > 0 ? "+" + bytes(b) : b < 0 ? "-" + bytes(-b) : "±0"
    }
}
