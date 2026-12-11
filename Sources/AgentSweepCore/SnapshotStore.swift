import Foundation

/// Local JSON store (default `<home>/Library/Application Support/AgentSweep`).
/// Files are overwritten in place; nothing is ever deleted.
public struct SnapshotStore: Sendable {
    public let directory: URL
    public var maxHistory = 2000
    public var maxAlerts = 200

    public init(directory: URL) { self.directory = directory }

    var historyURL: URL { directory.appendingPathComponent("history.json") }
    var nodesURL: URL { directory.appendingPathComponent("nodes-latest.json") }
    var alertsURL: URL { directory.appendingPathComponent("alerts.json") }
    var ignoredURL: URL { directory.appendingPathComponent("ignored.json") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder.decode(T.self, from: Data(contentsOf: url))
    }

    func write<T: Encodable>(_ value: T, _ url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(value).write(to: url, options: .atomic)
    }

    public func history() throws -> [SnapshotSummary] { try read([SnapshotSummary].self, historyURL) ?? [] }
    public func latestNodes() throws -> NodeSnapshot? { try read(NodeSnapshot.self, nodesURL) }
    public func alerts() throws -> [GrowthAlert] { try read([GrowthAlert].self, alertsURL) ?? [] }

    /// Paths excluded from fast-growth alerts (`ignored.json`), sorted. Only the list is
    /// changed; the files themselves are never touched.
    public func ignoredPaths() throws -> [String] { try read([String].self, ignoredURL) ?? [] }

    @discardableResult
    public func ignore(_ path: String) throws -> [String] {
        var list = try ignoredPaths()
        guard !list.contains(path) else { return list }
        list.append(path)
        list.sort()
        try write(list, ignoredURL)
        return list
    }

    @discardableResult
    public func unignore(_ path: String) throws -> [String] {
        let list = try ignoredPaths().filter { $0 != path }
        try write(list, ignoredURL)
        return list
    }

    /// Records a scan: appends its totals, compares its nodes with the previous scan,
    /// stores new alerts, and replaces the latest node map. Returns the new alerts.
    @discardableResult
    public func record(_ scan: ScanResult, thresholds: AlertThresholds = AlertThresholds()) throws -> [GrowthAlert] {
        let current = NodeSnapshot(scan: scan)
        var newAlerts: [GrowthAlert] = []
        if let previous = try latestNodes(), previous.date < current.date {
            newAlerts = GrowthDetector.alerts(previous: previous, current: current, thresholds: thresholds,
                                              ignoring: try ignoredPaths())
        }
        var hist = try history()
        hist.append(SnapshotSummary(date: scan.date,
                                    tools: Dictionary(uniqueKeysWithValues: scan.tools.map { ($0.tool, $0.bytes) }),
                                    totalBytes: scan.totalBytes))
        if hist.count > maxHistory { hist = Array(hist.suffix(maxHistory)) }
        try write(hist, historyURL)
        if !newAlerts.isEmpty {
            var all = try alerts()
            all.append(contentsOf: newAlerts)
            if all.count > maxAlerts { all = Array(all.suffix(maxAlerts)) }
            try write(all, alertsURL)
        }
        try write(current, nodesURL)
        return newAlerts
    }
}
