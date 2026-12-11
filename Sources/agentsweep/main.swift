import AgentSweepCore
import Foundation

let usage = """
agentsweep — disk residue of AI coding agents (read-only unless you confirm a cleanup)

USAGE
  agentsweep scan    [--home PATH] [--json] [--no-save] [--top N]
  agentsweep growth  [--home PATH] [--json]
  agentsweep alerts  [--home PATH] [--json]
  agentsweep clean   [--home PATH] [--json] [--dry-run]
  agentsweep clean   [--home PATH] [--json] --confirm ID[,ID...]
  agentsweep rules   [--json]

OPTIONS
  --home PATH          Scan this folder as the home (default: your home). With a home other
                       than your own, absolute watch folders (/tmp, ...) are skipped and
                       cleanup moves items to PATH/.Trash.
  --store PATH         Snapshot folder (default: HOME/Library/Application Support/AgentSweep).
  --rules PATH         Use this rules file instead of the bundled agents.json.
  --threshold-gb-day N Fast-growth alert threshold in GB per day (default 1).
  --json               Machine-readable output.
  --no-save            Scan without recording a snapshot.
  --confirm IDS        Move exactly these cleanup items (ids from `clean --dry-run`) to the Trash.

Cleanup never deletes: confirmed items go to the Trash and can be put back from Finder.
"""

struct Options {
    var command = ""
    var home: String?
    var store: String?
    var rules: String?
    var json = false
    var save = true
    var top = 10
    var dryRun = false
    var confirm: [String] = []
    var thresholdGBPerDay: Double = 1
}

enum CLIError: Error, CustomStringConvertible {
    case usage(String)
    var description: String { if case .usage(let m) = self { return m }; return "" }
}

func parse(_ args: [String]) throws -> Options {
    var o = Options()
    var it = args.makeIterator()
    guard let cmd = it.next() else { throw CLIError.usage("missing command") }
    o.command = cmd
    func value(_ flag: String) throws -> String {
        guard let v = it.next(), !v.hasPrefix("--") else { throw CLIError.usage("\(flag) needs a value") }
        return v
    }
    while let a = it.next() {
        switch a {
        case "--home": o.home = try value(a)
        case "--store": o.store = try value(a)
        case "--rules": o.rules = try value(a)
        case "--json": o.json = true
        case "--no-save": o.save = false
        case "--dry-run": o.dryRun = true
        case "--top":
            guard let n = Int(try value(a)), n >= 0 else { throw CLIError.usage("--top needs a number") }
            o.top = n
        case "--threshold-gb-day":
            guard let n = Double(try value(a)), n > 0 else { throw CLIError.usage("--threshold-gb-day needs a positive number") }
            o.thresholdGBPerDay = n
        case "--confirm":
            o.confirm += try value(a).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        case "-h", "--help": o.command = "help"
        default: throw CLIError.usage("unknown option \(a)")
        }
    }
    if o.command == "clean", o.dryRun, !o.confirm.isEmpty {
        throw CLIError.usage("use either --dry-run or --confirm")
    }
    return o
}

func makeEngine(_ o: Options) throws -> AgentSweepEngine {
    let home = o.home.map(HomeContext.custom(path:)) ?? .real()
    let rules = try o.rules.map { try RulesLoader.load(from: URL(fileURLWithPath: $0)) } ?? RulesLoader.loadDefault()
    let store = o.store.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    return AgentSweepEngine(home: home, rules: rules, storeDirectory: store,
                            thresholds: AlertThresholds(bytesPerDay: o.thresholdGBPerDay * 1_073_741_824))
}

let jsonEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return e
}()

func printJSON<T: Encodable>(_ v: T) throws {
    print(String(decoding: try jsonEncoder.encode(v), as: UTF8.self))
}

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
func lpad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
func kib(_ b: Int64) -> String { String(b / 1024) }

func growthText(_ g: ToolGrowth?) -> String {
    guard let g, let d = g.weekDelta, let p = g.weekPeriodDays else { return "–" }
    let period = p >= 6.5 ? "7d" : String(format: "%.1fd", p)
    return "\(Format.signed(d)) / \(period)"
}

