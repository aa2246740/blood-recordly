import Foundation

/// 文件位置、最近工程与偏好设置。
enum AppFiles {
    static let recentsKey = "recentProjects"
    static let recordingsFolderKey = "recordingsFolder"
    static let studioOverrideKey = "studioRootOverride"

    static var defaultRecordingsFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies")
        return movies.appendingPathComponent("双镜", isDirectory: true)
    }

    static var recordingsFolder: URL {
        if let s = UserDefaults.standard.string(forKey: recordingsFolderKey), !s.isEmpty {
            return URL(fileURLWithPath: s, isDirectory: true)
        }
        return defaultRecordingsFolder
    }

    static func timestampName(prefix: String, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(prefix) \(f.string(from: date))"
    }

    /// 创建一个不重名的新文件夹。
    static func makeUniqueFolder(in parent: URL, name: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name) (\(n))", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
        return candidate
    }

    static var recents: [URL] {
        (UserDefaults.standard.stringArray(forKey: recentsKey) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func noteRecent(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(12)), forKey: recentsKey)
    }

    static func removeRecent(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        list.removeAll { $0 == url.path }
        UserDefaults.standard.set(list, forKey: recentsKey)
    }
}

enum TimeFormat {
    /// 01:02.35
    static func clock(_ s: Double) -> String {
        guard s.isFinite, s <= StudioProject.maxSeconds else { return "--:--" }
        let t = max(0, s)
        let m = Int(t) / 60
        let sec = t - Double(m * 60)
        return String(format: "%02d:%05.2f", m, sec)
    }

    static func short(_ s: Double) -> String {
        guard s.isFinite, s <= StudioProject.maxSeconds else { return "--" }
        let t = max(0, s)
        if t < 60 { return L.fmt("%.1f 秒", "%.1f s", t) }
        return L.fmt("%d 分 %02d 秒", "%dm %02ds", Int(t) / 60, Int(t) % 60)
    }
}
