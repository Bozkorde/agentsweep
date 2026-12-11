import Foundation

/// Something that can be moved to the Trash. Never deletes permanently.
public struct CleanupItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var ruleID: String
    public var tool: String
    public var kind: ResidueKind
    public var path: String
    /// The rule root this item belongs to (the item itself, or its parent for `children` rules).
    public var root: String
    public var bytes: Int64
    public var latestModification: Date?
    public var reason: String?

    public init(id: String, ruleID: String, tool: String, kind: ResidueKind, path: String, root: String,
                bytes: Int64, latestModification: Date?, reason: String?) {
        self.id = id; self.ruleID = ruleID; self.tool = tool; self.kind = kind; self.path = path
        self.root = root; self.bytes = bytes; self.latestModification = latestModification; self.reason = reason
    }
}

public struct CleanupPlan: Codable, Sendable {
    public var items: [CleanupItem]
    public init(items: [CleanupItem]) { self.items = items }
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    public var allIDs: Set<String> { Set(items.map(\.id)) }

    /// Count and size of the plan's items whose ids are in `ids` (unknown ids are ignored).
    public func selection(_ ids: Set<String>) -> (count: Int, bytes: Int64) {
        let picked = items.filter { ids.contains($0.id) }
        return (picked.count, picked.reduce(0) { $0 + $1.bytes })
    }
}

/// What a cleanup run did: items moved to the Trash, and the ones that were not.
public struct CleanupSummary: Sendable, Equatable {
    public var movedCount: Int
    public var movedBytes: Int64
    public var notMoved: [CleanupOutcome]

    public init(_ outcomes: [CleanupOutcome]) {
        let moved = outcomes.filter { $0.status == .trashed }
        movedCount = moved.count
        movedBytes = moved.reduce(0) { $0 + $1.bytes }
        notMoved = outcomes.filter { $0.status != .trashed }
    }
}

/// Builds the cleanup list from a scan: only `safe` rules, only items with data,
/// and for `children` rules only children older than the rule's `minAgeDays`.
public enum CleanupPlanner {
    public static func plan(scan: ScanResult, rules: RuleSet, now: Date = Date()) -> CleanupPlan {
        var items: [CleanupItem] = []
        var seen = Set<String>()
        func add(_ item: CleanupItem) {
            guard item.bytes > 0, seen.insert(item.path).inserted else { return }
            items.append(item)
        }
        for root in scan.roots where !root.isWatchRoot {
            guard rules.safety(ofRuleID: root.ruleID) == .safe, root.safety == .safe else { continue }
            if let rule = rules.rule(id: root.ruleID), rule.cleanupUnit == .children {
                let minAge = TimeInterval(rule.minAgeDays ?? 0) * 86_400
                for c in root.children where now.timeIntervalSince(c.latestModification) >= minAge {
                    let p = root.path + "/" + c.name
                    add(CleanupItem(id: StableID.make(p), ruleID: root.ruleID, tool: root.tool, kind: root.kind,
                                    path: p, root: root.path, bytes: c.bytes, latestModification: c.latestModification,
                                    reason: rule.minAgeDays.map { "not modified for \($0)+ days" }))
                }
            } else {
                add(CleanupItem(id: StableID.make(root.path), ruleID: root.ruleID, tool: root.tool, kind: root.kind,
                                path: root.path, root: root.path, bytes: root.bytes,
                                latestModification: root.latestModification, reason: root.reason))
            }
        }
        return CleanupPlan(items: items.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.path < $1.path })
    }
}

/// Moves a file or folder to a Trash.
public protocol Trasher: Sendable {
    /// Returns where the item ended up, when known.
    func trash(_ url: URL) throws -> URL?
}

/// The macOS Trash via `FileManager.trashItem` (items can be put back from Finder).
public struct SystemTrasher: Trasher {
    public init() {}
    public func trash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}

