import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Word / RTF / OpenDocument：交给系统文本引擎读出带格式的正文。
enum DocumentLoader {
    static let maxBytes: Int64 = 20_000_000

    static func attributedString(at url: URL) -> NSAttributedString? {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        guard size <= maxBytes else { return nil }
        return try? NSAttributedString(url: url, options: [:], documentAttributes: nil)
    }

    static func plainText(at url: URL) -> String? {
        let text = attributedString(at: url)?.string
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}

/// 阅读时的纸色。通读卡片是白底，翻阅跟随窗口主题。
enum DocumentPaper {
    case matchingTheme
    case light
}

final class DocumentRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .document, badge: "DOC", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        AnyView(DocumentView(file: file))
    }
}

struct DocumentView: View {
    let file: URL
    var paper: DocumentPaper = .matchingTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var text: NSAttributedString?
    @State private var failed = false

    var body: some View {
        Group {
            if let text {
                DocumentTextHost(
                    text: DocumentInk.adapt(text, paper: paper, scheme: colorScheme),
                    revision: colorScheme == .dark ? 1 : 0
                )
            } else if failed {
                DocumentFailure(file: file)
            } else {
                ProgressView("正在打开文档…")
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: file) {
            let url = file
            let loaded = await Task.detached(priority: .userInitiated) {
                DocumentLoader.attributedString(at: url)
            }.value
            text = loaded
            failed = loaded == nil
        }
    }
}

private struct DocumentFailure: View {
    let file: URL

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tertiary)
            Text(file.lastPathComponent)
                .font(.system(size: 15, weight: .medium))
            Text("这份文档打不开")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            #if os(macOS)
            Button("用默认应用打开") {
                NSWorkspace.shared.open(file)
            }
            #endif
        }
    }
}

#if os(macOS)
enum DocumentInk {
    static func adapt(_ source: NSAttributedString, paper: DocumentPaper, scheme: ColorScheme) -> NSAttributedString {
        let darkPaper = paper == .matchingTheme && scheme == .dark
        let ink: NSColor = darkPaper ? .labelColor : .textColor
        let result = NSMutableAttributedString(attributedString: source)
        let full = NSRange(location: 0, length: result.length)
        result.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            guard let color = value as? NSColor, let luminance = luminance(of: color) else {
                result.addAttribute(.foregroundColor, value: ink, range: range)
                return
            }
            let washedOut = darkPaper ? luminance < 0.45 : luminance > 0.82
            if washedOut {
                result.addAttribute(.foregroundColor, value: ink, range: range)
            }
        }
        result.enumerateAttribute(.backgroundColor, in: full) { value, range, _ in
            guard let color = value as? NSColor, let luminance = luminance(of: color) else { return }
            if luminance > 0.9 || luminance < 0.08 {
                result.removeAttribute(.backgroundColor, range: range)
            }
        }
        return result
    }

    private static func luminance(of color: NSColor) -> CGFloat? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    }
}

private struct DocumentTextHost: NSViewRepresentable {
    let text: NSAttributedString
    let revision: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.allowsUndo = false
        textView.delegate = context.coordinator
        textView.textContainerInset = NSSize(width: 36, height: 28)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.containerSize = NSSize(
            width: scroll.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        scroll.documentView = textView
        apply(text, revision: revision, to: textView, coordinator: context.coordinator)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        apply(text, revision: revision, to: textView, coordinator: context.coordinator)
    }

    private func apply(_ text: NSAttributedString, revision: Int, to textView: NSTextView, coordinator: Coordinator) {
        let signature = text.string.hashValue
        guard coordinator.signature != signature || coordinator.revision != revision else { return }
        coordinator.signature = signature
        coordinator.revision = revision
        textView.textStorage?.setAttributedString(text)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var signature: Int?
        var revision: Int?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL else { return false }
            NSWorkspace.shared.open(url)
            return true
        }
    }
}
#else
enum DocumentInk {
    static func adapt(_ source: NSAttributedString, paper: DocumentPaper, scheme: ColorScheme) -> NSAttributedString {
        source
    }
}

private struct DocumentTextHost: UIViewRepresentable {
    let text: NSAttributedString
    let revision: Int

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 28, left: 20, bottom: 28, right: 20)
        view.attributedText = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.attributedText = text
    }
}
#endif
