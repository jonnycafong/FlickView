import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 原始文本视图（Tab 切换目标）。图片文件显示元信息而非二进制乱码。
struct RawTextView: View {
    let file: URL
    let caches: RenderCaches

    var body: some View {
        if Self.isImage(file) {
            ImageMetaView(file: file, caches: caches)
        } else {
            TextFileHost(file: file, caches: caches)
        }
    }

    static func isImage(_ file: URL) -> Bool {
        ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased())
    }
}

struct ImageMetaView: View {
    let file: URL
    let caches: RenderCaches

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.white.opacity(0.4))
            Text(file.lastPathComponent)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
            if let entry = caches.images.entry(for: file) {
                Text("\(Int(entry.pixelSize.width)) × \(Int(entry.pixelSize.height)) px · \(formattedSize)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
            } else {
                Text(formattedSize)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Text("图片无源码文本，此处显示元信息")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.35))
        }
    }

    private var formattedSize: String {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}

#if os(macOS)
struct TextFileHost: NSViewRepresentable {
    let file: URL
    let caches: RenderCaches

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.drawsBackground = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 36, height: 4)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        context.coordinator.lastFile = nil
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard context.coordinator.lastFile != file else { return }
        context.coordinator.lastFile = file

        guard let textView = scrollView.documentView as? NSTextView else { return }
        let content = caches.texts.content(for: file)
        textView.string = content
        textView.scroll(.zero)
    }

    final class Coordinator {
        var lastFile: URL?
    }
}
#else
struct TextFileHost: UIViewRepresentable {
    let file: URL
    let caches: RenderCaches

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.backgroundColor = .clear
        textView.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = UIColor(white: 0.85, alpha: 1)
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 36, bottom: 8, right: 36)
        // C1：单击 → chrome 显隐切换（滚动优先）
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.require(toFail: textView.panGestureRecognizer)
        textView.addGestureRecognizer(tap)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        guard context.coordinator.lastFile != file else { return }
        context.coordinator.lastFile = file

        let content = caches.texts.content(for: file)
        textView.text = content
        textView.setContentOffset(.zero, animated: false)
    }

    final class Coordinator: NSObject {
        var lastFile: URL?

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            NotificationCenter.default.post(name: .flickviewChromeToggle, object: nil)
        }
    }
}
#endif
