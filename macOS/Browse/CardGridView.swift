import ImageIO
import SwiftUI

/// 网格 / 瀑布流（spec §3.3）：卡片 = 真实缩略图 + 类型徽标 + 文件名(大小)；单击选中，再次单击/双击/⏎ 进入翻阅
struct CardGridView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var browse: BrowserModel
    let masonry: Bool

    static let baseWidth: CGFloat = 200
    static let spacing: CGFloat = 8

    private var cardWidth: CGFloat { Self.baseWidth * browse.zoom }

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(sections, id: \.title) { section in
                            if browse.filter.includeSubfolders {
                                SectionTitle(text: section.title)
                            }
                            if masonry {
                                MasonryColumns(
                                    items: section.items, columns: columnCount(geo.size.width),
                                    cardWidth: columnWidth(geo.size.width), card: card
                                )
                            } else {
                                // 按实际宽度算列数与卡宽（卡片填满格子，不留大空隙）
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.fixed(columnWidth(geo.size.width)), spacing: Self.spacing),
                                                   count: columnCount(geo.size.width)),
                                    alignment: .leading,
                                    spacing: Self.spacing
                                ) {
                                    ForEach(section.items) { item in card(item, columnWidth(geo.size.width)) }
                                }
                            }
                        }
                        if browse.isTruncated {
                            Text("已展示前 \(BrowserModel.maxRecursiveItems) 个文件，可展开左侧子文件夹查看更细目录")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.fvSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                        }
                    }
                    .padding(10)
                }
                .onChange(of: browse.selectedIndex) { _, index in
                    guard browse.items.indices.contains(index) else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(browse.items[index].id, anchor: .center)
                    }
                }
            }
        }
        .overlay {
            if browse.items.isEmpty { EmptyFilterResult(browse: browse) }
        }
    }

    private struct Section {
        let title: String
        let items: [BrowseItem]
    }

    /// 开启「扫描子文件夹」时按相对目录分段（顺序沿用列表顺序）
    private var sections: [Section] {
        guard browse.filter.includeSubfolders else { return [Section(title: "", items: browse.items)] }
        let folderName = browse.browser?.selected.lastPathComponent ?? ""
        var order: [String] = []
        var groups: [String: [BrowseItem]] = [:]
        for item in browse.items {
            if groups[item.relativeDirectory] == nil { order.append(item.relativeDirectory) }
            groups[item.relativeDirectory, default: []].append(item)
        }
        return order.map { rel in
            Section(title: rel.isEmpty ? folderName : "\(folderName) / \(rel)", items: groups[rel] ?? [])
        }
    }

    private func columnCount(_ width: CGFloat) -> Int {
        max(1, Int((width - 20 + Self.spacing) / (cardWidth + Self.spacing)))
    }

    private func columnWidth(_ width: CGFloat) -> CGFloat {
        let n = CGFloat(columnCount(width))
        return (width - 20 - (n - 1) * Self.spacing) / n
    }

    private func card(_ item: BrowseItem, _ width: CGFloat) -> some View {
        let index = browse.items.firstIndex(of: item) ?? 0
        return ThumbnailCard(
            item: item, width: width, masonry: masonry,
            isSelected: index == browse.selectedIndex,
            isKept: model.verdict.keptOriginals.contains(item.url)
        )
        .id(item.id)
        .onTapGesture(count: 2) { browse.enterFlick(at: index) }
        .onTapGesture {
            if browse.selectedIndex == index {
                browse.enterFlick(at: index)
            } else {
                browse.selectedIndex = index
            }
        }
    }
}

/// 一张卡片
struct ThumbnailCard: View {
    let item: BrowseItem
    let width: CGFloat
    let masonry: Bool
    let isSelected: Bool
    let isKept: Bool
    @State private var aspect: CGFloat?

