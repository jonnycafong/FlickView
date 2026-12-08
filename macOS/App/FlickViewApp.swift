import SwiftUI

@main
struct FlickViewApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup(id: "viewer") {
            RootView()
                .environmentObject(model)
                .environmentObject(model.theme)
                .preferredColorScheme(model.theme.effectiveScheme)
                .frame(minWidth: 720, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            ViewerCommands(model: model)
        }
        // 1D：设置窗口用普通 Window 场景（macOS 26 实测 Settings 场景不自动注入菜单项
        // 且 openSettings 失效；Window + openWindow 为经诊断验证的可靠路径）
        Window("设置", id: "settings") {
            ThemeSettingsView()
                .environmentObject(model.theme)
        }
        .windowResizability(.contentSize)
    }
}

/// 1D-C 文件菜单：打开 / 打开文件夹 / 最近打开（⌘O 加速键即菜单项，无独立全局监听）
struct ViewerCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // 1F-C 视图菜单：隐藏/显示边栏（标题随状态，⌥⌘S）
        CommandMenu("显示") {
            // 单键 1–4 由键盘拦截器处理（文本输入中放行）；菜单项用 ⌘1–⌘4，避免吞掉输入框里的数字
            ForEach(BrowseMode.allCases, id: \.self) { mode in
                Button(mode.title) { model.browse.setMode(mode) }
                    .keyboardShortcut(KeyEquivalent(mode.shortcut), modifiers: .command)
            }
            Divider()
            Button("放大") { model.browse.adjustZoom(+1) }
                .keyboardShortcut("=", modifiers: .command)
            Button("缩小") { model.browse.adjustZoom(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Button("复位缩放 / 适应窗口") { model.resetOrFitCurrentView() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            Button("窗口尺寸自适应") { model.fitWindowToPicture() }
            Button("适应图片尺寸") { model.fitWindowToPixels() }
            Button("适应屏幕尺寸") { model.fitWindowToScreen() }
            Divider()
            Button(model.sidebarVisible ? "折叠左栏" : "显示左栏") {
                model.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Button("返回上一步") {
                model.browse.goBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            Button("前进") {
                model.browse.goForward()
            }
            .keyboardShortcut("]", modifiers: .command)
            Button("上一级目录") {
                model.browse.goUp()
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
        }

        // macOS 26 实测：Settings 场景不自动注入「设置…」菜单项，手动补上（⌘,）
        CommandGroup(after: .appInfo) {
            Button("设置…") {
                openWindow(id: "settings")
            }
            .keyboardShortcut(",")
        }

        CommandGroup(replacing: .newItem) {
            Button("打开…") {
                model.openViaPanel()
            }
            .keyboardShortcut("o", modifiers: .command)

            Menu("最近打开") {
                ForEach(model.recent.items) { item in
                    Button(item.displayName) {
                        if let url = model.recent.resolve(item) {
                            model.handleDroppedURL(url)
                        } else {
                            model.showNotice("文件不可用，已从最近记录移除")
                        }
                    }
                }
                if !model.recent.items.isEmpty {
                    Divider()
                    Button("清除最近记录") {
                        model.recent.clear()
                    }
                }
            }
            .disabled(model.recent.items.isEmpty)

            Divider()
            Button("新建查看窗口") {
                openWindow(id: "viewer")
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        CommandGroup(after: .textEditing) {
            Button("搜索") {
                NotificationCenter.default.post(name: .flickviewFocusSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)
        }
    }
}

extension Notification.Name {
    static let flickviewOpenPanel = Notification.Name("flickviewOpenPanel")
    static let flickviewSubscribePanel = Notification.Name("flickviewSubscribePanel")
}

extension Notification.Name {
    static let flickviewFocusSearch = Notification.Name("flickviewFocusSearch")
    static let flickviewMouseMoveInWindow = Notification.Name("flickviewMouseMoveInWindow")
}