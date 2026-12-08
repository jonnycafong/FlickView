import Foundation

/// 收件箱条目（双端共用：macOS 订阅扫描 / iOS 订阅+导入副本）
struct InboxEntry: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let name: String
    let size: Int64
    let mtime: Date
    let badge: String

    var batchLabel: String = ""
}

/// 格式筛选（数字键 1-5 / 触屏筛选栏共用）
enum FormatFilter: Int, CaseIterable {
    case all = 1, markdown, html, image, json

    var label: String {
        switch self {
        case .all: return "全部"
        case .markdown: return "MD"
        case .html: return "HTML"
        case .image: return "图片"
        case .json: return "JSON"
        }
    }

    func matches(badge: String) -> Bool {
        switch self {
        case .all: return true
        case .markdown: return badge == "MD"
        case .html: return badge == "HTML"
        case .image: return badge == "IMG"
        case .json: return badge == "JSON"
        }
    }
}
