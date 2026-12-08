import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Picture View 全高左右分栏骨架：左栏直通顶底（自带红绿灯与二级头）+ 全高分割线 + 右栏（极简顶栏 + 主内容区）
struct BrowserWindow: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browse: BrowserModel
    @AppStorage("browse.sidebarWidth") private var sidebarWidth: Double = 212
    @State private var dragStartWidth: Double?
    @State private var dropHover: DropKind?

    enum DropKind {
        case folder
        case file
    }

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebarVisible {
                SidebarView(browse: browse)
                    .frame(width: CGFloat(sidebarWidth))
                    .clipped()
                    .transition(.move(edge: .leading))

                // 贯通顶底的分栏线 + 可拖拽调宽热区（180...340pt）
                ZStack {
                    Rectangle()
                        .fill(Color.fvSeparator)
                        .frame(width: 1)
                    Color.clear
                        .frame(width: 6)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside {
                                NSCursor.resizeLeftRight.push()
                            } else {
                                NSCursor.pop()
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    let base = dragStartWidth ?? sidebarWidth
                                    if dragStartWidth == nil { dragStartWidth = sidebarWidth }
                                    sidebarWidth = min(max(base + value.translation.width, 180), 340)
                                }
                                .onEnded { _ in
                                    dragStartWidth = nil
                                }
                        )
                }
            }

            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    if !model.isFullscreen {
                        TopBar(browse: browse)
                        Rectangle()
                            .fill(Color.fvSeparator.opacity(0.65))
                            .frame(height: 1)
                    }
                    mainArea
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

                // 全屏下鼠标移近屏顶时，以悬浮条浮现在系统全屏标题栏下方，彻底避免被红绿灯标题栏遮挡
                if model.isFullscreen && model.toolbarPeek {
                    TopBar(browse: browse)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.fvSeparator.opacity(0.8), lineWidth: 0.8)
                        )
                        .shadow(color: .black.opacity(0.28), radius: 10, y: 3)
                        .padding(.horizontal, 12)
                        .padding(.top, 38)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.16), value: model.toolbarPeek)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .background(Color.fvWindow)
        // 左右分栏同时直通标题栏高度（Picture View 全高分栏形态）
        .ignoresSafeArea(.container, edges: .top)
        .overlay { dropOverlay }
        .onDrop(of: [UTType.fileURL], delegate: BrowserDropDelegate(model: model, hover: $dropHover))
    }

    @ViewBuilder
    private var mainArea: some View {
        if !browse.hasLocation {
            EmptyBrowseView { model.openViaPanel() }
        } else {
            switch browse.mode {
            case .flick:
                FlickScreen(browse: browse)
            case .grid:
                CardGridView(browse: browse, masonry: false)
            case .masonry:
                CardGridView(browse: browse, masonry: true)
            case .read:
                ReadThroughView(browse: browse)
            }
        }
    }

    @ViewBuilder
    private var dropOverlay: some View {
        if let dropHover {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.accentColor.opacity(0.12))
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [9, 6]))
                Text(dropHover == .folder ? "松开即打开这个文件夹" : "松开在翻阅中打开")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.fvLabel)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(.fvControl).shadow(radius: 6, y: 2))
            }
            .padding(8)
            .allowsHitTesting(false)
        }
    }
}

/// 未打开任何位置时的主区（对齐 Picture View 空态：居中叠放照片图标 + 底部轻量打开按钮）
struct EmptyBrowseView: View {
    var onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack {
            VStack(spacing: 16) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 68, weight: .ultraLight))
                    .foregroundStyle(.fvSecondary.opacity(0.45))
            }
            VStack {
                Spacer()
                Button(action: onOpen) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                        Text("打开…")
                            .font(.system(size: 12.5))
                    }
                    .foregroundStyle(.fvSecondary.opacity(hovering ? 1.0 : 0.8))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(hovering ? Color.fvSeparator.opacity(0.6) : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .chromeButtonStyle()
                .keyboardShortcut("o", modifiers: .command)
                .onHover { hovering = $0 }
                .padding(.bottom, 34)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 拖放：文件夹 → 打开位置；文件 → 所在文件夹 + 翻阅定位（统一走 AppModel.handleDroppedURL）
struct BrowserDropDelegate: DropDelegate {
    let model: AppModel
    @Binding var hover: BrowserWindow.DropKind?

    func dropEntered(info: DropInfo) {
        hover = info.hasItemsConforming(to: [UTType.folder]) ? .folder : .file
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        hover = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        hover = nil
        guard let provider = info.itemProviders(for: [UTType.fileURL]).first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in model.handleDroppedURL(url) }
        }
        return true
    }
}
