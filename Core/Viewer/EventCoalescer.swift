import Foundation

/// 文件系统事件合并：安静 delay 秒后触发；事件持续不断时最多等 maxWait 秒也触发一次
/// （agent 持续写日志时，同目录新产出的文件仍能在 2 秒内出现，spec §3.6）
struct EventCoalescer {
    let delay: TimeInterval
    let maxWait: TimeInterval
    private var firstPending: TimeInterval?
    private var lastEvent: TimeInterval?

    init(delay: TimeInterval, maxWait: TimeInterval) {
        self.delay = delay
        self.maxWait = maxWait
    }

    mutating func noteEvent(at time: TimeInterval) {
        if firstPending == nil { firstPending = time }
        lastEvent = time
    }

    /// 下一次应触发的时刻；无待处理事件时为 nil
    func dueTime() -> TimeInterval? {
        guard let firstPending, let lastEvent else { return nil }
        return min(lastEvent + delay, firstPending + maxWait)
    }

    mutating func didFire(at time: TimeInterval) {
        firstPending = nil
        lastEvent = nil
    }
}
