import Foundation

/// 待生成任务的调度规则：可见优先（同优先级先来先服务），长时间不可见的任务出队
struct ThumbnailQueue {
    struct Job {
        let key: ThumbnailKey
        let url: URL
        let kind: FileKind
        var visible: Bool
        /// 最近一次变为不可见（或入队）的时间
        var invisibleSince: Date
        let order: Int
        /// 等待磁盘缓存检查完成（检查期间不出队生成，但先占住请求顺序）
        var held: Bool
    }

    private(set) var pending: [Job] = []
    private var nextOrder = 0
    let staleAfter: TimeInterval

    init(staleAfter: TimeInterval) {
        self.staleAfter = staleAfter
    }

    func contains(_ key: ThumbnailKey) -> Bool {
        pending.contains { $0.key == key }
    }

    mutating func enqueue(key: ThumbnailKey, url: URL, kind: FileKind, visible: Bool, held: Bool = false, now: Date = Date()) {
        guard !contains(key) else { return }
        pending.append(Job(key: key, url: url, kind: kind, visible: visible, invisibleSince: now, order: nextOrder, held: held))
        nextOrder += 1
    }

    mutating func release(_ key: ThumbnailKey) {
        for index in pending.indices where pending[index].key == key {
            pending[index].held = false
        }
    }

    mutating func remove(_ key: ThumbnailKey) {
        pending.removeAll { $0.key == key }
    }

    mutating func setVisible(_ url: URL, _ visible: Bool, now: Date = Date()) {
        for index in pending.indices where pending[index].url.path == url.path {
            pending[index].visible = visible
            if !visible { pending[index].invisibleSince = now }
        }
    }

    /// 取下一个要生成的任务；顺带丢弃不可见超过 staleAfter 的任务（返回被丢弃的键）
    mutating func next(now: Date = Date()) -> (job: Job?, dropped: [ThumbnailKey]) {
        let stale = pending.filter { !$0.held && !$0.visible && now.timeIntervalSince($0.invisibleSince) > staleAfter }
        pending.removeAll { job in stale.contains { $0.key == job.key } }
        // 按（可见优先, 请求顺序）取队首；队首仍在等磁盘检查时整体等待，不让后来者插队
        let head = pending.filter(\.visible).min { $0.order < $1.order }
            ?? pending.min { $0.order < $1.order }
        let candidate = (head?.held == false) ? head : nil
        if let candidate {
            pending.removeAll { $0.key == candidate.key }
        }
        return (candidate, stale.map(\.key))
    }

    mutating func removeAll() {
        pending.removeAll()
    }
}