func printAlerts(_ alerts: [GrowthAlert], home: HomeContext) {
    for a in alerts {
        let rate = Format.bytes(Int64(a.bytesPerDay))
        print("  ! \(home.display(a.path))  \(Format.signed(a.grownBytes)) since \(a.since.formatted(date: .abbreviated, time: .shortened))  (\(rate)/day)  id \(a.id)")
    }
}

struct ScanJSON: Encodable {
    var scan: ScanResult
    var growth: [ToolGrowth]
    var newAlerts: [GrowthAlert]
}

func runScan(_ o: Options) throws {
    let engine = try makeEngine(o)
    let report = try engine.scanAndRecord(save: o.save)
    if o.json { return try printJSON(ScanJSON(scan: report.scan, growth: report.growth, newAlerts: report.newAlerts)) }
    let home = engine.home
    let scan = report.scan
    print("AgentSweep scan of \(home.isRealHome ? "~" : home.home.path)  (\(String(format: "%.1f", scan.durationSeconds)) s)")
    print("")
    print(pad("TOOL", 20) + lpad("KIB", 14) + lpad("SIZE", 11) + "   WEEKLY GROWTH")
    let byTool = Dictionary(uniqueKeysWithValues: report.growth.map { ($0.tool, $0) })
    for t in scan.tools {
        print(pad(t.tool, 20) + lpad(kib(t.bytes), 14) + lpad(Format.bytes(t.bytes), 11) + "   " + growthText(byTool[t.tool]))
    }
    print(pad("TOTAL", 20) + lpad(kib(scan.totalBytes), 14) + lpad(Format.bytes(scan.totalBytes), 11))
    let top = scan.topItems(o.top)
    if !top.isEmpty {
        print("\nTOP ITEMS")
        for i in top { print("  " + lpad(Format.bytes(i.bytes), 10) + "  " + pad(i.tool, 18) + home.display(i.path)) }
    }
    let watched = scan.roots.filter(\.isWatchRoot)
    if !watched.isEmpty {
        print("\nWATCHED FOLDERS (fast-growth check only)")
        for w in watched { print("  " + lpad(Format.bytes(w.bytes), 10) + "  " + home.display(w.path)) }
    }
    if !report.newAlerts.isEmpty {
        print("\nFAST-GROWTH ALERTS")
        printAlerts(report.newAlerts, home: home)
    }
    if !scan.issues.isEmpty {
        print("\n\(scan.issues.count) path(s) could not be read (permissions); first ones:")
        for i in scan.issues.prefix(5) { print("  \(home.display(i.path)): \(i.message)") }
    }
    if !o.save { print("\n(snapshot not saved)") }
}

func runGrowth(_ o: Options) throws {
    let engine = try makeEngine(o)
    let history = try engine.store.history()
    let growth = GrowthCalculator.growth(history: history)
    if o.json { return try printJSON(growth) }
    guard let last = history.last else { print("No snapshots yet. Run: agentsweep scan"); return }
    print("\(history.count) snapshot(s), latest \(last.date.formatted(date: .abbreviated, time: .shortened))\n")
    print(pad("TOOL", 20) + lpad("SIZE", 11) + lpad("DAY", 14) + lpad("WEEK", 14) + "  PERIOD")
    for g in growth {
        let day = g.dayDelta.map(Format.signed) ?? "–"
        let week = g.weekDelta.map(Format.signed) ?? "–"
        let period = g.weekPeriodDays.map { String(format: "%.1f d", $0) } ?? "–"
        print(pad(g.tool, 20) + lpad(Format.bytes(g.currentBytes), 11) + lpad(day, 14) + lpad(week, 14) + "  " + period)
    }
}

