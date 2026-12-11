import AgentSweepCore
import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var scan: ScanResult?
    @Published private(set) var growth: [String: ToolGrowth] = [:]
    @Published private(set) var alerts: [GrowthAlert] = []
    @Published private(set) var plan = CleanupPlan(items: [])
    @Published private(set) var isScanning = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastOutcomes: [CleanupOutcome] = []
    /// Paths excluded from fast-growth alerts (stored in `ignored.json` next to the snapshots).
    @Published private(set) var ignored: [String] = []

    let engine: AgentSweepEngine?
    let scanInterval: TimeInterval
    private var timerTask: Task<Void, Never>?
    private let notifier = Notifier()

    /// `AGENTSWEEP_HOME` scans a fake home instead of the real one (for demos and screenshots).
    init(environment: [String: String] = ProcessInfo.processInfo.environment, scanInterval: TimeInterval = 6 * 3600) {
        self.scanInterval = scanInterval
        let home = environment["AGENTSWEEP_HOME"].map(HomeContext.custom(path:)) ?? .real()
        do {
            engine = AgentSweepEngine(home: home, rules: try RulesLoader.loadDefault(environment: environment))
        } catch {
            engine = nil
            lastError = String(describing: error)
        }
        if let engine {
            alerts = ((try? engine.store.alerts()) ?? []).reversed()
            ignored = (try? engine.store.ignoredPaths()) ?? []
        }
    }

    var home: HomeContext? { engine?.home }

    /// Alerts from the last 7 days that are not ignored, newest first.
    var recentAlerts: [GrowthAlert] {
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        return alerts.filter { $0.detectedAt >= cutoff && !IgnoreList.matches($0.path, in: ignored) }
    }

    /// Stops alerting about `path` (and everything inside it). The file itself is not touched.
    func ignore(_ path: String) {
        guard let engine else { return }
        do { ignored = try engine.store.ignore(path) } catch { lastError = String(describing: error) }
    }

    func stopIgnoring(_ path: String) {
        guard let engine else { return }
        do { ignored = try engine.store.unignore(path) } catch { lastError = String(describing: error) }
    }

    /// Selects the item in Finder; if it is gone, opens the nearest folder that still exists.
    func revealInFinder(_ path: String) {
        var p = path
        while !FileManager.default.fileExists(atPath: p), p != "/" { p = (p as NSString).deletingLastPathComponent }
        if p == path {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: p, isDirectory: true))
        }
    }

    /// Opens the Trash that cleanup moved items to (the fake home's `.Trash` with AGENTSWEEP_HOME).
    func openTrash() {
        guard let url = home?.trashURL else { return }
        NSWorkspace.shared.open(url)
    }

    func clearOutcomes() { lastOutcomes = [] }

    func start() {
        guard timerTask == nil else { return }
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanNow()
                let interval = self?.scanInterval ?? 6 * 3600
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func scanNow(save: Bool = true) async {
        guard let engine, !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            let report = try await Task.detached(priority: .utility) { try engine.scanAndRecord(save: save) }.value
            apply(report)
            if !report.newAlerts.isEmpty {
                alerts = ((try? engine.store.alerts()) ?? []).reversed()
                notifier.notify(report.newAlerts, home: engine.home)
            }
            lastError = nil
        } catch {
            lastError = String(describing: error)
        }
    }

    /// Synchronous scan for rendering screenshots.
    func scanForRender() {
        guard let engine else { return }
        if let report = try? engine.scanAndRecord(save: false) { apply(report) }
    }

    private func apply(_ report: AgentSweepEngine.Report) {
        scan = report.scan
        growth = Dictionary(uniqueKeysWithValues: report.growth.map { ($0.tool, $0) })
        if let engine { plan = engine.plan(for: report.scan) }
    }

    /// Re-scans, then moves exactly the confirmed items to the Trash (each re-checked by Core).
    func moveToTrash(_ ids: Set<String>) async {
        guard let engine, !ids.isEmpty else { return }
        let outcomes = await Task.detached(priority: .userInitiated) { () -> [CleanupOutcome] in
            let fresh = engine.scan()
            return engine.executor().execute(engine.plan(for: fresh), confirmedIDs: ids, dryRun: false)
                .filter { ids.contains($0.id) }
        }.value
        let missing = ids.subtracting(outcomes.map(\.id))
        lastOutcomes = outcomes + missing.map {
            CleanupOutcome(id: $0, path: "", bytes: 0, status: .refused, detail: "no longer in the cleanup list")
        }
        await scanNow(save: false)
    }
}
