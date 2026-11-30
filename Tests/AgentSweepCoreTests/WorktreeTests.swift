import AgentSweepCore
import Foundation
import XCTest

final class WorktreeTests: XCTestCase {
    var home: FakeHome!
    override func setUpWithError() throws { home = try FakeHome() }
    override func tearDown() { home.remove() }

    func find(_ staleDays: Int = 14, now: Date = Date()) -> [String: WorktreeInfo.Staleness] {
        let found = WorktreeScanner.find(roots: [home.abs("w")], maxDepth: 3, staleDays: staleDays, now: now)
        return Dictionary(uniqueKeysWithValues: found.map { (($0.path as NSString).lastPathComponent, $0.staleness) })
    }

    func testBranchGone() throws {
        try home.worktree(repo: "repo", worktree: "w/a", branch: "feature", branchExists: false)
        XCTAssertEqual(find()["a"], .branchGone("feature"))
    }

    func testFreshWithBranch() throws {
        try home.worktree(repo: "repo", worktree: "w/a", branch: "feature", branchExists: true)
        XCTAssertEqual(find()["a"], .fresh)
    }

    func testPackedRefCountsAsExisting() throws {
        try home.worktree(repo: "repo", worktree: "w/a", branch: "feature", branchExists: false)
        try home.text("repo/.git/packed-refs", "# pack-refs\n\(String(repeating: "2", count: 40)) refs/heads/feature\n")
        XCTAssertEqual(find()["a"], .fresh)
    }

    func testUntouched() throws {
        try home.worktree(repo: "repo", worktree: "w/a", branch: "feature", branchExists: true)
        let later = Date().addingTimeInterval(30 * 86_400)
        if case .untouched(let days)? = find(14, now: later)["a"] { XCTAssertGreaterThanOrEqual(days, 29) } else {
            XCTFail("expected untouched")
        }
    }

    func testOrphaned() throws {
        try home.dir("repo/.git/worktrees")
        try home.text("repo/.git/HEAD", "ref: refs/heads/main\n")
        try home.text("w/a/.git", "gitdir: \(home.abs("repo/.git/worktrees/a"))\n")
        XCTAssertEqual(find()["a"], .orphaned)
    }

    func testUnreadableMetadataCountsAsFresh() throws {
        try home.text("w/a/.git", "gitdir: \(home.abs("nowhere/at/all"))\n")
        try home.text("w/b/.git", "garbage\n")
        let r = find()
        XCTAssertEqual(r["a"], .fresh)
        XCTAssertEqual(r["b"], .fresh)
    }

    func testMainRepositoryIsNotAWorktree() throws {
        try home.text("w/repo/.git/HEAD", "ref: refs/heads/main\n")
        XCTAssertTrue(find().isEmpty)
    }
}