/// A Trash folder of a fake home (`<home>/.Trash`). Used for `--home` and tests so the real Trash is never touched.
public struct DirectoryTrasher: Trasher {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    public func trash(_ url: URL) throws -> URL? {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = url.lastPathComponent
        var target = directory.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: target.path) || (try? fm.destinationOfSymbolicLink(atPath: target.path)) != nil {
            target = directory.appendingPathComponent("\(name) \(n)")
            n += 1
        }
        try fm.moveItem(at: url, to: target)
        return target
    }
}

public struct CleanupOutcome: Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable {
        case dryRun = "dry-run"
        case trashed
        case notConfirmed = "not-confirmed"
        case refused
        case failed
    }
    public var id: String
    public var path: String
    public var bytes: Int64
    public var status: Status
    public var detail: String?

    public init(id: String, path: String, bytes: Int64, status: Status, detail: String?) {
        self.id = id; self.path = path; self.bytes = bytes; self.status = status; self.detail = detail
    }
}

/// Executes a cleanup plan. Dry run unless told otherwise; even then only items whose ids
/// were confirmed one by one are touched, and each is re-checked before it is moved to the Trash.
public struct CleanupExecutor: Sendable {
    public let home: HomeContext
    public let rules: RuleSet
    public let trasher: Trasher

    public init(home: HomeContext, rules: RuleSet, trasher: Trasher) {
        self.home = home; self.rules = rules; self.trasher = trasher
    }

    public func execute(_ plan: CleanupPlan, confirmedIDs: Set<String> = [], dryRun: Bool = true) -> [CleanupOutcome] {
        plan.items.map { item in
            func out(_ s: CleanupOutcome.Status, _ d: String? = nil) -> CleanupOutcome {
                CleanupOutcome(id: item.id, path: item.path, bytes: item.bytes, status: s, detail: d)
            }
            guard confirmedIDs.contains(item.id) else { return out(dryRun ? .dryRun : .notConfirmed) }
            if let why = refusal(item) { return out(.refused, why) }
            if dryRun { return out(.dryRun, "confirmed; dry run") }
            do {
                let dest = try trasher.trash(URL(fileURLWithPath: item.path))
                return out(.trashed, dest.map { home.display($0.path) })
            } catch {
                return out(.failed, error.localizedDescription)
            }
        }
    }

    /// Why an item must not be moved, or nil when it is fine.
    func refusal(_ item: CleanupItem) -> String? {
        guard item.id == StableID.make(item.path) else { return "id does not match path" }
        guard rules.safety(ofRuleID: item.ruleID) == .safe else { return "rule \(item.ruleID) is not marked safe" }
        var st = stat()
        guard lstat(item.path, &st) == 0 else { return "no longer exists" }
        let realHome = home.home.resolvingSymlinksInPath().path
        let realItem = URL(fileURLWithPath: item.path).resolvingSymlinksInPath().path
        let realRoot = URL(fileURLWithPath: item.root).resolvingSymlinksInPath().path
        guard realItem.hasPrefix(realHome + "/"), realItem != realHome else { return "outside the home folder" }
        guard realItem == realRoot || realItem.hasPrefix(realRoot + "/") else { return "outside its rule folder" }
        // The root must still be one this rule matches today.
        if let rule = rules.rule(id: item.ruleID) {
            let roots = rule.paths.flatMap { home.expand($0) }
            guard roots.contains(item.root) else { return "rule \(rule.id) no longer matches \(home.display(item.root))" }
            if rule.cleanupUnit == .children, item.path == item.root { return "rule cleans children, not the folder itself" }
        } else if let d = rules.discovery(id: item.ruleID) {
            guard (item.path as NSString).lastPathComponent == "node_modules" else { return "not a node_modules folder" }
            let roots = d.roots.flatMap { home.expand($0) }
            guard roots.contains(where: { item.path.hasPrefix($0 + "/") }) else { return "outside the worktree roots" }
            let worktree = (item.path as NSString).deletingLastPathComponent
            let info = WorktreeScanner.inspect(worktree: worktree, gitFile: worktree + "/.git",
                                               staleDays: d.staleDays, now: Date())
            guard info.staleness != .fresh else { return "worktree is no longer stale" }
        }
        return nil
    }
}
