import AgentSweepCore
import Foundation
import XCTest

final class CleanupTests: XCTestCase {
    var home: FakeHome!
    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home.remove() }

    let old = Date().addingTimeInterval(-30 * 86_400)

    func makeResidue() throws {
        try home.file("Library/Developer/Xcode/DerivedData/App-abc/Build/main.o", kib: 512)
        try home.file(".claude/projects/-work-app/session.jsonl", kib: 128)   // review: never offered
        try home.file(".claude/shell-snapshots/old.sh", kib: 8, modified: old)
        try home.file(".claude/shell-snapshots/new.sh", kib: 8)               // too new
    }

    func plan(_ set: RuleSet) -> CleanupPlan {
        CleanupPlanner.plan(scan: Scanner(home: home.context, rules: set).scan(), rules: set)
    }

    func testPlannerOffersOnlySafeAndOldEnoughItems() throws {
        try makeResidue()
        let p = plan(try bundledRules())
        XCTAssertEqual(Set(p.items.map(\.path)), [home.abs("Library/Developer/Xcode/DerivedData/App-abc"),
                                                  home.abs(".claude/shell-snapshots/old.sh")])
    }

    func testRefusesWithoutConfirmation() throws {
        try makeResidue()
        let set = try bundledRules()
        let trash = DirectoryTrasher(directory: home.url.appendingPathComponent(".Trash"))
        let exec = CleanupExecutor(home: home.context, rules: set, trasher: trash)
        let p = plan(set)
        XCTAssertFalse(p.items.isEmpty)

        let dry = exec.execute(p)  // default: dry run, nothing confirmed
        XCTAssertTrue(dry.allSatisfy { $0.status == .dryRun })
        let unconfirmed = exec.execute(p, confirmedIDs: [], dryRun: false)
        XCTAssertTrue(unconfirmed.allSatisfy { $0.status == .notConfirmed })
        let confirmedDry = exec.execute(p, confirmedIDs: Set(p.items.map(\.id)))  // confirmed but still dry run
        XCTAssertTrue(confirmedDry.allSatisfy { $0.status == .dryRun })

        XCTAssertTrue(home.exists("Library/Developer/Xcode/DerivedData/App-abc"))
        XCTAssertTrue(home.exists(".claude/shell-snapshots/old.sh"))
        XCTAssertFalse(home.exists(".Trash"))
    }

    func testConfirmedItemGoesToFixtureTrash() throws {
        try makeResidue()
        let set = try bundledRules()
        let exec = CleanupExecutor(home: home.context, rules: set,
                                   trasher: DirectoryTrasher(directory: home.url.appendingPathComponent(".Trash")))
        let p = plan(set)
        let target = try XCTUnwrap(p.items.first { $0.path.hasSuffix("DerivedData/App-abc") })
        let out = exec.execute(p, confirmedIDs: [target.id], dryRun: false)

        XCTAssertEqual(out.first { $0.id == target.id }?.status, .trashed)
        XCTAssertEqual(out.filter { $0.status == .trashed }.count, 1, "only the confirmed item moves")
        XCTAssertFalse(home.exists("Library/Developer/Xcode/DerivedData/App-abc"))
        XCTAssertTrue(home.exists(".Trash/App-abc/Build/main.o"), "moved to the fixture Trash, not deleted")
        XCTAssertTrue(home.exists(".claude/shell-snapshots/old.sh"))
    }

    func testDefaultTrasherForFakeHomeIsItsOwnTrash() throws {
        let t = try XCTUnwrap(home.context.defaultTrasher() as? DirectoryTrasher)
        XCTAssertEqual(t.directory.path, home.abs(".Trash"))
    }

    func testTrashNameCollision() throws {
        try home.file("a/x.log", kib: 4)
        try home.file("b/x.log", kib: 4)
        let t = DirectoryTrasher(directory: home.url.appendingPathComponent(".Trash"))
        _ = try t.trash(URL(fileURLWithPath: home.abs("a/x.log")))
        let second = try t.trash(URL(fileURLWithPath: home.abs("b/x.log")))
        XCTAssertEqual(second?.lastPathComponent, "x.log 2")
        XCTAssertTrue(home.exists(".Trash/x.log"))
    }

    func testRefusesReviewRuleItemEvenIfConfirmed() throws {
        try makeResidue()
        let set = try bundledRules()
        let p = home.abs(".claude/projects/-work-app")
        let forged = CleanupItem(id: StableID.make(p), ruleID: "claude-code.projects", tool: "Claude Code",
                                 kind: .sessions, path: p, root: home.abs(".claude/projects"), bytes: 1,
                                 latestModification: nil, reason: nil)
        let exec = CleanupExecutor(home: home.context, rules: set,
                                   trasher: DirectoryTrasher(directory: home.url.appendingPathComponent(".Trash")))
        let out = exec.execute(CleanupPlan(items: [forged]), confirmedIDs: [forged.id], dryRun: false)
        XCTAssertEqual(out.first?.status, .refused)
        XCTAssertTrue(home.exists(".claude/projects/-work-app/session.jsonl"))
    }

    func testRefusesPathOutsideHomeOrRule() throws {
        let other = try FakeHome()
        defer { other.remove() }
        try other.file("victim/data.bin", kib: 4)
        try home.dir("Library/Developer/Xcode/DerivedData")
        let set = try bundledRules()
        let exec = CleanupExecutor(home: home.context, rules: set,
                                   trasher: DirectoryTrasher(directory: home.url.appendingPathComponent(".Trash")))
        let outside = other.abs("victim")
        let item1 = CleanupItem(id: StableID.make(outside), ruleID: "xcode.derived-data", tool: "Xcode", kind: .build,
                                path: outside, root: home.abs("Library/Developer/Xcode/DerivedData"), bytes: 1,
                                latestModification: nil, reason: nil)
        // An escape through a symlink inside a safe folder.
        try home.symlink("Library/Developer/Xcode/DerivedData/escape", to: outside)
        let viaLink = home.abs("Library/Developer/Xcode/DerivedData/escape/data.bin")
        let item2 = CleanupItem(id: StableID.make(viaLink), ruleID: "xcode.derived-data", tool: "Xcode", kind: .build,
                                path: viaLink, root: home.abs("Library/Developer/Xcode/DerivedData"), bytes: 1,
                                latestModification: nil, reason: nil)
        let out = exec.execute(CleanupPlan(items: [item1, item2]), confirmedIDs: [item1.id, item2.id], dryRun: false)
        XCTAssertEqual(out.map(\.status), [.refused, .refused], "\(out)")
        XCTAssertTrue(other.exists("victim/data.bin"))
    }

    func testRefusesTamperedID() throws {
        try makeResidue()
        let set = try bundledRules()
        var p = plan(set)
        p.items[0].path = home.abs(".claude/projects")
        let exec = CleanupExecutor(home: home.context, rules: set,
                                   trasher: DirectoryTrasher(directory: home.url.appendingPathComponent(".Trash")))
        let out = exec.execute(p, confirmedIDs: [p.items[0].id], dryRun: false)
        XCTAssertEqual(out[0].status, .refused)
        XCTAssertTrue(home.exists(".claude/projects"))
    }

    func testStaleWorktreeNodeModulesCleanup() throws {
        try home.worktree(repo: "code/app", worktree: "orca/workspaces/app/gone", branch: "gone", branchExists: false)
        try home.file("orca/workspaces/app/gone/node_modules/pkg/index.js", kib: 128)
        let set = try bundledRules()
        let p = plan(set)
        let item = try XCTUnwrap(p.items.first { $0.path.hasSuffix("gone/node_modules") })
        let exec = CleanupExecutor(home: home.context, rules: set,
                                   trasher: DirectoryTrasher(directory: home.url.appendingPathComponent(".Trash")))
        // If the branch comes back before cleanup, the item is refused.
        try home.text("code/app/.git/refs/heads/gone", String(repeating: "3", count: 40) + "\n")
        XCTAssertEqual(exec.execute(p, confirmedIDs: [item.id], dryRun: false).first { $0.id == item.id }?.status, .refused)
        try FileManager.default.removeItem(atPath: home.abs("code/app/.git/refs/heads/gone"))
        XCTAssertEqual(exec.execute(p, confirmedIDs: [item.id], dryRun: false).first { $0.id == item.id }?.status, .trashed)
        XCTAssertTrue(home.exists(".Trash/node_modules/pkg/index.js"))
    }
}
