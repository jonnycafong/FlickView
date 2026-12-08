import Foundation

/// 一个已订阅的文件夹（security-scoped bookmark 持久化）
struct Subscription: Identifiable, Codable, Equatable {
    let id: UUID
    /// 创建书签时的原始路径（仅展示用；访问一律走书签解析）
    var displayPath: String
    var bookmarkData: Data
    var addedAt: Date
    /// 书签是否带 security scope（容器内路径不需要也无法创建带作用域书签）
    var scoped: Bool

    var displayName: String {
        (displayPath as NSString).lastPathComponent
    }
}
