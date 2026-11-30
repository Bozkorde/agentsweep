import AgentSweepCore
import Foundation
import XCTest

final class ScannerTests: XCTestCase {
    var home: FakeHome!

    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home.remove() }

    func buildAgentResidue() throws {
        try home.file(".claude/projects/-work-app/session-1.jsonl", kib: 300)
        try home.file(".claude/projects/-work-site/session-2.jsonl", kib: 200)
        try home.file(".claude/shell-snapshots/snapshot-1.sh", kib: 8)
        try home.file(".codex/sessions/2026/11/30/rollout-1.jsonl", kib: 512)
        try home.file(".codex/log/codex-tui.log", kib: 1024)
        try home.file("Library/Developer/Xcode/DerivedData/App-abc/Build/main.o", kib: 2048)
        try home.hardLink("Library/Developer/Xcode/DerivedData/App-abc/Build/main-link.o",
                          to: "Library/Developer/Xcode/DerivedData/App-abc/Build/main.o")
        try home.file("Library/Caches/Homebrew/downloads/pkg.tar.gz", kib: 1536)
        try home.file(".npm/_cacache/content-v2/x", kib: 1024)
        try home.file("Library/Logs/spoofdpi/spoofdpi.log", kib: 64)
    }

    func testToolSizesMatchDu() throws {
        try buildAgentResidue()
        let result = Scanner(home: home.context, rules: try bundledRules()).scan()
        let tools = Dictionary(uniqueKeysWithValues: result.tools.map { ($0.tool, $0.bytes) })
        XCTAssertEqual(tools["Claude Code"], try home.du([".claude/projects", ".claude/shell-snapshots"]))
        XCTAssertEqual(tools["Codex"], try home.du([".codex/sessions", ".codex/log"]))
        XCTAssertEqual(tools["Xcode"], try home.du(["Library/Developer/Xcode/DerivedData"]))
        XCTAssertEqual(tools["Homebrew"], try home.du(["Library/Caches/Homebrew"]))
        XCTAssertEqual(tools["npm"], try home.du([".npm/_cacache"]))
        XCTAssertNil(tools["Watched folders"], "watch roots are not a tool")
        XCTAssertTrue(result.issues.isEmpty, "\(result.issues)")
        XCTAssertEqual(result.totalBytes, result.tools.reduce(0) { $0 + $1.bytes })
    }

    func testHardLinksCountedOnce() throws {
        try home.file("d/a.bin", kib: 1024)
        try home.hardLink("d/b.bin", to: "d/a.bin")
        let m = DiskUsage.measure(home.abs("d"))
        XCTAssertEqual(m.bytes, try home.du(["d"]))
        XCTAssertLessThan(m.bytes, 2 * 1024 * 1024, "the second link must not add its size")
        XCTAssertEqual(m.fileCount, 1)
    }

    func testHardLinkSharedBetweenRootsCountedOnceInTotal() throws {
        try home.file("one/a.bin", kib: 1024)
        try home.dir("two")
        try home.hardLink("two/b.bin", to: "one/a.bin")
        let a = DiskUsage.measure(home.abs("one"))
        let b = DiskUsage.measure(home.abs("two"))
        XCTAssertEqual(DiskUsage.combinedBytes([a, b]), try home.du(["one", "two"]))
    }

    func testNestedRootsCountedOnce() throws {
        try home.file("outer/inner/a.bin", kib: 256)
        let outer = DiskUsage.measure(home.abs("outer"))
        let inner = DiskUsage.measure(home.abs("outer/inner"))
        XCTAssertEqual(DiskUsage.combinedBytes([outer, inner, inner]), outer.bytes)
    }

    func testSymlinksNotFollowed() throws {
        try home.file("elsewhere/big.bin", kib: 2048)
        try home.file("root/small.bin", kib: 4)
        try home.symlink("root/link", to: home.abs("elsewhere"))
        let m = DiskUsage.measure(home.abs("root"))
        XCTAssertLessThan(m.bytes, 1024 * 1024)
        XCTAssertEqual(m.bytes, try home.du(["root"]))
    }

    func testSymlinkedRootIsFollowed() throws {
        try home.file("real/a.bin", kib: 512)
        try home.symlink("alias", to: home.abs("real"))
        XCTAssertEqual(DiskUsage.measure(home.abs("alias")).bytes, try home.du(["real"]))
    }

    func testPermissionErrorsReportedNotFatal() throws {
        try home.file("root/locked/secret.bin", kib: 64)
        try home.file("root/open/visible.bin", kib: 128)
        chmod(home.abs("root/locked"), 0)
        let m = DiskUsage.measure(home.abs("root"))
        XCTAssertTrue(m.issues.contains { $0.path.hasSuffix("root/locked") }, "\(m.issues)")
        XCTAssertGreaterThanOrEqual(m.bytes, 128 * 1024, "siblings still counted")
    }

    func testMissingRootIsSkippedQuietly() {
        let m = DiskUsage.measure(home.abs("does-not-exist"))
        XCTAssertFalse(m.exists)
        XCTAssertTrue(m.issues.isEmpty)
    }

    func testChildrenAndBigFiles() throws {
        try home.file("r/a/x.bin", kib: 300)
        try home.file("r/b.bin", kib: 100)
        let m = DiskUsage.measure(home.abs("r"), bigFileThreshold: 200 * 1024)
        XCTAssertEqual(m.children.map(\.name), ["a", "b.bin"])
        XCTAssertEqual(m.children.first?.bytes, try home.du(["r/a"]))
        XCTAssertEqual(m.bigFiles.map(\.path), [home.abs("r/a/x.bin")])
    }

    func testAbsoluteWatchRootsSkippedForFakeHome() throws {
        try home.file("Library/Logs/app.log", kib: 4)
        let set = rules([], watch: ["~/Library/Logs", "/tmp", "/private/var/tmp"])
        let result = Scanner(home: home.context, rules: set).scan()
        XCTAssertEqual(result.roots.map(\.path), [home.abs("Library/Logs")])
        XCTAssertTrue(result.roots[0].isWatchRoot)
        XCTAssertEqual(result.totalBytes, 0)
    }

    func testGlobExpansion() throws {
        try home.file("Support/App/Cache/a", kib: 4)
        try home.file("Support/App/Code Cache/b", kib: 4)
        try home.file("Support/App/Preferences", kib: 4)
        let paths = home.context.expand("~/Support/App/*Cache")
        XCTAssertEqual(paths, [home.abs("Support/App/Cache"), home.abs("Support/App/Code Cache")])
        XCTAssertEqual(home.context.expand("/etc"), [], "absolute paths are not used for a fake home")
    }

    func testStaleWorktreeNodeModulesFound() throws {
        try home.worktree(repo: "code/app", worktree: "work/app/gone", branch: "gone", branchExists: false)
        try home.file("work/app/gone/node_modules/pkg/index.js", kib: 256)
        try home.worktree(repo: "code/app", worktree: "work/app/live", branch: "live", branchExists: true)
        try home.file("work/app/live/node_modules/pkg/index.js", kib: 256)
        let d = WorktreeDiscovery(id: "wt", tool: "Stale worktrees", roots: ["~/work"], maxDepth: 3,
                                  staleDays: 14, safety: .safe, source: "test")
        let result = Scanner(home: home.context, rules: rules([], discovery: [d])).scan()
        XCTAssertEqual(result.roots.map(\.path), [home.abs("work/app/gone/node_modules")])
        XCTAssertEqual(result.roots.first?.reason, "branch gone no longer exists")
    }
}
