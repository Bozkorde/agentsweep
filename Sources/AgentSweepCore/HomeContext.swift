import Foundation

/// The home folder a scan runs against. Tests and `--home` use a fake home;
/// only the real home also watches absolute folders such as `/tmp`.
public struct HomeContext: Sendable {
    public let home: URL
    public let isRealHome: Bool

    public init(home: URL, isRealHome: Bool) {
        self.home = home.standardizedFileURL
        self.isRealHome = isRealHome
    }

    /// The current user's real home.
    public static func real() -> HomeContext {
        HomeContext(home: FileManager.default.homeDirectoryForCurrentUser, isRealHome: true)
    }

    /// A home given by path (e.g. `--home`). Counts as real only if it resolves to the real home.
    public static func custom(path: String) -> HomeContext {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let real = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        return HomeContext(home: url, isRealHome: url.resolvingSymlinksInPath().path == real)
    }

    /// Default store: `<home>/Library/Application Support/AgentSweep`.
    public var defaultStoreURL: URL {
        home.appendingPathComponent("Library/Application Support/AgentSweep", isDirectory: true)
    }

    /// Default Trash for this home: the system Trash for the real home, `<home>/.Trash` otherwise.
    public func defaultTrasher() -> Trasher {
        isRealHome ? SystemTrasher() : DirectoryTrasher(directory: home.appendingPathComponent(".Trash", isDirectory: true))
    }

    /// The Trash folder cleanup moves items to: the user's Trash for the real home, `<home>/.Trash` otherwise.
    public var trashURL: URL {
        if isRealHome, let t = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first { return t }
        return home.appendingPathComponent(".Trash", isDirectory: true)
    }

    /// Turns `~/x` into `<home>/x`. Absolute paths are returned only for the real home.
    public func resolve(_ pattern: String) -> String? {
        if pattern == "~" { return home.path }
        if pattern.hasPrefix("~/") { return home.path + "/" + pattern.dropFirst(2) }
        if pattern.hasPrefix("/") { return isRealHome ? pattern : nil }
        return nil
    }

    /// Resolves and expands globs; returns existing paths only.
    public func expand(_ pattern: String) -> [String] {
        guard let resolved = resolve(pattern) else { return [] }
        return Glob.expand(resolved)
    }

    /// Shows a path as `~/...` when it is inside this home.
    public func display(_ path: String) -> String {
        let h = home.path
        if path == h { return "~" }
        if path.hasPrefix(h + "/") { return "~/" + path.dropFirst(h.count + 1) }
        return path
    }
}

public enum Glob {
    static func hasMagic(_ s: Substring) -> Bool { s.contains { "*?[".contains($0) } }

    /// Expands `*`, `?` and `[...]` per path component (no `**`). Returns existing paths, sorted.
    public static func expand(_ absolutePath: String) -> [String] {
        let parts = absolutePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = ["/"]
        for part in parts {
            var next: [String] = []
            for base in current {
                if hasMagic(part) {
                    guard let names = try? FileManager.default.contentsOfDirectory(atPath: base) else { continue }
                    for name in names.sorted() where fnmatch(String(part), name, FNM_PERIOD) == 0 {
                        next.append(join(base, name))
                    }
                } else {
                    next.append(join(base, String(part)))
                }
            }
            current = next
            if current.isEmpty { return [] }
        }
        return current.filter { path in
            var st = stat()
            return lstat(path, &st) == 0
        }
    }

    private static func join(_ base: String, _ name: String) -> String {
        base == "/" ? "/" + name : base + "/" + name
    }
}
