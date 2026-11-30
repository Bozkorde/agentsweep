import AgentSweepCore
import Foundation
import XCTest

final class RulesTests: XCTestCase {
    func testBundledRulesLoadAndAreWellFormed() throws {
        let set = try bundledRules()
        XCTAssertNoThrow(try RulesLoader.validate(set))
        for r in set.rules {
            XCTAssertFalse(r.source.isEmpty, r.id)
            XCTAssertTrue(r.paths.allSatisfy { $0.hasPrefix("~/") }, r.id)
            if r.minAgeDays != nil { XCTAssertEqual(r.cleanupUnit, .children, r.id) }
        }
    }

    func testCoversRequiredTools() throws {
        let set = try bundledRules()
        let tools = Set(set.rules.map(\.tool))
        for t in ["Claude Code", "Claude desktop", "Codex", "Gemini CLI", "Antigravity", "Cursor", "Orca",
                  "Xcode", "iOS Simulator", "npm", "pnpm", "Yarn", "Homebrew"] {
            XCTAssertTrue(tools.contains(t), t)
        }
        let paths = Set(set.rules.flatMap(\.paths))
        for p in ["~/.claude/projects", "~/.claude/shell-snapshots", "~/.claude/todos", "~/.codex/sessions",
                  "~/Library/Developer/Xcode/DerivedData", "~/Library/Developer/CoreSimulator/Devices"] {
            XCTAssertTrue(paths.contains(p), p)
        }
        XCTAssertFalse(set.worktreeDiscovery.isEmpty)
        XCTAssertTrue(set.watchRoots.contains("~/Library/Logs"))
    }

    func testValidationRejectsBadRules() {
        let bad = RuleSet(rules: [Rule(id: "x", tool: "X", kind: .cache, paths: ["/etc"], safety: .safe, source: "s")])
        XCTAssertThrowsError(try RulesLoader.validate(bad))
        let dup = RuleSet(rules: [Rule(id: "x", tool: "X", kind: .cache, paths: ["~/a"], safety: .safe, source: "s"),
                                  Rule(id: "x", tool: "X", kind: .cache, paths: ["~/b"], safety: .safe, source: "s")])
        XCTAssertThrowsError(try RulesLoader.validate(dup))
    }

    func testMissingRulesFileIsAnErrorNotACrash() {
        XCTAssertThrowsError(try RulesLoader.loadDefault(environment: ["AGENTSWEEP_RULES": "/nonexistent/agents.json"]))
    }
}
