import Foundation

/// Identifies a file across hard links.
public struct InodeKey: Hashable, Sendable, Codable {
    public let device: Int64
    public let inode: UInt64
}

/// A problem met while scanning (e.g. permission denied). Never fatal.
public struct ScanIssue: Codable, Sendable, Hashable {
    public var path: String
    public var message: String
}

/// Size of one direct child of a measured root.
public struct ChildUsage: Codable, Sendable, Hashable {
    public var name: String
    public var bytes: Int64
    /// Newest modification time of anything inside the child.
    public var latestModification: Date
    public var isDirectory: Bool
}

/// A single large file met during a walk.
public struct FileUsage: Codable, Sendable, Hashable {
    public var path: String
    public var bytes: Int64
}

/// Result of measuring one root folder.
public struct Measurement: Sendable {
    public var path: String
    public var exists: Bool
    /// Allocated bytes (`st_blocks * 512`), hard links counted once, symlinks not followed.
    public var bytes: Int64
    public var fileCount: Int
    public var children: [ChildUsage]
    public var bigFiles: [FileUsage]
    /// Files with more than one hard link: inode → allocated bytes (for cross-root dedupe).
    public var multiLinked: [InodeKey: Int64]
    public var issues: [ScanIssue]
    public var latestModification: Date?
}

/// Walks a folder like `du -sk`: physical walk with fts(3), allocated blocks, hard links once.
public enum DiskUsage {
    /// - Parameters:
    ///   - root: absolute path. A symlink at the root itself is followed; nothing below is.
    ///   - bigFileThreshold: files at or above this size are listed in `bigFiles`.
    ///   - skipDirectoryNames: directory names not descended into (counted as 0).
    public static func measure(_ root: String, bigFileThreshold: Int64 = 100 * 1024 * 1024,
                               skipDirectoryNames: Set<String> = []) -> Measurement {
        var m = Measurement(path: root, exists: false, bytes: 0, fileCount: 0, children: [], bigFiles: [],
                            multiLinked: [:], issues: [], latestModification: nil)
        var rootStat = stat()
        guard stat(root, &rootStat) == 0 || lstat(root, &rootStat) == 0 else {
            if errno != ENOENT { m.issues.append(ScanIssue(path: root, message: String(cString: strerror(errno)))) }
            return m
        }
        m.exists = true

        guard let cPath = strdup(root) else { return m }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, nil) else {
            m.issues.append(ScanIssue(path: root, message: String(cString: strerror(errno))))
            return m
        }
        defer { fts_close(fts) }

        var seenLinks = Set<InodeKey>()
        var childBytes: [String: Int64] = [:]
        var childMTime: [String: Int] = [:]
        var childIsDir: [String: Bool] = [:]
        var currentChild: String?
        var latest = 0

        while let entPtr = fts_read(fts) {
            let ent = entPtr.pointee
            let level = Int(ent.fts_level)
            let info = Int32(ent.fts_info)
            if level == 1 {
                let name = String(cString: ent.fts_path).split(separator: "/").last.map(String.init) ?? ""
                currentChild = name
                if childBytes[name] == nil {
                    childBytes[name] = 0
                    childIsDir[name] = (info == FTS_D || info == FTS_DNR || info == FTS_DC)
                }
            }
            switch info {
            case FTS_D:
                if level > 0, !skipDirectoryNames.isEmpty {
                    let name = String(cString: ent.fts_path).split(separator: "/").last.map(String.init) ?? ""
                    if skipDirectoryNames.contains(name) { fts_set(fts, entPtr, FTS_SKIP) }
                }
                continue  // counted at FTS_DP (post-order), like du
            case FTS_DNR, FTS_ERR, FTS_NS:
                let msg = String(cString: strerror(ent.fts_errno))
                m.issues.append(ScanIssue(path: String(cString: ent.fts_path), message: msg))
                if info == FTS_NS { continue }
                if info == FTS_ERR { continue }
            case FTS_DC:
                continue
            default:
                break
            }
            guard let st = ent.fts_statp?.pointee else { continue }
            let isDir = info == FTS_DP || info == FTS_DNR
            if !isDir && st.st_nlink > 1 {
                let key = InodeKey(device: Int64(st.st_dev), inode: UInt64(st.st_ino))
                if !seenLinks.insert(key).inserted { continue }
                m.multiLinked[key] = Int64(st.st_blocks) * 512
            }
            let size = Int64(st.st_blocks) * 512
            m.bytes += size
            if !isDir { m.fileCount += 1 }
            let mtime = Int(st.st_mtimespec.tv_sec)
            if mtime > latest { latest = mtime }
            if level >= 1, let child = currentChild {
                childBytes[child, default: 0] += size
                if mtime > childMTime[child, default: 0] { childMTime[child] = mtime }
            }
            if !isDir && size >= bigFileThreshold {
                m.bigFiles.append(FileUsage(path: String(cString: ent.fts_path), bytes: size))
            }
            if level == 1 { currentChild = isDir ? nil : currentChild }
        }

        m.children = childBytes.map { name, bytes in
            ChildUsage(name: name, bytes: bytes,
                       latestModification: Date(timeIntervalSince1970: TimeInterval(childMTime[name] ?? 0)),
                       isDirectory: childIsDir[name] ?? false)
        }.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
        m.bigFiles.sort { $0.bytes > $1.bytes }
        if latest > 0 { m.latestModification = Date(timeIntervalSince1970: TimeInterval(latest)) }
        return m
    }

    /// Total of several measurements: duplicate roots and roots nested inside another root
    /// are skipped, and hard-linked files shared between roots are counted once.
    public static func combinedBytes(_ ms: [Measurement]) -> Int64 {
        var seenPaths = Set<String>()
        let unique = ms.filter { seenPaths.insert($0.path).inserted }
        let paths = unique.map(\.path)
        var seen = Set<InodeKey>()
        var total: Int64 = 0
        for m in unique where !isNested(m.path, in: paths) {
            total += m.bytes
            for (key, bytes) in m.multiLinked where !seen.insert(key).inserted {
                total -= bytes
            }
        }
        return total
    }

    /// True when `path` lies strictly inside one of `others`.
    public static func isNested(_ path: String, in others: [String]) -> Bool {
        others.contains { o in o != path && path.hasPrefix(o.hasSuffix("/") ? o : o + "/") }
    }
}
