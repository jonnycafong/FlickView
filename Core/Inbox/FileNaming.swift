import Foundation

/// 裁决（保留/重命名）与导入共用的文件命名规则——双端唯一实现
enum FileNaming {
    /// 用户输入 → 最终文件名：补回原扩展名；输入已自带同一扩展名时不重复追加。
    /// 路径分隔符替换为「-」防止写出目标目录；空白或以「.」开头（隐藏文件）返回 nil
    static func fileName(fromInput input: String, originalExtension ext: String) -> String? {
        var stem = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if !ext.isEmpty {
            let suffix = "." + ext.lowercased()
            if stem.lowercased().hasSuffix(suffix) {
                stem = String(stem.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        guard !stem.isEmpty, !stem.hasPrefix(".") else { return nil }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// 目录内不冲突的文件名：重名时追加「 2」「 3」…（无扩展名不留尾点）
    static func uniqueName(
        for name: String, in directory: URL, fileManager: FileManager = .default
    ) -> String {
        func exists(_ candidate: String) -> Bool {
            fileManager.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }
        guard exists(name) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for n in 2...9999 {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !exists(candidate) { return candidate }
        }
        return "\(stem) \(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    /// 便捷：目录内不冲突的目标 URL
    static func uniqueURL(for name: String, in directory: URL) -> URL {
        directory.appendingPathComponent(uniqueName(for: name, in: directory))
    }
}
