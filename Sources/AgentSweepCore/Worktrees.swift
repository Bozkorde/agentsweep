import Foundation

/// A linked git worktree found on disk.
public struct WorktreeInfo: Sendable, Hashable {
    public enum Staleness: Sendable, Hashable {
        case fresh
        case orphaned            // the repository no longer knows this worktree
        case branchGone(String)  // the checked-out branch was deleted
        case untouched(days: Int)

        public var reason: String? {
            switch self {
            case .fresh: return nil
            case .orphaned: return "worktree metadata is gone from its repository"
            case .branchGone(let b): return "branch \(b) no longer exists"
            case .untouched(let d): return "untouched for \(d) days"
            }
        }
    }

    public var path: String
    public var staleness: Staleness
    public var nodeModules: String?
}

/// Finds linked worktrees (folders whose `.git` is a file with `gitdir:`) and decides
/// whether they are stale. Reads git metadata files directly; never runs git.
/// Anything unreadable counts as fresh (fail closed).
public enum WorktreeScanner {
    public static func find(roots: [String], maxDepth: Int, staleDays: Int, now: Date) -> [WorktreeInfo] {
        var out: [WorktreeInfo] = []
        var visited = Set<String>()
        for root in roots {
            walk(root, depth: 0, maxDepth: maxDepth, staleDays: staleDays, now: now, out: &out, visited: &visited)
        }
        return out
    }

    private static let skipNames: Set<String> = ["node_modules", ".git", ".build", "DerivedData", "Pods", ".venv", "venv", "target", "dist"]

    private static func walk(_ dir: String, depth: Int, maxDepth: Int, staleDays: Int, now: Date,
                             out: inout [WorktreeInfo], visited: inout Set<String>) {
        guard depth <= maxDepth, visited.insert(dir).inserted else { return }
        var st = stat()
        guard lstat(dir, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return }
        let gitPath = dir + "/.git"
        var gst = stat()
        if lstat(gitPath, &gst) == 0 {
            if (gst.st_mode & S_IFMT) == S_IFREG {
                out.append(inspect(worktree: dir, gitFile: gitPath, staleDays: staleDays, now: now))
            }
            return  // a repo or worktree: don't look for more worktrees inside it
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names.sorted() where !skipNames.contains(name) && !name.hasPrefix(".") {
            walk(dir + "/" + name, depth: depth + 1, maxDepth: maxDepth, staleDays: staleDays, now: now,
                 out: &out, visited: &visited)
        }
    }

    static func inspect(worktree: String, gitFile: String, staleDays: Int, now: Date) -> WorktreeInfo {
        let nm = worktree + "/node_modules"
        var nst = stat()
        let nodeModules = (lstat(nm, &nst) == 0 && (nst.st_mode & S_IFMT) == S_IFDIR) ? nm : nil
        func result(_ s: WorktreeInfo.Staleness) -> WorktreeInfo {
            WorktreeInfo(path: worktree, staleness: s, nodeModules: nodeModules)
        }
        guard let content = try? String(contentsOfFile: gitFile, encoding: .utf8),
              let line = content.split(whereSeparator: \.isNewline).first,
              line.hasPrefix("gitdir:") else { return result(.fresh) }
        var gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitdir.hasPrefix("/") { gitdir = worktree + "/" + gitdir }
        let fm = FileManager.default
        if !fm.fileExists(atPath: gitdir) {
            // Only call it orphaned when the repository's worktrees folder is readable.
            let parent = (gitdir as NSString).deletingLastPathComponent
            if (parent as NSString).lastPathComponent == "worktrees",
               fm.isReadableFile(atPath: (parent as NSString).deletingLastPathComponent) {
                return result(.orphaned)
            }
            return result(.fresh)
        }
        guard let head = try? String(contentsOfFile: gitdir + "/HEAD", encoding: .utf8) else { return result(.fresh) }
        let headLine = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if headLine.hasPrefix("ref: refs/heads/") {
            let branch = String(headLine.dropFirst("ref: refs/heads/".count))
            if let common = commonDir(gitdir: gitdir) {
                switch branchExists(branch, commonDir: common) {
                case .some(false): return result(.branchGone(branch))
                case .some(true), .none: break
                }
            }
        }
        // Last touched: git metadata of the worktree plus its top-level entries (not node_modules).
        var newest: Date?
        func consider(_ p: String) {
            if let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date {
                if newest == nil || d > newest! { newest = d }
            }
        }
        for p in ["index", "HEAD", "logs/HEAD", "ORIG_HEAD", "FETCH_HEAD"] { consider(gitdir + "/" + p) }
        if let names = try? fm.contentsOfDirectory(atPath: worktree) {
            for n in names where n != "node_modules" { consider(worktree + "/" + n) }
        }
        guard let last = newest else { return result(.fresh) }
        let days = Int(now.timeIntervalSince(last) / 86_400)
        return days >= staleDays ? result(.untouched(days: days)) : result(.fresh)
    }

    static func commonDir(gitdir: String) -> String? {
        guard let raw = try? String(contentsOfFile: gitdir + "/commondir", encoding: .utf8) else { return nil }
        let rel = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = rel.hasPrefix("/") ? rel : gitdir + "/" + rel
        return (path as NSString).standardizingPath
    }

    /// `true`/`false` when known, `nil` when it can't be told (fail closed).
    static func branchExists(_ branch: String, commonDir: String) -> Bool? {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: commonDir + "/HEAD") else { return nil }
        if fm.fileExists(atPath: commonDir + "/refs/heads/" + branch) { return true }
        let packed = commonDir + "/packed-refs"
        if fm.fileExists(atPath: packed) {
            guard let text = try? String(contentsOfFile: packed, encoding: .utf8) else { return nil }
            for line in text.split(whereSeparator: \.isNewline) where line.hasSuffix(" refs/heads/" + branch) {
                return true
            }
        }
        if fm.fileExists(atPath: commonDir + "/reftable") { return nil }  // reftable backend: can't tell
        return false
    }
}
