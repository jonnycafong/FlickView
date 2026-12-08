import SwiftUI

/// 缩略图：出现时向 ThumbnailService 申请并标记可见，消失时标记不可见；未生成时显示骨架
struct ThumbnailImage: View {
    @EnvironmentObject var model: AppModel
    let item: BrowseItem
    /// 显示宽度（pt），用于选择尺寸档
    let width: CGFloat
    var contentMode: ContentMode = .fill
    @State private var entry: ThumbnailEntry?

    var body: some View {
        ZStack {
            if let entry {
                ThumbnailEntryView(entry: entry, kind: item.kind, contentMode: contentMode)
            } else {
                ThumbnailSkeleton(kind: item.kind)
            }
        }
        // 文件改写（mtime 变）或主题切换时重新申请：键里含 mtime 与主题，旧图不会冒充新图
        .task(id: "\(item.url.path)|\(item.mtime.timeIntervalSince1970)|\(model.theme.resolvedRenderTheme)") {
            let scale = model.viewerWindow?.backingScaleFactor ?? 2
            entry = model.thumbnails.entry(
                for: item.url, kind: item.kind, mtime: item.mtime,
                pixelWidth: width * scale, theme: model.theme.resolvedRenderTheme
            )
            model.thumbnails.setVisible(item.url, true)
        }
        .onDisappear {
            model.thumbnails.setVisible(item.url, false)
        }
    }
}

private struct ThumbnailEntryView: View {
    @ObservedObject var entry: ThumbnailEntry
    let kind: FileKind
    let contentMode: ContentMode

    var body: some View {
        if let image = entry.image {
            // 文档缩略图保留顶部（标题在上），超出部分从下方裁掉
            GeometryReader { geo in
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    .clipped()
            }
            .transition(.opacity)
        } else if entry.failed {
            ThumbnailSkeleton(kind: kind, showsIcon: true)
        } else {
            ThumbnailSkeleton(kind: kind)
        }
    }
}

/// 生成中 / 无法生成时的占位
struct ThumbnailSkeleton: View {
    let kind: FileKind
    var showsIcon = false

    static func symbol(for kind: FileKind) -> String {
        switch kind {
        case .markdown: return "doc.richtext"
        case .html: return "globe"
        case .pdf: return "doc.text"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .json: return "curlybraces"
        case .image: return "photo"
        case .video: return "film"
        case .document: return "doc.richtext"
        case .other: return "doc"
        }
    }

    var body: some View {
        ZStack {
            Rectangle().fill(Color.fvSeparator.opacity(0.35))
            Image(systemName: Self.symbol(for: kind))
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.fvSecondary.opacity(showsIcon ? 0.8 : 0.35))
        }
    }
}
