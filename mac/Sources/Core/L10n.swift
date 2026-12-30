import Combine
import Foundation

/// 应用显示语言：跟随系统、简体中文、English。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en

    var id: String { rawValue }

    var menuTitle: String {
        switch self {
        case .system: return L.t("跟随系统", "Follow System")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

/// 轻量级响应式双语管理器（自动跟随系统语言，支持菜单栏零重启实时切换）。
final class L10n: ObservableObject, @unchecked Sendable {
    static let shared = L10n()
    static let defaultsKey = "metalRec.language"

    private let lock = NSLock()
    private var stored: AppLanguage
    let objectWillChange = ObservableObjectPublisher()

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.defaultsKey)
            .flatMap(AppLanguage.init(rawValue:)) ?? .system
        stored = saved
    }

    var language: AppLanguage {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            let changed: Bool
            lock.lock()
            changed = stored != newValue
            stored = newValue
            lock.unlock()
            guard changed else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.defaultsKey)
            if Thread.isMainThread {
                objectWillChange.send()
            } else {
                DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
            }
        }
    }

    /// 解析当前是否使用英文。支持环境变量 `METAL_REC_LANG=en|zh` 用于自动化双语测试。
    var isEnglish: Bool {
        if let env = ProcessInfo.processInfo.environment["METAL_REC_LANG"]?.lowercased(), !env.isEmpty {
            return !env.hasPrefix("zh")
        }
        switch language {
        case .en: return true
        case .zhHans: return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return !preferred.hasPrefix("zh")
        }
    }
}

/// 简洁的全局双语翻译入口：所有文案在源码中中英成对维护，编译期防漏翻。
enum L {
    static var isEnglish: Bool { L10n.shared.isEnglish }

    static func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    static func fmt(_ zh: String, _ en: String, _ args: CVarArg...) -> String {
        String(format: isEnglish ? en : zh, arguments: args)
    }
}
