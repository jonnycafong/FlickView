import Foundation

/// FSEvents 封装：监听订阅目录变化，回调带 0.4s 去抖
final class FSEventWatcher {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.jonnyca.flickview.fsevents")
    private var debounceItem: DispatchWorkItem?
    private var onChange: (() -> Void)?

    func watch(paths: [String], onChange: @escaping () -> Void) {
        stop()
        guard !paths.isEmpty else { return }
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callbacks: FSEventStreamCallback = { (stream, clientInfo, numEvents, eventPaths, eventFlags, eventIds) in
            guard let clientInfo else { return }
            let watcher = Unmanaged<FSEventWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
            watcher.scheduleDebounce()
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let streamRef = FSEventStreamCreate(
            kCFAllocatorDefault,
            callbacks,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3,
            flags
        ) else { return }

        stream = streamRef
        FSEventStreamSetDispatchQueue(streamRef, queue)
        FSEventStreamStart(streamRef)
    }

    /// 安静 0.4 秒后触发；事件持续不断时最多等 1.5 秒也触发（agent 持续写日志时新文件仍会出现）
    private var coalescer = EventCoalescer(delay: 0.4, maxWait: 1.5)

    private func scheduleDebounce() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.coalescer.noteEvent(at: now)
            guard let due = self.coalescer.dueTime() else { return }
            self.debounceItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.coalescer.didFire(at: ProcessInfo.processInfo.systemUptime)
                self.onChange?()
            }
            self.debounceItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - now), execute: item)
        }
    }

    func stop() {
        if let streamRef = stream {
            FSEventStreamStop(streamRef)
            FSEventStreamInvalidate(streamRef)
            FSEventStreamRelease(streamRef)
            stream = nil
        }
    }

    deinit {
        stop()
    }
}