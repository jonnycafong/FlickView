import AppKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            BrowserWindow(browse: model.browse)
                .environmentObject(model.viewer)

            // 1D：轻量横幅（重复订阅 / 不支持类型等），顶部居中自动消失
            if let notice = model.transientNotice {
                Text(notice)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.fvControl).shadow(color: .black.opacity(0.2), radius: 6, y: 2))
                    .foregroundStyle(.fvLabel)
                    .padding(.top, 14)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.transientNotice)
        .background(WindowConfigurator())
        .onOpenURL { url in
            // Dock 拖放 / odoc 打开：与网格拖放同一分派点
            model.handleDroppedURL(url)
        }
        .task {
            model.activateAsRegularApp()
            #if DEBUG || FLICKVIEW_SELFTEST
            // 1D 诊断：应用菜单结构（设置项缺失排查）
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if let menu = NSApp.mainMenu, let appMenu = menu.item(at: 0) {
                    let titles = (appMenu.submenu?.items ?? []).map { $0.title.isEmpty ? "—" : $0.title }
                    AppModel.logEvidence("appMenu: \(titles.joined(separator: " | "))")
                    if let fileMenu = menu.item(at: 1) {
                        let ftitles = (fileMenu.submenu?.items ?? []).map { $0.title.isEmpty ? "—" : $0.title }
                        AppModel.logEvidence("fileMenu: \(ftitles.joined(separator: " | "))")
                    }
                }
            }
            if let favoritesDir = model.favoritesSelfTestDirectory {
                await FavoritesSelfTest.run(phase: model.favoritesSelfTestPhase, fixtureDir: favoritesDir, model: model)
            }
            if let acceptDir = model.phase1AcceptanceDirectory {
                await SelfTest.runPhase1Acceptance(model: model, workDir: acceptDir)
            }
            if model.diagSettings {
                await SelfTest.runSettingsDiag(outputDirectory: model.selfTestOutputDirectory)
            }
            if let probe = model.probeFile {
                await SelfTest.runProbe(model: model, file: probe)
            }
            if model.diagWebview {
                await SelfTest.runWebviewDiag(outputDirectory: model.selfTestOutputDirectory)
            }
            if let keysDir = model.diagKeysDirectory {
                await SelfTest.runKeysDiag(
                    model: model, fixtureDir: keysDir, outputDirectory: model.selfTestOutputDirectory
                )
            }
            await SelfTest.runIfRequested(model: model)
            #endif
        }
    }
}

/// 拿到宿主 NSWindow：无边框 + 可拖拽背景移动，并把窗口交给键盘拦截器判定
/// 1D：外观由 preferredColorScheme 驱动（不再固定 darkAqua）；底色随主题广播更新
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.onWindow = { window in
            guard let window else { return }
            // 整窗 background-move 会把顶栏 .plain / 自定义按钮的 mouseDown 当成拖窗，
            // 表现为翻阅/瀑布流/通读与大量顶栏按钮「点了没反应」。拖窗改由 TopBar 空白区 WindowDragRegion 承担。
            window.isMovableByWindowBackground = false
            window.tabbingMode = .disallowed
            view.onMouseMove = { y in
                Task { @MainActor in
                    NotificationCenter.default.post(
                        name: .flickviewMouseMoveInWindow, object: nil,
                        userInfo: ["y": y]
                    )
                }
            }
            NotificationCenter.default.post(
                name: .flickviewWindowReady, object: nil, userInfo: ["window": window]
            )
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        view.window?.isMovableByWindowBackground = false
    }

    final class ConfiguringView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        var onMouseMove: ((CGFloat) -> Void)?
        private var trackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isMovableByWindowBackground = false
            onWindow?(window)
        }

        override func layout() {
            super.layout()
            // 防止 SwiftUI 场景刷新把 hiddenTitleBar 窗口重置回可背景拖动
            window?.isMovableByWindowBackground = false
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if trackingArea != nil { removeTrackingArea(trackingArea!) }
            let area = NSTrackingArea(
                rect: bounds, options: [.mouseMoved, .activeAlways],
                owner: self, userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseMoved(with event: NSEvent) {
            onMouseMove?(convert(event.locationInWindow, from: nil).y)
        }
    }
}

extension Notification.Name {
    static let flickviewWindowReady = Notification.Name("flickviewWindowReady")
}
