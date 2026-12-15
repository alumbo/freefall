import Foundation

/// What `open "name"` means on this Mac: a plain folder or an app.
///
/// Pure: the file system is injected, so tests need no real apps. Paths
/// resolve only to existing plain folders (never a file, a package or a
/// program); names resolve to a well-known home folder ("downloads",
/// "desktop") or to `<name>.app` in the usual application folders,
/// case-insensitively. The client opens folders in Finder and apps with
/// NSWorkspace; nothing here launches anything.
public enum OpenTarget: Equatable, Sendable {
    case folder(path: String)
    case app(path: String)

    /// Spoken folder names -> path under the home folder ("" = home itself),
    /// or an absolute path.
    public static let folders: [String: String] = [
        "home": "", "home folder": "", "desktop": "Desktop", "documents": "Documents", "downloads": "Downloads",
        "pictures": "Pictures", "music": "Music", "movies": "Movies", "public": "Public",
        "applications": "/Applications",
    ]

    public static func appDirectories(home: String) -> [String] {
        ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
         home + "/Applications"]
    }

    /// - Parameters:
    ///   - isFolder: true when `path` is an existing plain folder (not a package).
    ///   - list: the entry names of a directory.
    public static func resolve(_ name: String, home: String, isFolder: (String) -> Bool,
                               list: (String) -> [String]) -> OpenTarget? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !n.contains("\0") else { return nil }
        if n.hasPrefix("/") || n == "~" || n.hasPrefix("~/") {
            let raw = n.hasPrefix("~") ? home + n.dropFirst() : n
            let path = (raw as NSString).standardizingPath
            return isFolder(path) ? .folder(path: path) : nil
        }
        let low = n.lowercased()
        if let sub = folders[low] {
            let path = sub.hasPrefix("/") ? sub : sub.isEmpty ? home : home + "/" + sub
            if isFolder(path) { return .folder(path: path) }
        }
        guard !n.contains("/") else { return nil }
        let want = low.hasSuffix(".app") ? low : low + ".app"
        for dir in appDirectories(home: home) {
            if let hit = list(dir).first(where: { $0.lowercased() == want }) { return .app(path: dir + "/" + hit) }
        }
        // Not an exact name: one app, and only one, that has all these words
        // ("chrome" is Google Chrome, "note" is Notes).
        var close: [String] = []
        for dir in appDirectories(home: home) {
            close += list(dir).filter { $0.lowercased().hasSuffix(".app") && matches(n, app: $0, allWords: false) }
                .map { dir + "/" + $0 }
        }
        return close.count == 1 ? .app(path: close[0]) : nil
    }

    /// Does a spoken `name` mean the app called `app`? Case and a final "s"
    /// do not count. `allWords`: every word of the app's name must be said.
    public static func matches(_ name: String, app: String, allWords: Bool) -> Bool {
        func words(_ s: String) -> Set<String> {
            let low = s.lowercased()
            return Set((low.hasSuffix(".app") ? String(low.dropLast(4)) : low).split(whereSeparator: \.isWhitespace).map(singular))
        }
        let said = words(name), have = words(app)
        return !said.isEmpty && (allWords ? said == have : said.isSubset(of: have))
    }

    private static func singular(_ w: Substring) -> String {
        w.count > 3 && w.hasSuffix("s") ? String(w.dropLast()) : String(w)
    }
}
