import Foundation

/// 文件分类：渲染分发、徽标、筛选的唯一依据（扩展名优先，少数无扩展名文件按文件名识别）
enum FileKind: String, CaseIterable, Codable {
    case markdown, html, pdf, code, json, image, video, document, other

    static let markdownExtensions: Set<String> = ["md", "markdown"]
    static let htmlExtensions: Set<String> = ["html", "htm", "xhtml", "shtml"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg"]
    /// 原生 AVFoundation 支持硬件解码的常见视频格式
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    /// Word / RTF / OpenDocument。系统文本引擎直接读出正文，不走「暂不支持」。
    static let documentExtensions: Set<String> = ["doc", "docx", "rtf", "odt"]
    /// 代码与纯文本（spec §4.2，加上 agent 常见的说明、字幕、配置）
    static let codeExtensions: Set<String> = [
        "py", "js", "mjs", "ts", "tsx", "jsx", "swift", "go", "rs", "java", "kt", "c", "h", "cpp", "m",
        "sh", "zsh", "bash", "rb", "php", "css", "scss", "less", "yaml", "yml", "toml", "ini", "sql",
        "patch", "diff", "txt", "text", "log", "csv", "tsv", "xml", "vue", "svelte", "dockerfile", "makefile",
        "rst", "rest", "adoc", "asciidoc", "asc", "tex", "latex", "org", "mdx", "mdc",
        "srt", "vtt", "env", "conf", "cfg", "properties", "jsonl", "ndjson", "bib", "ipynb",
        "plist", "strings", "gradle", "proto", "graphql", "gql",
    ]
    /// 无扩展名、按文件名识别的代码文件（小写比较）
    static let codeFileNames: Set<String> = ["dockerfile", "makefile"]
    /// 无扩展名的说明文本（README、LICENSE 等），按纯文本阅读
    static let plainFileNames: Set<String> = [
        "readme", "license", "licence", "changelog", "authors", "contributing", "notice", "copying",
    ]

    static func of(_ url: URL) -> FileKind {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()
        if ext.isEmpty {
            if codeFileNames.contains(name) || plainFileNames.contains(name) { return .code }
            return .other
        }
        if markdownExtensions.contains(ext) { return .markdown }
        if htmlExtensions.contains(ext) { return .html }
        if ext == "pdf" { return .pdf }
        if ext == "json" { return .json }
        if imageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }
        if documentExtensions.contains(ext) { return .document }
        if codeExtensions.contains(ext) { return .code }
        return .other
    }

    /// 该类型对应的扩展名（满足 CardRenderer.supportedExtensions 协议）
    var extensions: Set<String> {
        switch self {
        case .markdown: return Self.markdownExtensions
        case .html: return Self.htmlExtensions
        case .pdf: return ["pdf"]
        case .json: return ["json"]
        case .image: return Self.imageExtensions
        case .video: return Self.videoExtensions
        case .code: return Self.codeExtensions
        case .document: return Self.documentExtensions
        case .other: return []
        }
    }

    /// 卡片/底栏徽标：代码、图片与视频显示具体扩展名（无扩展名用文件名），最长 6 字符
    static func badge(for url: URL) -> String {
        switch of(url) {
        case .markdown: return "MD"
        case .html: return "HTML"
        case .pdf: return "PDF"
        case .json: return "JSON"
        case .document:
            let ext = url.pathExtension
            let raw = ext.isEmpty ? url.lastPathComponent : ext
            return String(raw.uppercased().prefix(6))
        case .other: return "FILE"
        case .code, .image, .video:
            let ext = url.pathExtension
            let raw = ext.isEmpty ? url.lastPathComponent : ext
            return String(raw.uppercased().prefix(6))
        }
    }

    var filterLabel: String {
        switch self {
        case .markdown: return "Markdown"
        case .html: return "HTML"
        case .document: return "文档"
        case .pdf: return "PDF"
        case .code: return "代码与文本"
        case .json: return "JSON"
        case .image: return "图片"
        case .video: return "视频"
        case .other: return "其他"
        }
    }

    /// highlight.js 语言名；纯文本类返回 nil（不做语法高亮）
    static func highlightLanguage(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()
        if ext.isEmpty {
            if plainFileNames.contains(name) { return nil }
            if codeFileNames.contains(name) { return name }
        }
        switch ext {
        case "py": return "python"
        case "js", "mjs", "jsx": return "javascript"
        case "ts", "tsx": return "typescript"
        case "sh", "zsh", "bash": return "bash"
        case "yml", "yaml": return "yaml"
        case "patch", "diff": return "diff"
        case "txt", "text", "log", "csv", "tsv", "rst", "rest", "adoc", "asciidoc", "asc",
             "tex", "latex", "org", "mdx", "mdc", "srt", "vtt", "env", "conf", "cfg",
             "properties", "jsonl", "ndjson", "bib", "ipynb", "plist", "strings", "nfo":
            return nil
        case "rs": return "rust"
        case "kt": return "kotlin"
        case "rb": return "ruby"
        case "m": return "objectivec"
        case "h": return "c"
        case "vue", "svelte": return "xml"
        default: return ext.isEmpty ? nil : ext
        }
    }
}
