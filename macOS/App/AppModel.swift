import AppKit
import Combine
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    let caches = RenderCaches()
    lazy var registry: RendererRegistry = .standard(caches: caches)

    @Published var viewer = ViewerModel()
    /// 沙箱访问受限时的用户提示（页脚展示）
    @Published var accessNote: String?

    // MARK: - PV 浏览（取代 1B 订阅收件箱）

    lazy var browse: BrowserModel = {
        let model = BrowserModel(registry: registry, caches: caches, viewer: viewer)
        model.processedFiles = { [weak self] in self?.verdict.keptOriginals ?? [] }
        model.onCannotEnterFlick = { [weak self, weak model] in
            guard let self, let model else { return }
            if model.selectedFolderUnreadable {
                self.showNotice("无法读取当前文件夹")
            } else if !model.searchText.isEmpty || model.filter.kinds != Set(FileKind.allCases) {
                self.showNotice("当前筛选下没有可翻阅的文件")
            } else if let selected = model.browser?.selected, !FolderListing.subfolders(of: selected).isEmpty {
                self.showNotice("当前文件夹没有直接文件，可双击左侧子文件夹进入")
            } else {
                self.showNotice("当前文件夹没有可翻阅的文件")
            }
        }
        return model
    }()
    let favorites = FavoritesStore()
    /// 网格/瀑布流/左栏封面共用的缩略图服务（与翻阅同一渲染模板）
    lazy var thumbnails = ThumbnailService(generator: DefaultThumbnailGenerator())

    // MARK: - 1C 裁决

    lazy var verdict = VerdictEngine(viewer: viewer)
    /// 重命名/保留对话框进行中（屏蔽全局快捷键）
    @Published var verdictPromptActive = false

    // MARK: - 1D 主题 / 拖放 / 最近打开

    let theme = ThemeManager()
    let recent = RecentStore()

    enum DropHoverState: Equatable {
        case none
        case folder
        case supportedFile
        case invalid
    }

    /// 网格区拖放悬停态（GridScreen 遮罩渲染用）
    @Published var dropHover: DropHoverState = .none
    /// 1F-C 边栏显示状态（持久化；工具栏按钮/视图菜单/⌥⌘S 三入口同一状态）
    @Published var sidebarVisible: Bool = UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sidebarVisible, forKey: "sidebarVisible") }
    }
    /// 1F-D 全屏态（工具栏自动隐藏）
    @Published var isFullscreen = false {
        didSet {
            if isFullscreen {
                startFullscreenPeekMonitor()
            } else {
                stopFullscreenPeekMonitor()
            }
        }
    }
    /// 1F-D 全屏内鼠标近顶缘时工具栏临时显现
    @Published var toolbarPeek = false
    private var fullscreenPeekTimer: Timer?

    private func startFullscreenPeekMonitor() {
        stopFullscreenPeekMonitor()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollFullscreenTopHover()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fullscreenPeekTimer = timer
    }

    private func stopFullscreenPeekMonitor() {
        fullscreenPeekTimer?.invalidate()
        fullscreenPeekTimer = nil
        if toolbarPeek {
            toolbarPeek = false
        }
    }

    /// 全屏下基于屏幕顶缘全局坐标判断悬停（不被 ScrollView/WKWebView/系统下拉菜单栏阻断）
    private func pollFullscreenTopHover() {
        guard isFullscreen else { return }
        guard let screen = viewerWindow?.screen ?? NSScreen.main else { return }
        let loc = NSEvent.mouseLocation
        guard screen.frame.contains(loc) else {
            if toolbarPeek {
                withAnimation(.easeInOut(duration: 0.16)) { toolbarPeek = false }
            }
            return
        }
        let distanceFromTop = screen.frame.maxY - loc.y
        let shouldPeek = toolbarPeek ? (distanceFromTop <= 118) : (distanceFromTop <= 48)
        if shouldPeek != toolbarPeek {
            withAnimation(.easeInOut(duration: 0.16)) { toolbarPeek = shouldPeek }
        }
    }

    /// WindowConfigurator 的 mouseMoved 转发（保留以兼容合成事件自测）
    func handleMouseMove(yInWindow: CGFloat) {
        guard isFullscreen else { return }
        let shouldPeek = toolbarPeek ? (yInWindow <= 118) : (yInWindow < 10)
        if shouldPeek != toolbarPeek {
            withAnimation(.easeInOut(duration: 0.16)) { toolbarPeek = shouldPeek }
        }
    }
    /// 窗口置顶（顶栏 📌）
    @Published private(set) var windowPinned = false

    func toggleWindowPinned() {
        windowPinned.toggle()
        let window = viewerWindow ?? NSApp.keyWindow
        window?.level = windowPinned ? .floating : .normal
    }

    /// 双击图片：整图 → 100%（窗口按像素放大）→ 200% → 回到整图（窗口缩小）。
    func toggleWindowSize() {
        guard let window = viewerWindow else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let file = sizingFile
        let pixels = file.flatMap(WindowFramePlanner.pixelSize(of:))
        let entry = file.flatMap { caches.images.entry(for: $0) }
        let step = WindowFramePlanner.nextStep(
            current: window.frame,
            pixelSize: pixels,
            visible: visible,
            userAdjusted: entry?.userAdjusted ?? false,
            scale: entry?.scale
        )
        applyWindowStep(step, file: file, pixels: pixels, visible: visible, window: window)
    }

    func fitWindowToPicture() {
        applyWindowStep(.fit)
    }

    func fitWindowToPixels() {
        applyWindowStep(.actual)
    }

    func fitWindowToScreen() {
        applyWindowStep(.screen)
    }

    /// 顶栏 ⛶ / ⌘0：单页翻阅下复位缩放并适配窗口；其余模式下将卡片/版心缩放恢复至 100%
    func resetOrFitCurrentView() {
        browse.resetZoom()
        if browse.mode == .flick, let file = viewer.currentFile, FileKind.of(file) == .image {
            fitWindowToPicture()
        }
    }

    private var sizingFile: URL? {
        if browse.mode == .flick { return viewer.currentFile }
        guard browse.items.indices.contains(browse.selectedIndex) else { return viewer.currentFile }
        return browse.items[browse.selectedIndex].url
    }

    private func applyWindowStep(_ step: WindowFramePlanner.Step) {
        guard let window = viewerWindow else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let file = sizingFile
        applyWindowStep(
            step,
            file: file,
            pixels: file.flatMap(WindowFramePlanner.pixelSize(of:)),
            visible: visible,
            window: window
        )
    }

    private func applyWindowStep(
        _ step: WindowFramePlanner.Step,
        file: URL?,
        pixels: CGSize?,
        visible: CGRect,
        window: NSWindow
    ) {
        if let file, let entry = caches.images.entry(for: file) {
            switch step {
            case .fit, .screen:
                entry.scale = nil
                entry.offset = .zero
                entry.userAdjusted = false
            case .actual:
                entry.scale = 1
                entry.offset = .zero
                entry.userAdjusted = true
            case .doubled:
                entry.scale = 2
                entry.offset = .zero
                entry.userAdjusted = true
            }
        }
        let target = WindowFramePlanner.frame(step: step, pixelSize: pixels, visible: visible)
        window.setFrame(target, display: true, animate: true)
        if let file, let entry = caches.images.entry(for: file) {
            entry.attachedView?.adoptPictureScale()
        }
    }

    func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.22)) {
            sidebarVisible.toggle()
        }
    }
    /// 顶部轻量横幅（"已订阅该文件夹"/"不支持的类型"等，自动消失）
    @Published var transientNotice: String?
    private var noticeTask: Task<Void, Never>?

    /// 统一分派点：拖放（窗口/Dock）、⌘O、Finder 打开方式、最近打开——全部走 BrowserModel.open
    func handleDroppedURL(_ url: URL) {
        browse.open(url)
        if browse.hasLocation {
            recent.record(url)
        }
    }

    /// 翻阅态返回之前的浏览模式（Esc / 页脚按钮同一入口）；单文件模式返回空态
    var canReturnToGrid: Bool { browse.mode == .flick }

    func returnToGrid() {
        browse.exitFlick()
    }

    func showNotice(_ text: String) {
        transientNotice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self?.transientNotice = nil
        }
    }

    /// 自测模式（--selftest <fixtureDir> [--out <dir>]）
    var selfTestDirectory: URL?
    var selfTestOutputDirectory = URL(fileURLWithPath: "/tmp/flickview-selftest")
    /// 沙箱探测模式（--probe <file>）：加载单个文件并持续回写访问状态
    var probeFile: URL?
    /// WKWebView 最小诊断（--diag-webview）
    var diagWebview = false
    /// 键盘链路诊断（--diag-keys <fixtureDir>）
    var diagKeysDirectory: URL?
    /// 收藏两阶段重启自测（--favorites-selftest <fixtureDir> <phase1|phase2>）
    var favoritesSelfTestDirectory: URL?
    var favoritesSelfTestPhase = "phase1"
    /// 阶段一总验收（--phase1-accept <workdir>）
    var phase1AcceptanceDirectory: URL?
    /// 设置菜单诊断（--diag-settings）
    var diagSettings = false

    weak var viewerWindow: NSWindow?
    private var fullscreenTokens: [NSObjectProtocol] = []
    private var interceptor = KeyboardInterceptor()
    private var zoomInterceptor = ZoomGestureInterceptor()
    private var lifecycleBag = Set<AnyCancellable>()
    private var keyEvidenceCount = 0

    /// 构建时间戳：区分僵尸实例与新鲜实例
    static let buildStamp = "2026-10-02T21:30-keysfix2"

    // MARK: - 按键证据文件（统一日志对本 app 不可靠，改走文件通道）

    static var evidenceURL: URL {
        let home = NSHomeDirectory()
        if home.contains("com.jonnyca.flickview") {
            // 沙箱内 NSHomeDirectory 即容器 Data 目录
            return URL(fileURLWithPath: home).appendingPathComponent("tmp/keys-evidence.log")
        }
        let maybe = URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Containers/com.jonnyca.flickview/Data/tmp/keys-evidence.log")
        if FileManager.default.fileExists(atPath: maybe.deletingLastPathComponent().path) {
            return maybe
        }
        return URL(fileURLWithPath: "/tmp/flickview-keys-evidence.log")
    }

    /// 证据日志开关：Debug 构建，或带任一诊断/自测参数（--selftest 等）启动时才写；
    /// 分发版正常使用零文件 IO
    static let evidenceEnabled: Bool = {
        #if DEBUG
        return true
        #else
        return CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
        #endif
    }()

    private static let evidenceQueue = DispatchQueue(label: "com.jonnyca.flickview.evidence")
    private static let evidenceFormatter: ISO8601DateFormatter = {
        // 毫秒精度：冷启动测量（sessionStart → windowReady）依赖分数秒
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func logEvidence(_ line: String) {
        guard evidenceEnabled else { return }
        // 时间戳与路径在调用点取，写盘放串行后台队列（不阻塞主线程，顺序不乱）
        let url = evidenceURL
        let entry = "[\(evidenceFormatter.string(from: Date()))] \(line)\n"
        evidenceQueue.async {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(entry.utf8))
                try? handle.close()
            } else {
                try? entry.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    init() {
        Self.logEvidence("sessionStart build=\(Self.buildStamp) args=\(CommandLine.arguments.joined(separator: " "))")
        Self.logEvidence("evidenceFile=\(Self.evidenceURL.path) policy=\(NSApp.activationPolicy().rawValue)")


        // PV：旧版订阅一次性迁移为收藏
        favorites.migrateLegacySubscriptionsIfNeeded()
        Self.logEvidence("favorites count=\(favorites.items.count)")

        // PV：点击内容不再翻页（翻页只走 ←/→ 与悬停按钮，避免与通读/缩放/选择文本冲突）
        // 渲染内容中的外链交给系统浏览器（查看器页面不被导航走）
        caches.web.onExternalLink = { url in
            NSWorkspace.shared.open(url)
        }

        NotificationCenter.default.addObserver(
            forName: .flickviewMouseMoveInWindow, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                if let y = note.userInfo?["y"] as? CGFloat {
                    self?.handleMouseMove(yInWindow: y)
                }
            }
        }

        // 1C：裁决落盘后刷新收件箱（FSEvents 也会触发，这里求即时）
        verdict.onInboxChanged = { [weak self] in
            self?.browse.refresh()
        }

        // 1D：主题 → 渲染管线与窗口底色统一广播
        caches.web.renderTheme = theme.resolvedRenderTheme
        theme.schemeChangedRelay
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let themeName = self.theme.resolvedRenderTheme
                self.caches.web.applyTheme(themeName)
                self.viewerWindow?.backgroundColor = themeName == "light" ? .white : .black
                Self.logEvidence("theme applied \(themeName)")
            }
            .store(in: &lifecycleBag)

        NSApp.publisher(for: \.isActive)
            .dropFirst()
            .sink { active in
                Self.logEvidence("appActive=\(active)")
            }
            .store(in: &lifecycleBag)

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            selfTestDirectory = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        }
        if let j = args.firstIndex(of: "--out"), j + 1 < args.count {
            selfTestOutputDirectory = URL(fileURLWithPath: args[j + 1], isDirectory: true)
        }
        if let k = args.firstIndex(of: "--probe"), k + 1 < args.count {
            probeFile = URL(fileURLWithPath: args[k + 1])
        }
        if args.contains("--diag-webview") {
            diagWebview = true
        }
        if let m = args.firstIndex(of: "--diag-keys"), m + 1 < args.count {
            diagKeysDirectory = URL(fileURLWithPath: args[m + 1], isDirectory: true)
        }
        if let f = args.firstIndex(of: "--favorites-selftest"), f + 2 < args.count {
            favoritesSelfTestDirectory = URL(fileURLWithPath: args[f + 1], isDirectory: true)
            favoritesSelfTestPhase = args[f + 2]
        }
        if let p = args.firstIndex(of: "--phase1-accept"), p + 1 < args.count {
            phase1AcceptanceDirectory = URL(fileURLWithPath: args[p + 1], isDirectory: true)
        }
        // 自测模式：stderr 重定向到文件（LS 启动的 NSLog 去向不可靠，恢复步骤可见性）
        if selfTestDirectory != nil {
            try? FileManager.default.createDirectory(at: selfTestOutputDirectory, withIntermediateDirectories: true)
            freopen(selfTestOutputDirectory.appendingPathComponent("stderr.log").path, "w", stderr)
        }
        if args.contains("--diag-settings") {
            diagSettings = true
        }

        interceptor.onKeyDown = { [weak self] event in
            guard let self else { return false }
            return self.handleKeyDown(event)
        }
        interceptor.start()

        zoomInterceptor.onZoomEvent = { [weak self] event in
            guard let self else { return false }
            return self.handleZoomEvent(event)
        }
        zoomInterceptor.start()

        NotificationCenter.default.addObserver(
            forName: .flickviewOpenPanel, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.openViaPanel()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .flickviewToggleWindowSize, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.toggleWindowSize()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .flickviewWindowReady, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let window = note.userInfo?["window"] as? NSWindow else { return }
                // SwiftUI 可能复用或关闭后重开窗口；旧窗口已不可见时切到新窗口
                if self?.viewerWindow == nil || self?.viewerWindow?.isVisible == false || self?.viewerWindow === window {
                    self?.viewerWindow = window
                }
                if let pinned = self?.windowPinned {
                    window.level = pinned ? .floating : .normal
                }
                // 窗口底色按当前主题初始化（亮色主题启动不闪黑底）
                if let theme = self?.theme.resolvedRenderTheme {
                    window.backgroundColor = theme == "light" ? .white : .black
                }
                // 确保窗口可见可键，app 前台激活（⌘O 菜单快捷键依赖激活状态）
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                // 1F-D 全屏状态观察（去重，避免重复挂载）
                if let self {
                    for token in self.fullscreenTokens {
                        NotificationCenter.default.removeObserver(token)
                    }
                    self.fullscreenTokens = [
                        NotificationCenter.default.addObserver(
                            forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main
                        ) { [weak self] _ in
                            MainActor.assumeIsolated { self?.isFullscreen = true }
                        },
                        NotificationCenter.default.addObserver(
                            forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
                        ) { [weak self] _ in
                            MainActor.assumeIsolated {
                                self?.isFullscreen = false
                                self?.toolbarPeek = false
                            }
                        },
                    ]
                }
                Self.logEvidence(String(
                    format: "windowReady class=%@ key=%d main=%d visible=%d frame=%@ styleMask=%lu canBecomeKey=%d",
                    String(describing: type(of: window)),
                    window.isKeyWindow ? 1 : 0, window.isMainWindow ? 1 : 0,
                    window.isVisible ? 1 : 0,
                    NSStringFromRect(window.frame), window.styleMask.rawValue,
                    window.canBecomeKey ? 1 : 0
                ))
            }
        }
    }

    // MARK: - 打开（1D：菜单 / 拖放 / Dock / 最近打开全部收敛到这两条路径）

    /// 「打开…」⌘O（唯一打开入口；文件→单文件路径，文件夹→订阅路径，
    /// 路由复用 handleDroppedURL——与拖放/Dock 完全同一逻辑，无第二套）
    func openViaPanel() {
        Self.logEvidence("openPanelRequested")
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择文件或文件夹"
        panel.begin { [weak self] response in
            Self.logEvidence("panelResponse=\(response.rawValue)")
            guard let self, response == .OK, let url = panel.url else { return }
            self.handleDroppedURL(url)
        }
    }

    /// 在翻阅中打开（最近打开菜单、自测）：文件 → 定位到它；文件夹 → 从第一个文件开始
    func load(_ rawURL: URL) {
        let url = rawURL.resolvingSymlinksInPath().standardizedFileURL
        browse.open(url)
        if browse.mode != .flick {
            browse.enterFlick(at: 0)
        }
        accessNote = browse.singleFileNote
        if browse.hasLocation {
            recent.record(url)
        }
        Self.logEvidence(String(
            format: "loaded %@ files=%d index=%d mode=%@",
            url.lastPathComponent, viewer.files.count, viewer.index, browse.mode.rawValue
        ))
    }

    // MARK: - 键盘



    func handleKeyDown(_ event: NSEvent) -> Bool {
        // 证据文件：前 40 个真实按键记录派发细节（含激活/键窗状态）
        if keyEvidenceCount < 40 {
            keyEvidenceCount += 1
            Self.logEvidence(String(
                format: "keyDown #%d code=%d flags=%lu windowClass=%@ viewerWindowMatch=%@ appActive=%d keyWindowIsViewer=%d modal=%d",
                keyEvidenceCount, Int(event.keyCode),
                event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue,
                event.window.map { String(describing: type(of: $0)) } ?? "nil",
                event.window === viewerWindow ? "yes" : "no",
                NSApp.isActive ? 1 : 0,
                (NSApp.keyWindow != nil && NSApp.keyWindow === viewerWindow) ? 1 : 0,
                NSApp.modalWindow != nil ? 1 : 0
            ))
        }
        // 只排除模态面板（NSOpenPanel 等）；不再做窗口身份比对——SwiftUI 多窗口场景下该比对脆弱且无必要
        guard NSApp.modalWindow == nil else { return false }
        // 带 ⌘/⌃/⌥ 的组合键交给菜单与系统（⌘1、⌘R 等不应触发裁决/过滤）。
        // 注意只检查这三个修饰位：方向键自带 .function/.numericPad 位，不能用 flags.isEmpty（1A 教训）
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        // 文本输入中（网格搜索框等）一律放行，避免 j/k/数字/回车被吞
        let window = event.window ?? NSApp.keyWindow ?? viewerWindow
        if let editor = window?.firstResponder as? NSTextView, editor.isEditable {
            return false
        }

        // 按模式路由（spec §3.7）：翻阅 ←/→/Tab/Esc/裁决；网格/瀑布流/通读 方向键选择、⏎ 进入翻阅、J/K 换文件夹；1–4 切模式
        let key = Int(event.keyCode)
        if let modeIndex = [KeyCode.digit1, KeyCode.digit2, KeyCode.digit3, KeyCode.digit4].firstIndex(of: key) {
            guard browse.hasLocation else { return false }
            browse.setMode(BrowseMode.allCases[modeIndex])
            return true
        }
        if browse.mode == .flick {
            switch key {
            case KeyCode.left:
                viewer.go(-1)
                return true
            case KeyCode.right:
                viewer.go(+1)
                return true
            case KeyCode.tab:
                viewer.toggleRaw()
                return true
            case KeyCode.space:
                if let file = viewer.currentFile, FileKind.of(file) == .video {
                    NotificationCenter.default.post(name: .flickviewToggleVideoPlayPause, object: nil)
                    return true
                }
                return false
            case KeyCode.s, KeyCode.deleteBack, KeyCode.deleteForward, KeyCode.r:
                // 1C 裁决三件套（对话框进行中时放行，让回车/Esc 作用于对话框）
                guard !verdictPromptActive, viewer.currentFile != nil else { return false }
                switch key {
                case KeyCode.s: keepCurrent()
                case KeyCode.deleteBack, KeyCode.deleteForward: trashCurrent()
                default: renameCurrent()
                }
                return true
            case KeyCode.escape:
                returnToGrid()
                return true
            default:
                return false
            }
        }
        guard browse.hasLocation else { return false }
        switch key {
        case KeyCode.left, KeyCode.up:
            browse.selectedIndex = max(0, browse.selectedIndex - 1)
            return true
        case KeyCode.right, KeyCode.down:
            browse.selectedIndex = min(max(browse.items.count - 1, 0), browse.selectedIndex + 1)
            return true
        case KeyCode.returnKey:
            browse.enterFlick(at: browse.selectedIndex)
            return true
        case KeyCode.j:
            browse.nextFolder(+1)
            return true
        case KeyCode.k:
            browse.nextFolder(-1)
            return true
        default:
            return false
        }
    }

    // MARK: - 1C 裁决动作与输入

    /// 当前文件的裁决入口（键盘 S/⌫/R 与页脚按钮共用）
    func keepCurrent() {
        guard !verdictPromptActive, let file = viewer.currentFile else { return }
        verdictKeep(file)
    }

    func trashCurrent() {
        guard !verdictPromptActive, let file = viewer.currentFile else { return }
        Task {
            if await self.verdict.trash(file) {
                self.offerUndo("已移入废纸篓「\(file.lastPathComponent)」")
            }
        }
    }

    // MARK: - 删除撤销（4 秒内）

    @Published private(set) var undoOffer: String?
    private var undoTask: Task<Void, Never>?

    private func offerUndo(_ text: String) {
        undoOffer = text
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.undoOffer = nil
        }
    }

    func undoTrash() {
        undoTask?.cancel()
        undoOffer = nil
        let restored = verdict.lastTrash?.original
        Task {
            if await self.verdict.undoLastTrash(), let restored {
                if self.browse.mode == .flick { self.browse.rebuildQueue(anchor: restored) }
                self.showNotice("已撤销删除")
            } else {
                self.showNotice("请在废纸篓中恢复")
            }
        }
    }

    func renameCurrent() {
        guard !verdictPromptActive, let file = viewer.currentFile else { return }
        verdictRename(file)
    }

    /// ⭐/S：保留到 Kept（首次需面板授权 Kept 位置，一次即可）
    private func verdictKeep(_ url: URL) {
        guard verdict.keptReady else {
            promptKeptFolderThen(keepURL: url)
            return
        }
        // 输入框只放主文件名，扩展名由引擎补回（避免 a.md.md）
        promptText(title: "保留到 Kept", placeholder: url.deletingPathExtension().lastPathComponent) { [weak self] name in
            Task { await self?.verdict.keep(url, as: name) }
        }
    }

    /// R：原地重命名
    private func verdictRename(_ url: URL) {
        promptText(title: "重命名", placeholder: url.deletingPathExtension().lastPathComponent) { [weak self] name in
            Task { await self?.verdict.rename(url, to: name) }
        }
    }

    /// Kept 文件夹一次性授权（默认停在主目录，引导创建/选择 Kept）
    private func promptKeptFolderThen(keepURL: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        panel.message = "选择或创建 Kept 文件夹——保留的文件将复制到这里，仅需授权一次"
        panel.prompt = "设为 Kept"
        panel.begin { [weak self] response in
            guard response == .OK, let dir = panel.url else { return }
            guard let self, self.verdict.keptStore.configure(with: dir) else { return }
            self.promptText(title: "保留到 Kept", placeholder: keepURL.deletingPathExtension().lastPathComponent) { name in
                Task { await self.verdict.keep(keepURL, as: name) }
            }
        }
    }

    /// 键盘优先的文本输入对话框：回车确认、Esc 取消
    private func promptText(title: String, placeholder: String, onConfirm: @escaping (String) -> Void) {
        guard let window = viewerWindow ?? NSApp.keyWindow else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = placeholder
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        verdictPromptActive = true
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.verdictPromptActive = false
            guard response == .alertFirstButtonReturn else { return }
            onConfirm(field.stringValue)
        }
    }

    // MARK: - 窗口杂项

    func activateAsRegularApp() {
        if NSApp.activationPolicy() == .prohibited || NSApp.activationPolicy() == .accessory {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Picture View 式无级缩放：⌘ + 滚轮 / 触控板双指捏合（单页图片交由 ZoomPanImageView 围绕光标处理）
    func handleZoomEvent(_ event: NSEvent) -> Bool {
        guard NSApp.modalWindow == nil, browse.hasLocation else { return false }
        if browse.mode == .flick, let file = viewer.currentFile, FileKind.of(file) == .image, !viewer.showRaw {
            return false
        }
        switch event.type {
        case .scrollWheel:
            guard event.modifierFlags.contains(.command) else { return false }
            let raw = event.hasPreciseScrollingDeltas ? (-event.scrollingDeltaY * 0.004) : (event.deltaY * 0.06)
            if abs(raw) > 0.0001 {
                browse.adjustZoomContinuous(raw)
            }
            return true
        case .magnify:
            browse.adjustZoomContinuous(event.magnification * 0.85)
            return true
        default:
            return false
        }
    }
}

enum KeyCode {
    static let left = 123
    static let right = 124
    static let tab = 48
    static let space = 49
    static let escape = 53
    static let returnKey = 36
    static let up = 126
    static let down = 125
    static let j = 38
    static let k = 40
    static let digit1 = 18
    static let digit2 = 19
    static let digit3 = 20
    static let digit4 = 21
    static let digit5 = 23
    static let s = 1
    static let r = 15
    static let deleteBack = 51
    static let deleteForward = 117
}

/// 本地键盘拦截器：在事件分发前拦截 ←/→/Tab，其余全部放行（包括 WKWebView 内的滚动）
final class KeyboardInterceptor {
    var onKeyDown: ((NSEvent) -> Bool)?
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, self.onKeyDown?(event) == true { return nil }
            return event
        }
    }
}

/// ⌘+滚轮与触控板捏合拦截器（不被外层 ScrollView 或内层 WKWebView 吞掉）
final class ZoomGestureInterceptor {
    var onZoomEvent: ((NSEvent) -> Bool)?
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.onZoomEvent?(event) ?? false }
            return handled ? nil : event
        }
    }
}