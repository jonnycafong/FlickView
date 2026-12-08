import Foundation
import SwiftUI

enum EdgeHintKind: String {
    case first
    case last
    case trashed
    /// iOS：授权文件夹内的文件不真删，只从收件箱隐藏
    case hidden
    case kept
    case renamed
    case keepFailed
    case trashFailed
    case renameFailed

    var label: String {
        switch self {
        case .first: return "已是第一个文件"
        case .last: return "已是最后一个文件"
        case .trashed:
            #if os(macOS)
            return "已移入废纸篓（可在 Finder 撤销）"
            #else
            return "已移入 Trash 文件夹"
            #endif
        case .hidden: return "已从收件箱隐藏（可在来源管理中恢复）"
        case .kept: return "已保留到 Kept"
        case .renamed: return "已重命名"
        case .keepFailed: return "保留失败，文件未改动"
        case .trashFailed: return "删除失败，文件未改动"
        case .renameFailed: return "重命名失败（名称无效或已存在）"
        }
    }
}

@MainActor
final class ViewerModel: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published private(set) var index: Int = 0
    @Published var showRaw = false
    @Published private(set) var edgeHint: EdgeHintKind?
    /// 1C：队列清空完成态（队列内全部文件被裁决后为 true；仅由裁决/修剪触发，open/close 均复位）
    @Published private(set) var queueCompleted = false
    /// 循环翻阅：首尾相接，不弹边界提示
    var loops = false

    /// 自测用：最近一次边界提示触发时间
    private(set) var lastEdgeHintAt: Date?

    private var registry: RendererRegistry?
    private var caches: RenderCaches?
    private var hintTask: Task<Void, Never>?

    var currentFile: URL? {
        files.indices.contains(index) ? files[index] : nil
    }

    /// 查看器是否应处于展示态：有当前文件，或停留在完成态（iOS 导航绑定用）
    var isPresenting: Bool {
        currentFile != nil || queueCompleted
    }

    var positionLabel: String {
        files.isEmpty ? "0 / 0" : "\(index + 1) / \(files.count)"
    }

    func open(files: [URL], anchor: URL, registry: RendererRegistry, caches: RenderCaches) {
        self.registry = registry
        self.caches = caches
        self.files = files
        self.index = max(0, files.firstIndex(of: anchor) ?? 0)
        showRaw = false
        queueCompleted = false
        prepareNeighborhood()
    }

    /// 退出查看器：清空队列与完成态，并释放渲染缓存
    func close() {
        files = []
        index = 0
        showRaw = false
        queueCompleted = false
        caches?.evictAll(keeping: [])
    }

    /// ←/→ 翻页；越界时显示边界提示而非空窗
    func go(_ delta: Int) {
        var next = index + delta
        if !files.indices.contains(next) {
            guard loops, !files.isEmpty else {
                flashEdge(delta > 0 ? .last : .first)
                return
            }
            next = ((next % files.count) + files.count) % files.count
        }
        index = next
        showRaw = false
        prepareNeighborhood()
    }

    /// iOS 滑动翻页：直接定位索引（越界忽略，边界提示由调用方显式触发）
    func setIndex(_ i: Int) {
        guard files.indices.contains(i), i != index else { return }
        index = i
        showRaw = false
        prepareNeighborhood()
    }

    /// 边界提示的显式触发（iOS 滑动越过首/尾时调用，配合系统回弹）
    func flashEdgeHint(_ kind: EdgeHintKind) {
        flashEdge(kind)
    }

    func toggleRaw() {
        guard currentFile != nil else { return }
        showRaw.toggle()
    }

    /// 1F-A 点击翻页：与 ←/→ 完全同一入口（go ±1 → 越界边界提示 → ±1 预加载）
    func pageByClick(side: String) {
        go(side == "left" ? -1 : +1)
    }

    /// 1C 裁决：把指定文件移出队列，留在当前索引（即自动前进）；队列清空 → 完成态
    /// 返回移出的文件（供裁决落盘回调），文件不在队列返回 nil
    @discardableResult
    func removeAndAdvance(_ url: URL) -> URL? {
        guard let idx = files.firstIndex(of: url) else { return nil }
        var remaining = files
        remaining.remove(at: idx)
        files = remaining
        if remaining.isEmpty {
            index = 0
            queueCompleted = true
        } else {
            queueCompleted = false
            index = min(idx, remaining.count - 1)
            showRaw = false
            prepareNeighborhood()
        }
        return url
    }

    /// 重扫后修剪队列：只移除已不存在的文件，顺序不变、不补回已裁决的文件；
    /// 当前文件仍在则锚定它，否则停在原位置（即自动前进）
    func prune(keeping valid: Set<URL>) {
        guard !files.isEmpty else { return }
        let current = currentFile
        let remaining = files.filter { valid.contains($0) }
        guard remaining != files else { return }
        files = remaining
        if remaining.isEmpty {
            index = 0
            queueCompleted = true
            return
        }
        if let current, let kept = remaining.firstIndex(of: current) {
            index = kept
        } else {
            index = min(index, remaining.count - 1)
            showRaw = false
        }
        prepareNeighborhood()
    }

    /// 1C 裁决：队列重命名——文件仍在队列，仅刷新展示
    func noteRenamed(_ oldURL: URL, newURL: URL) {
        guard let idx = files.firstIndex(of: oldURL) else { return }
        files[idx] = newURL
        if index == idx {
            showRaw = false
            prepareNeighborhood()
        }
    }

    /// 预加载相邻各 1 个文件，并驱逐窗口外的缓存
    private func prepareNeighborhood() {
        guard let registry, let caches else { return }
        let neighborhood = [index - 1, index, index + 1]
            .filter { files.indices.contains($0) }
            .map { files[$0] }
        registry.prepare(neighborhood)
        caches.evictAll(keeping: Set(neighborhood))
    }

    private func flashEdge(_ kind: EdgeHintKind) {
        edgeHint = kind
        lastEdgeHintAt = Date()
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            self?.edgeHint = nil
        }
    }
}
