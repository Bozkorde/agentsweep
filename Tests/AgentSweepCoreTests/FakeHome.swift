import AgentSweepCore
import Foundation
import XCTest

/// A temporary fake home. Every test builds its own; the real home is never used.
final class FakeHome {
    let url: URL
    var path: String { url.path }
    var context: HomeContext { HomeContext(home: url, isRealHome: false) }

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentsweep-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.resolvingSymlinksInPath()
    }

    func remove() {
        // Restore permissions changed by tests, then clean up the temp folder.
        _ = try? Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+rwx", path]).waitUntilExit()
        try? FileManager.default.removeItem(at: url)
    }

    func abs(_ rel: String) -> String { path + "/" + rel }

    /// Writes `kib` KiB of random data (random so nothing is compressed or deduplicated).
    @discardableResult
    func file(_ rel: String, kib: Int, modified: Date? = nil) throws -> String {
        let p = abs(rel)
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        var bytes = [UInt8](repeating: 0, count: kib * 1024)
        for i in stride(from: 0, to: bytes.count, by: 8) {
            var r = UInt64.random(in: .min ... .max)
            withUnsafeBytes(of: &r) { raw in
                for j in 0..<min(8, bytes.count - i) { bytes[i + j] = raw[j] }
            }
        }
        try Data(bytes).write(to: URL(fileURLWithPath: p))
        if let modified { try setModified(rel, modified) }
        return p
    }

    func append(_ rel: String, kib: Int) throws {
        let h = try FileHandle(forWritingTo: URL(fileURLWithPath: abs(rel)))
        try h.seekToEnd()
        try h.write(contentsOf: Data((0..<(kib * 1024)).map { _ in UInt8.random(in: 0...255) }))
        try h.close()
    }

    func dir(_ rel: String) throws {
        try FileManager.default.createDirectory(atPath: abs(rel), withIntermediateDirectories: true)
    }

    func text(_ rel: String, _ content: String) throws {
        let p = abs(rel)
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try content.write(toFile: p, atomically: false, encoding: .utf8)
    }

    func hardLink(_ rel: String, to target: String) throws {
        try FileManager.default.linkItem(atPath: abs(target), toPath: abs(rel))
    }

    func symlink(_ rel: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: abs(rel), withDestinationPath: destination)
    }

    func setModified(_ rel: String, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: abs(rel))
    }

    func exists(_ rel: String) -> Bool {
        var st = stat()
        return lstat(abs(rel), &st) == 0
    }

    /// `du -sk` of these folders in one call (hard links counted once), in bytes.
    func du(_ rels: [String]) throws -> Int64 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk"] + rels
        p.currentDirectoryURL = url
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let kib = out.split(whereSeparator: \.isNewline).compactMap { Int64($0.split(separator: "\t").first ?? "") }.reduce(0, +)
        return kib * 1024
    }

    /// Builds a git repo and a linked worktree at `worktree` checked out on `branch`.
    func worktree(repo: String, worktree: String, branch: String, branchExists: Bool) throws {
        let git = repo + "/.git"
        try text(git + "/HEAD", "ref: refs/heads/main\n")
        try text(git + "/refs/heads/main", String(repeating: "0", count: 40) + "\n")
        if branchExists { try text(git + "/refs/heads/" + branch, String(repeating: "1", count: 40) + "\n") }
        let name = (worktree as NSString).lastPathComponent
        try text(git + "/worktrees/\(name)/HEAD", "ref: refs/heads/\(branch)\n")
        try text(git + "/worktrees/\(name)/commondir", "../..\n")
        try text(worktree + "/.git", "gitdir: \(abs(git))/worktrees/\(name)\n")
    }
}

/// Bundled rules (from the package resource bundle, not from the home).
func bundledRules(file: StaticString = #filePath, line: UInt = #line) throws -> RuleSet {
    try RulesLoader.loadDefault(environment: [:])
}

/// Same rules but without absolute or home watch roots, for size tests.
func rules(_ rules: [Rule], watch: [String] = [], discovery: [WorktreeDiscovery] = []) -> RuleSet {
    RuleSet(version: 1, watchRoots: watch, rules: rules, worktreeDiscovery: discovery)
}
