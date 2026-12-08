import UIKit

/// 把分享来的文件复制进 App Group 暂存区。主 app 回到前台后收进「导入」。
final class ShareViewController: UIViewController {
    static let appGroupID = "group.com.jonnyca.flickview"
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .body)
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
        statusLabel.text = "导入中…"
        processAttachments()
    }

    private func processAttachments() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finish(imported: 0, failure: "无法读取分享内容")
            return
        }
        let providers = items.flatMap { $0.attachments ?? [] }
            .filter { $0.hasItemConformingToTypeIdentifier("public.file-url") || $0.hasItemConformingToTypeIdentifier("public.data") }
        guard !providers.isEmpty else {
            finish(imported: 0, failure: "没有可导入的文件")
            return
        }
        guard let staging = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID)?
            .appendingPathComponent("ShareInbox", isDirectory: true) else {
            finish(imported: 0, failure: "共享容器不可用。请确认主 app 与扩展使用同一个 App Group。")
            return
        }
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let group = DispatchGroup()
        let lock = NSLock()
        var imported = 0
        var failed: [String] = []
        for provider in providers {
            group.enter()
            let type = provider.hasItemConformingToTypeIdentifier("public.file-url") ? "public.file-url" : "public.data"
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                defer { group.leave() }
                guard let fileURL = Self.url(from: item) else {
                    lock.lock(); failed.append("未知文件"); lock.unlock()
                    return
                }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                    lock.lock(); failed.append(fileURL.lastPathComponent); lock.unlock()
                    return
                }
                let gained = fileURL.startAccessingSecurityScopedResource()
                defer { if gained { fileURL.stopAccessingSecurityScopedResource() } }
                let destination = staging.appendingPathComponent(Self.uniqueName(for: fileURL.lastPathComponent, in: staging))
                if (try? FileManager.default.copyItem(at: fileURL, to: destination)) != nil {
                    lock.lock(); imported += 1; lock.unlock()
                } else {
                    lock.lock(); failed.append(fileURL.lastPathComponent); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.finish(imported: imported, failure: failed.isEmpty ? nil : failed.joined(separator: "、"))
        }
    }

    private func finish(imported: Int, failure: String?) {
        if imported == 0 {
            statusLabel.text = failure ?? "没有导入文件"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.extensionContext?.cancelRequest(withError: NSError(
                    domain: "com.jonnyca.flickview.share", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "没有可导入的文件"]
                ))
            }
        } else {
            statusLabel.text = "已导入 \(imported) 个文件。打开 FlickView 即可在「导入」里查看。"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        }
    }

    private static func url(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL { return url }
        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
        return nil
    }

    private static func uniqueName(for name: String, in directory: URL) -> String {
        let direct = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: direct.path) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for n in 2...999 {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        return name
    }
}
