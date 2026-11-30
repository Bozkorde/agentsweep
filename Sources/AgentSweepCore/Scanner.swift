import Foundation

/// One measured root: a rule path, a stale worktree's node_modules, or a watch root.
public struct RootUsage: Codable, Sendable, Hashable {
    public var ruleID: String
    public var tool: String
    public var kind: ResidueKind
    public var safety: CleanupSafety
    public var path: String
    public var bytes: Int64
    public var fileCount: Int
    public var children: [ChildUsage]
    public var bigFiles: [FileUsage]
    public var latestModification: Date?
    /// Why a discovered item is listed (e.g. "branch feature no longer exists").
    public var reason: String?
    /// Watch roots are only checked for fast growth; they are not part of tool totals.
    public var isWatchRoot: Bool
}

public struct ToolUsage: Codable, Sendable, Hashable {
    public var tool: String
    public var bytes: Int64
}

public struct ScanResult: Codable, Sendable {
    public var date: Date
    public var home: String
    public var roots: [RootUsage]
    /// Per-tool totals (hard links and nested roots counted once), largest first.
    public var tools: [ToolUsage]
    /// All tools together, without watch roots.
    public var totalBytes: Int64
    public var issues: [ScanIssue]
    public var durationSeconds: Double

    /// Largest direct children over all tool roots.
    public func topItems(_ n: Int = 10) -> [(path: String, tool: String, bytes: Int64)] {
        var items: [(String, String, Int64)] = []
        for r in roots where !r.isWatchRoot {
            if r.children.isEmpty { items.append((r.path, r.tool, r.bytes)) }
            for c in r.children { items.append((r.path + "/" + c.name, r.tool, c.bytes)) }
        }
        return items.sorted { $0.2 > $1.2 }.prefix(n).map { (path: $0.0, tool: $0.1, bytes: $0.2) }
    }
}

public struct ScanOptions: Sendable {
    public var bigFileThreshold: Int64
    public var now: Date
    public var maxConcurrency: Int

    public init(bigFileThreshold: Int64 = 256 * 1024 * 1024, now: Date = Date(),
                maxConcurrency: Int = ProcessInfo.processInfo.activeProcessorCount) {
        self.bigFileThreshold = bigFileThreshold; self.now = now; self.maxConcurrency = max(1, maxConcurrency)
    }
}

/// Measures every rule path, stale worktree node_modules and watch root under a home.
public struct Scanner: Sendable {
    public let home: HomeContext
    public let rules: RuleSet
    public let options: ScanOptions

    public init(home: HomeContext, rules: RuleSet, options: ScanOptions = ScanOptions()) {
        self.home = home; self.rules = rules; self.options = options
    }

    struct Job: Sendable {
        var ruleID: String, tool: String, kind: ResidueKind, safety: CleanupSafety
        var path: String, reason: String?, isWatch: Bool
    }

    func jobs() -> [Job] {
        var jobs: [Job] = []
        var seen = Set<String>()
        for rule in rules.rules {
            for pattern in rule.paths {
                for path in home.expand(pattern) where seen.insert(path).inserted {
                    jobs.append(Job(ruleID: rule.id, tool: rule.tool, kind: rule.kind, safety: rule.safety,
                                    path: path, reason: nil, isWatch: false))
                }
            }
        }
        for d in rules.worktreeDiscovery {
            let roots = d.roots.flatMap { home.expand($0) }
            for wt in WorktreeScanner.find(roots: roots, maxDepth: d.maxDepth, staleDays: d.staleDays, now: options.now) {
                guard let nm = wt.nodeModules, let reason = wt.staleness.reason, seen.insert(nm).inserted else { continue }
                jobs.append(Job(ruleID: d.id, tool: d.tool, kind: .worktrees, safety: d.safety,
                                path: nm, reason: reason, isWatch: false))
            }
        }
        for pattern in rules.watchRoots {
            for path in home.expand(pattern) {
                // /tmp is a symlink on macOS: watch what it points to.
                let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                guard seen.insert(real).inserted else { continue }
                jobs.append(Job(ruleID: "watch", tool: "Watched folders", kind: .watch, safety: .never,
                                path: real, reason: nil, isWatch: true))
            }
        }
        return jobs
    }

    public func scan() -> ScanResult {
        let started = Date()
        let jobs = self.jobs()
        let results = ResultBox(count: jobs.count)
        let threshold = options.bigFileThreshold
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = options.maxConcurrency
        for (i, job) in jobs.enumerated() {
            queue.addOperation {
                results.set(i, DiskUsage.measure(job.path, bigFileThreshold: threshold))
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        let measurements = results.values()

        var roots: [RootUsage] = []
        var issues: [ScanIssue] = []
        var byTool: [String: [Measurement]] = [:]
        var allTool: [Measurement] = []
        for (job, m) in zip(jobs, measurements) {
            issues.append(contentsOf: m.issues)
            guard m.exists else { continue }
            roots.append(RootUsage(ruleID: job.ruleID, tool: job.tool, kind: job.kind, safety: job.safety,
                                   path: job.path, bytes: m.bytes, fileCount: m.fileCount, children: m.children,
                                   bigFiles: m.bigFiles, latestModification: m.latestModification,
                                   reason: job.reason, isWatchRoot: job.isWatch))
            if !job.isWatch {
                byTool[job.tool, default: []].append(m)
                allTool.append(m)
            }
        }
        let tools = byTool.map { ToolUsage(tool: $0.key, bytes: DiskUsage.combinedBytes($0.value)) }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.tool < $1.tool }
        return ScanResult(date: options.now, home: home.home.path, roots: roots, tools: tools,
                          totalBytes: DiskUsage.combinedBytes(allTool), issues: issues,
                          durationSeconds: Date().timeIntervalSince(started))
    }
}

/// Thread-safe slot array for concurrent measurements.
final class ResultBox: @unchecked Sendable {
    private var slots: [Measurement?]
    private let lock = NSLock()
    init(count: Int) { slots = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ m: Measurement) { lock.lock(); slots[i] = m; lock.unlock() }
    func values() -> [Measurement] { lock.lock(); defer { lock.unlock() }; return slots.map { $0! } }
}