func runAlerts(_ o: Options) throws {
    let engine = try makeEngine(o)
    let ignored = try engine.store.ignoredPaths()
    let alerts = try engine.store.alerts().filter { !IgnoreList.matches($0.path, in: ignored) }
    if o.json { return try printJSON(alerts) }
    if alerts.isEmpty { print("No fast-growth alerts."); return }
    print("FAST-GROWTH ALERTS (threshold \(o.thresholdGBPerDay) GB/day at scan time)")
    printAlerts(alerts.reversed(), home: engine.home)
}

struct CleanJSON: Encodable {
    var dryRun: Bool
    var items: [CleanupItem]
    var outcomes: [CleanupOutcome]
}

func runClean(_ o: Options) throws -> Int32 {
    let engine = try makeEngine(o)
    let scan = engine.scan()
    let plan = engine.plan(for: scan)
    let home = engine.home
    let dryRun = o.confirm.isEmpty
    let outcomes = engine.executor().execute(plan, confirmedIDs: Set(o.confirm), dryRun: dryRun)
    let unknown = Set(o.confirm).subtracting(plan.items.map(\.id))
    if o.json {
        try printJSON(CleanJSON(dryRun: dryRun, items: plan.items, outcomes: outcomes))
        return unknown.isEmpty ? 0 : 1
    }
    if dryRun {
        if plan.items.isEmpty { print("Nothing safe to clean."); return 0 }
        print("DRY RUN — nothing was moved. Items from safe rules:\n")
        print(pad("ID", 12) + lpad("SIZE", 11) + "  " + pad("TOOL", 18) + "PATH")
        for i in plan.items {
            let why = i.reason.map { "  (\($0))" } ?? ""
            print(pad(i.id, 12) + lpad(Format.bytes(i.bytes), 11) + "  " + pad(i.tool, 18) + home.display(i.path) + why)
        }
        print("\nTotal \(Format.bytes(plan.totalBytes)) in \(plan.items.count) item(s).")
        print("To move items to the \(home.isRealHome ? "Trash" : "fake home's .Trash"): agentsweep clean\(o.home.map { " --home \($0)" } ?? "") --confirm ID,ID")
        return 0
    }
    var failures = 0
    for out in outcomes where out.status != .notConfirmed {
        let detail = out.detail.map { " — \($0)" } ?? ""
        print("\(pad(out.status.rawValue, 9)) \(out.id)  \(Format.bytes(out.bytes))  \(home.display(out.path))\(detail)")
        if out.status != .trashed { failures += 1 }
    }
    for id in unknown.sorted() {
        print("unknown   \(id)  — not in the current cleanup list (run clean --dry-run)")
        failures += 1
    }
    let freed = outcomes.filter { $0.status == .trashed }.reduce(Int64(0)) { $0 + $1.bytes }
    print("\nMoved \(Format.bytes(freed)) to the Trash. Empty the Trash to free the space.")
    return failures == 0 ? 0 : 1
}

func runRules(_ o: Options) throws {
    let rules = try o.rules.map { try RulesLoader.load(from: URL(fileURLWithPath: $0)) } ?? RulesLoader.loadDefault()
    if o.json { return try printJSON(rules) }
    for r in rules.rules {
        print("\(pad(r.id, 32)) \(pad(r.safety.rawValue, 7)) \(pad(r.kind.rawValue, 10)) \(r.paths.joined(separator: ", "))")
    }
    for d in rules.worktreeDiscovery {
        print("\(pad(d.id, 32)) \(pad(d.safety.rawValue, 7)) worktrees  node_modules in stale worktrees under \(d.roots.joined(separator: ", "))")
    }
    print("\nWatched for fast growth: \(rules.watchRoots.joined(separator: ", "))")
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    let o = try parse(args)
    switch o.command {
    case "scan": try runScan(o)
    case "growth": try runGrowth(o)
    case "alerts": try runAlerts(o)
    case "clean": exit(try runClean(o))
    case "rules": try runRules(o)
    case "help", "-h", "--help": print(usage)
    default: throw CLIError.usage("unknown command \(o.command)")
    }
} catch let e as CLIError {
    FileHandle.standardError.write(Data("error: \(e)\n\n\(usage)\n".utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
