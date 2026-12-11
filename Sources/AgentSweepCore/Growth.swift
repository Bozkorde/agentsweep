import Foundation

/// Per-run totals kept in `history.json`.
public struct SnapshotSummary: Codable, Sendable, Hashable {
    public var date: Date
    public var tools: [String: Int64]
    public var totalBytes: Int64

    public init(date: Date, tools: [String: Int64], totalBytes: Int64) {
        self.date = date; self.tools = tools; self.totalBytes = totalBytes
    }
}

/// Sizes of every root, every direct child and every big file from one scan (`nodes-latest.json`).
public struct NodeSnapshot: Codable, Sendable {
    public enum NodeKind: String, Codable, Sendable { case root, child, bigFile }
    public struct Node: Codable, Sendable, Hashable {
        public var bytes: Int64
        public var kind: NodeKind
        public init(bytes: Int64, kind: NodeKind) { self.bytes = bytes; self.kind = kind }
    }
    public var date: Date
    /// Roots whose direct children were all recorded (a missing child then really is new).
    public var coveredRoots: [String]
    public var nodes: [String: Node]

    public init(date: Date, coveredRoots: [String], nodes: [String: Node]) {
        self.date = date; self.coveredRoots = coveredRoots; self.nodes = nodes
    }

    public init(scan: ScanResult) {
        var nodes: [String: Node] = [:]
        for r in scan.roots {
            nodes[r.path] = Node(bytes: r.bytes, kind: .root)
            for c in r.children { nodes[r.path + "/" + c.name] = Node(bytes: c.bytes, kind: .child) }
            for f in r.bigFiles where nodes[f.path] == nil { nodes[f.path] = Node(bytes: f.bytes, kind: .bigFile) }
        }
        self.init(date: scan.date, coveredRoots: scan.roots.map(\.path), nodes: nodes)
    }
}

/// A file or folder that grew faster than the threshold.
public struct GrowthAlert: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var path: String
    public var previousBytes: Int64
    public var currentBytes: Int64
    public var bytesPerDay: Double
    public var since: Date
    public var detectedAt: Date

    public var grownBytes: Int64 { currentBytes - previousBytes }
}

public struct AlertThresholds: Sendable {
    /// Growth rate that triggers an alert.
    public var bytesPerDay: Double
    /// Minimum absolute growth between the two snapshots (stops noise on short intervals).
    public var minimumGrowth: Int64

    public init(bytesPerDay: Double = 1_073_741_824, minimumGrowth: Int64 = 100 * 1024 * 1024) {
        self.bytesPerDay = bytesPerDay; self.minimumGrowth = minimumGrowth
    }
}

public enum GrowthDetector {
    /// Shortest period a rate is computed over (seconds).
    public static let minimumPeriod: TimeInterval = 3600

    /// Compares two node snapshots. A folder is reported only for growth its reported
    /// descendants don't explain, so one runaway file gives one alert, not one per parent.
    /// Paths in `ignoring` (and everything inside them) are never reported, but their growth
    /// still counts as explained, so ignoring a runaway file does not make its folder alert instead.
    public static func alerts(previous: NodeSnapshot, current: NodeSnapshot,
                              thresholds: AlertThresholds = AlertThresholds(),
                              ignoring: [String] = []) -> [GrowthAlert] {
        let elapsed = current.date.timeIntervalSince(previous.date)
        guard elapsed > 0 else { return [] }
        // Floor the period at one hour: two scans seconds apart must not turn a normal
        // build or install burst into a "terabytes per day" rate.
        let days = max(elapsed, minimumPeriod) / 86_400
        var candidates: [GrowthAlert] = []
        for (path, node) in current.nodes {
            let old: Int64
            if let prev = previous.nodes[path] {
                old = prev.bytes
            } else if node.kind == .child, previous.coveredRoots.contains(parentPath(path)) {
                old = 0  // new child of a root that was fully listed last time
            } else {
                continue  // not comparable
            }
            let delta = node.bytes - old
            guard delta >= thresholds.minimumGrowth else { continue }
            let rate = Double(delta) / days
            guard rate >= thresholds.bytesPerDay else { continue }
            candidates.append(GrowthAlert(id: alertID(path: path, at: current.date), path: path,
                                          previousBytes: old, currentBytes: node.bytes, bytesPerDay: rate,
                                          since: previous.date, detectedAt: current.date))
        }
        // Most specific first: a parent is kept only if its growth not explained by
        // already-kept descendants still passes the thresholds on its own.
        var kept: [GrowthAlert] = []
        for a in candidates.sorted(by: { $0.path.count > $1.path.count }) {
            let inside = kept.filter { $0.path.hasPrefix(a.path + "/") }
            let maximal = inside.filter { d in !inside.contains { o in o.path != d.path && d.path.hasPrefix(o.path + "/") } }
            let residual = a.grownBytes - maximal.reduce(0) { $0 + $1.grownBytes }
            if residual >= thresholds.minimumGrowth, Double(residual) / days >= thresholds.bytesPerDay {
                kept.append(a)
            }
        }
        return kept.filter { !IgnoreList.matches($0.path, in: ignoring) }.sorted { $0.bytesPerDay > $1.bytesPerDay }
    }

    static func parentPath(_ p: String) -> String { (p as NSString).deletingLastPathComponent }

    static func alertID(path: String, at date: Date) -> String {
        StableID.make(path + "|" + String(Int(date.timeIntervalSince1970)))
    }
}

/// Paths the user chose not to be alerted about. Matching covers the path and everything inside it.
public enum IgnoreList {
    public static func matches(_ path: String, in ignored: [String]) -> Bool {
        ignored.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}

/// Growth of one tool over a day and a week.
public struct ToolGrowth: Codable, Sendable, Hashable {
    public var tool: String
    public var currentBytes: Int64
    public var dayDelta: Int64?
    public var dayPeriodDays: Double?
    public var weekDelta: Int64?
    public var weekPeriodDays: Double?
}

public enum GrowthCalculator {
    /// For each tool in the latest summary: change versus the newest snapshot at least a day
    /// (a week) old; if none is that old, versus the oldest one, with the real period reported.
    public static func growth(history: [SnapshotSummary]) -> [ToolGrowth] {
        let sorted = history.sorted { $0.date < $1.date }
        guard let latest = sorted.last else { return [] }
        let older = sorted.dropLast()
        func baseline(_ seconds: TimeInterval) -> SnapshotSummary? {
            older.last { latest.date.timeIntervalSince($0.date) >= seconds } ?? older.first
        }
        let day = baseline(86_400)
        let week = baseline(7 * 86_400)
        return latest.tools.map { tool, bytes in
            func delta(_ b: SnapshotSummary?) -> (Int64?, Double?) {
                guard let b else { return (nil, nil) }
                return (bytes - (b.tools[tool] ?? 0), latest.date.timeIntervalSince(b.date) / 86_400)
            }
            let (dd, dp) = delta(day)
            let (wd, wp) = delta(week)
            return ToolGrowth(tool: tool, currentBytes: bytes, dayDelta: dd, dayPeriodDays: dp,
                              weekDelta: wd, weekPeriodDays: wp)
        }.sorted { $0.currentBytes != $1.currentBytes ? $0.currentBytes > $1.currentBytes : $0.tool < $1.tool }
    }
}

/// Short stable ids (FNV-1a 64-bit, hex) for paths and alerts.
public enum StableID {
    public static func make(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return String(String(h, radix: 16).suffix(10)).leftPad(10)
    }
}

extension String {
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}
