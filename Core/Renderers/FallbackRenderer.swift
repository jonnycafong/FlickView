import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 未知扩展名兜底：文件名、大小与提示
final class FallbackRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .other, badge: "EXT", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        AnyView(FallbackView(file: file, onPagingTap: onPagingTap))
    }

    override func prepare(for file: URL) {
        _ = caches.texts.content(for: file)
    }
}

struct FallbackView: View {
    let file: URL
    var onPagingTap: ((String) -> Void)?

    var body: some View {
        GeometryReader { geo in
            fallbackContent
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { }  // 吞双击
                .onTapGesture(count: 1) { point in
                    onPagingTap?(point.x < geo.size.width / 2 ? "left" : "right")
                }
        }
    }

    private var fallbackContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "questionmark.folder")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text(file.lastPathComponent)
                .font(.system(size: 17, weight: .medium, design: .monospaced))
                .foregroundStyle(.fvLabel)
            HStack(spacing: 10) {
                Text(".\(file.pathExtension.isEmpty ? "（无扩展名）" : file.pathExtension)")
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.fvControl))
                Text(formattedSize)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Text("FlickView 暂不支持预览此格式")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            #if os(macOS)
            HStack(spacing: 12) {
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
                Button("用默认应用打开") {
                    NSWorkspace.shared.open(file)
                }
            }
            .controlSize(.regular)
            .padding(.top, 6)
            #else
            ShareLink(item: file) {
                Text("分享 / 用其他应用打开")
                    .font(.system(size: 14))
            }
            .padding(.top, 6)
            #endif
        }
    }

    private var formattedSize: String {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}
