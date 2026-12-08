import Foundation
import CryptoKit

/// 缩略图缓存键：路径 + 修改时间（文件变了就失效）+ 尺寸档 + 主题
struct ThumbnailKey: Hashable {
    let path: String
    let mtime: TimeInterval
    let bucket: Int
    let theme: String

    static let buckets = [160, 240, 360, 540, 810]

    /// 取 ≥ 所需像素宽度的最小档，超出取最大档
    static func bucket(forPixelWidth width: CGFloat) -> Int {
        buckets.first { CGFloat($0) >= width } ?? buckets.last!
    }

    var cacheFileName: String {
        let digest = SHA256.hash(data: Data("\(path)|\(mtime)|\(bucket)|\(theme)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".png"
    }
}
