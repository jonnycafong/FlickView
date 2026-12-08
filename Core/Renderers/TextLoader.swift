import Foundation

/// 文本文件读取：按字节上限截断（修正到合法 UTF-8 边界），非 UTF-8 字节容错替换
enum TextLoader {
    static let maxBytes = 2_000_000

    static func load(_ url: URL, maxBytes: Int = maxBytes) -> (text: String, truncated: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ("", false) }
        defer { try? handle.close() }
        // 多读 1 字节用于判断是否超限
        let data = (try? handle.read(upToCount: maxBytes + 1)) ?? Data()
        guard data.count > maxBytes else {
            return (String(decoding: data, as: UTF8.self), false)
        }
        var cut = data.prefix(maxBytes)
        // 退回到 UTF-8 字符起始字节（续字节形如 10xxxxxx），最多退 3 字节
        var back = 0
        while back < 3, let last = cut.last, (last & 0b1100_0000) == 0b1000_0000 {
            cut = cut.dropLast()
            back += 1
        }
        if let lead = cut.last, lead >= 0b1100_0000 {
            // 末尾是一个多字节字符的首字节但后续字节已被截掉
            let needed = lead >= 0b1111_0000 ? 4 : lead >= 0b1110_0000 ? 3 : 2
            if back + 1 < needed { cut = cut.dropLast() }
        }
        return (String(decoding: cut, as: UTF8.self), true)
    }
}