    var body: some View {
        VStack(spacing: 5) {
            ThumbnailImage(item: item, width: width, contentMode: .fill)
                .frame(width: width, height: width * faceAspect)
                .background(item.kind == .image || item.kind == .video ? Color.black.opacity(0.12) : Color.white.opacity(0.92))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    if item.kind == .video {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 32, weight: .regular))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(color: .black.opacity(0.45), radius: 5, y: 1)
                    }
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if item.kind != .image {
                        Badge(text: FileKind.badge(for: item.url)).padding(5)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isKept {
                        Text("★ 已保留")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.green))
                            .padding(5)
                    }
                }
            Text("\(item.name) (\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)))")
                .font(.system(size: 11))
                .foregroundStyle(.fvSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .task(id: item.id) {
            guard masonry else { return }
            aspect = await MasonryAspect.aspect(for: item)
        }
    }

    /// 网格固定 4:3 竖版；瀑布流按内容比例（图片取像素比例，文档按长度估算，上限 1.7）
    private var faceAspect: CGFloat {
        masonry ? (aspect ?? MasonryAspect.estimate(for: item)) : 4.0 / 3.0
    }
}

/// 瀑布流卡片高宽比
enum MasonryAspect {
    static let maxDocument: CGFloat = 1.7

    /// 无需读文件的估算（图片先按 3:4，文档按大小）
    static func estimate(for item: BrowseItem) -> CGFloat {
        switch item.kind {
        case .image: return 0.75
        case .video: return 0.5625
        case .pdf: return 1.414
        default: return min(max(0.9 + CGFloat(item.size) / 6000, 1.0), maxDocument)
        }
    }

    /// 图片读取文件头的像素尺寸（不解码）
    static func aspect(for item: BrowseItem) async -> CGFloat {
        guard item.kind == .image else { return estimate(for: item) }
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
                  let h = props[kCGImagePropertyPixelHeight] as? CGFloat, w > 0 else { return 0.75 }
            return min(max(h / w, 0.3), 3)
        }.value
    }
}

/// 瀑布流：按估算高度把卡片分到最矮的一列；每列是 LazyVStack（只渲染可见卡片）
private struct MasonryColumns<Card: View>: View {
    let items: [BrowseItem]
    let columns: Int
    let cardWidth: CGFloat
    let card: (BrowseItem, CGFloat) -> Card

    var body: some View {
        let distributed = distribute()
        HStack(alignment: .top, spacing: CardGridView.spacing) {
            ForEach(0..<columns, id: \.self) { column in
                LazyVStack(spacing: CardGridView.spacing) {
                    ForEach(distributed[column]) { item in card(item, cardWidth) }
                }
                .frame(width: cardWidth)
            }
        }
    }

    private func distribute() -> [[BrowseItem]] {
        var result = Array(repeating: [BrowseItem](), count: columns)
        var heights = Array(repeating: CGFloat(0), count: columns)
        for item in items {
            let shortest = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            result[shortest].append(item)
            heights[shortest] += MasonryAspect.estimate(for: item) * cardWidth + 30
        }
        return result
    }
}

struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.62)))
    }
}

private struct SectionTitle: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "folder")
            .font(.system(size: 12))
            .foregroundStyle(.fvSecondary)
            .padding(.top, 4)
    }
}

/// 筛选/搜索为空（spec §3.5 文案）
struct EmptyFilterResult: View {
    @ObservedObject var browse: BrowserModel

    var body: some View {
        if browse.selectedFolderUnreadable {
            Label("无法读取这个文件夹", systemImage: "lock")
                .font(.system(size: 13))
                .foregroundStyle(.fvSecondary)
        } else if browse.isScanning {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在扫描文件夹…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.fvSecondary)
            }
        } else {
            filterMessage
        }
    }

    private var filterMessage: some View {
        VStack(spacing: 12) {
            Text(browse.searchText.isEmpty ? "这个文件夹里没有符合筛选的文件" : "没有文件名或内容包含「\(browse.searchText)」")
                .font(.system(size: 13))
                .foregroundStyle(.fvSecondary)
            if browse.filter.kinds != Set(FileKind.allCases) || !browse.searchText.isEmpty {
                Button("显示全部类型") {
                    browse.searchText = ""
                    var filter = browse.filter
                    filter.kinds = Set(FileKind.allCases)
                    browse.filter = filter
                }
            }
        }
    }
}
