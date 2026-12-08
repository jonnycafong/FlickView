import SwiftUI
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 1D 主题系统唯一入口（双端共用）：三态（跟随系统/明/暗），Environment 注入，视图零主题分支
/// —— 原生界面走 preferredColorScheme 语义色自适应；
///    渲染内容经 WebViewService.applyTheme 统一广播（data-theme + highlight css + mermaid）
@MainActor
final class ThemeManager: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case system
        case light
        case dark

        var id: String { rawValue }

        var label: String {
            switch self {
            case .system: return "跟随系统"
            case .light: return "明色"
            case .dark: return "暗色"
            }
        }
    }

    @Published var mode: Mode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "themeMode")
            schemeChangedRelay.send(effectiveScheme)
        }
    }

    /// 渲染内容广播通道（WebViewService 订阅）
    let schemeChangedRelay = PassthroughSubject<ColorScheme?, Never>()

    #if os(macOS)
    private var systemObserver: Any?
    #endif

    init() {
        let raw = UserDefaults.standard.string(forKey: "themeMode")
        mode = Mode(rawValue: raw ?? "") ?? .system
        #if os(macOS)
        // macOS：跟随系统模式下系统外观切换也要广播给已打开文档
        systemObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mode == .system else { return }
                self.schemeChangedRelay.send(self.effectiveScheme)
            }
        }
        #endif
        // iOS：跟随系统由 preferredColorScheme(nil) 原生驱动；渲染侧在视图
        // traitCollection 变化时调用 resolvedRenderTheme(in:) 刷新
    }

    var effectiveScheme: ColorScheme? {
        switch mode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// 传给渲染管线的具体主题名（跟随系统时解析当前实际外观）
    var resolvedRenderTheme: String {
        resolvedRenderTheme(matching: nil)
    }

    /// 带视图侧 colorScheme 覆盖的解析（iOS 跟随系统模式下由视图传入）
    func resolvedRenderTheme(matching trait: ColorScheme?) -> String {
        let scheme = trait ?? effectiveScheme
        switch scheme {
        case .light: return "light"
        case .dark: return "dark"
        case nil:
            #if os(macOS)
            let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
            return appearance == .aqua ? "light" : "dark"
            #else
            return UITraitCollection.current.userInterfaceStyle == .light ? "light" : "dark"
            #endif
        @unknown default:
            return "dark"
        }
    }

    #if os(macOS)
    deinit {
        if let systemObserver {
            NotificationCenter.default.removeObserver(systemObserver)
        }
    }
    #endif
}
