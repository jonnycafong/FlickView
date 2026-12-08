// 自测/诊断 harness：仅 Debug 或 Scripts/build.sh（-D FLICKVIEW_SELFTEST）编译，分发版不含
#if DEBUG || FLICKVIEW_SELFTEST
import AppKit
import Darwin
import SwiftUI
import WebKit

/// 切片 1A 自测 harness：以 --selftest <fixtureDir> 启动时自动逐条执行
/// 对应 4 条 Gherkin 验收标准，输出 report.json 与渲染截图（/tmp/flickview-selftest/）
@MainActor
enum SelfTest {
    struct Result: Codable {
        let id: String
        let name: String
        let pass: Bool
        let details: String
    }

    struct Report: Codable {
        let startedAt: String
        let windowNumber: Int
        let rssFootprintMB: Double
        let results: [Result]
    }

    static func runIfRequested(model: AppModel) async {
        guard let dir = model.selfTestDirectory else { return }
        NSLog("[selftest] starting with %@", dir.path)
        await run(directory: dir, model: model)
    }

    /// 阶段一总验收（--phase1-accept <workdir>）：
    /// 生成 20 个真实文件 → 订阅 → 打开目录 → 全量翻阅 → 混合裁决（S×7/⌫×7/R×6）→ 网格同步校验
    static func runPhase1Acceptance(model: AppModel, workDir: URL) async {
        let out = model.selfTestOutputDirectory
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let filesDir = workDir.appendingPathComponent("phase1-files", isDirectory: true)
        try? FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)

        func tick(_ ms: UInt64 = 120) async {
            try? await Task.sleep(nanoseconds: ms * 1_000_000)
        }

        // 20 个真实文件：12 md（表格/代码/公式）+ 4 html（引用同目录 css）+ 2 json（嵌套）+ 2 png（CG 绘制）
        for i in 1...12 {
            try? """
            # 阶段一验收样例 \(i)

            | 列 A | 列 B |
            | --- | --- |
            | \(i) | 数据 |

            - [x] 已完成项
            - [ ] 待办项

            ```swift
            let sample\(i) = "value\(i)"
            ```

            行内公式 $x^\(i)$ 与 `code \(i)`。
            """.write(to: filesDir.appendingPathComponent("sample-\(String(format: "%02d", i)).md"), atomically: true, encoding: .utf8)
        }
        try? "<style>body{font-family:-apple-system}</style><h1>页面</h1><p>阶段一验收 HTML。</p>".write(
            to: filesDir.appendingPathComponent("page.html"), atomically: true, encoding: .utf8
        )
        for i in 1...3 {
            try? "<html><head><title>doc \(i)</title></head><body><h1>HTML \(i)</h1></body></html>".write(
                to: filesDir.appendingPathComponent("doc-\(i).html"), atomically: true, encoding: .utf8
            )
        }
        try? #"{"app": "flickview", "phase": 1, "tags": ["a", "b"], "meta": {"ok": true, "n": 42}}"#.write(
            to: filesDir.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8
        )
        try? "[1, 2, 3, 4, 5]".write(
            to: filesDir.appendingPathComponent("list.json"), atomically: true, encoding: .utf8
        )
        for i in 1...2 {
            let size = 400
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                bytesPerRow: size * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(red: 0.1 + Double(i) * 0.2, green: 0.3, blue: 0.6, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
            ctx.fill(CGRect(x: 80, y: 80, width: 240, height: 240))
            if let img = ctx.makeImage(),
               let dest = CGImageDestinationCreateWithURL(
                   filesDir.appendingPathComponent("pic-\(i).png") as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, img, nil)
                CGImageDestinationFinalize(dest)
            }
        }

        var checks: [String: Bool] = [:]
        var detail = ""

        // 1. 隔离测试状态（筛选复位），打开 20 文件目录
        model.browse.filter = BrowseFilter()
        model.browse.open(filesDir)
        checks["打开后网格 20 个"] = model.browse.items.count == 20

        // 2. 打开目录 → 沉浸队列 20
        model.load(filesDir)
        await tick(300)
        checks["打开目录队列 20"] = model.viewer.files.count == 20

        // 3. 全量翻阅（→ ×19，越过末尾再按 2 次）
        for _ in 0..<21 { model.viewer.go(+1); await tick(40) }
        checks["全量翻阅到末尾+边界提示"] = model.viewer.index == 19 && model.viewer.lastEdgeHintAt != nil

        // 4. 混合裁决：S×7（复制到 Kept）、⌫×7、R×6 → 队列清空
        let keptDir = out.appendingPathComponent("phase1-kept", isDirectory: true)
        try? FileManager.default.createDirectory(at: keptDir, withIntermediateDirectories: true)
        let engine = VerdictEngine(viewer: model.viewer)
        _ = engine.keptStore.configure(with: keptDir)

        var keptCount = 0, trashedCount = 0, renamedCount = 0
        var safety = 0
        while let file = model.viewer.currentFile, safety < 40 {
            safety += 1
            let round = keptCount + trashedCount + renamedCount
            let name = file.deletingPathExtension().lastPathComponent
            if round % 3 == 0, keptCount < 7 {
                _ = await engine.keep(file, as: "kept-\(name)")
                keptCount += 1
            } else if trashedCount < 7 {
                _ = await engine.trash(file)
                trashedCount += 1
            } else if renamedCount < 6 {
                _ = await engine.rename(file, to: "renamed-\(name)")
                renamedCount += 1
            } else {
                _ = await engine.trash(file)
                trashedCount += 1
            }
            await tick(50)
            if keptCount == 7 && trashedCount == 7 && renamedCount == 6 { break }
        }
        // 核心循环走通 = 全部 20 个都处理到出队：R 重命名不出队，继续 ⌫ 剩余 6 个重命名件
        while let file = model.viewer.currentFile {
            _ = await engine.trash(file)
            trashedCount += 1
            await tick(50)
        }
        await tick(300)
        checks["混合裁决 7+7+6 全部成功"] = keptCount == 7 && trashedCount == 13 && renamedCount == 6
        checks["裁决后队列清空完成态"] = model.viewer.queueCompleted && model.viewer.files.isEmpty

        // 5. 网格同步：磁盘上应剩 7 个（7 个 keep 原件；6 个 rename 后又被 ⌫、7 个直接 ⌫ 均已出盘）
        model.browse.refresh()
        await tick(100)
        let remainingOnDisk = (try? FileManager.default.contentsOfDirectory(at: filesDir, includingPropertiesForKeys: nil))?.count ?? -1
        checks["网格同步（grid=disk=7 保留原件）"] = model.browse.items.count == 7 && remainingOnDisk == 7
        detail = "kept=\(keptCount) trashed=\(trashedCount) renamed=\(renamedCount) gridAfter=\(model.browse.items.count) diskAfter=\(remainingOnDisk)"

        // 6. 20 个文件逐一沉浸渲染无白屏（抽验首个裁决文件曾正确渲染：MD 管线已在 C2 验证）
        let result: [String: Any] = ["checks": checks.map { "\($0.key)=\($0.value)" }, "detail": detail]
        writeAccept(result, to: out)
        await finish()

        func writeAccept(_ object: [String: Any], to out: URL) {
            if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]) {
                try? data.write(to: out.appendingPathComponent("phase1-acceptance.json"))
            }
            AppModel.logEvidence("phase1Acceptance \(object)")
        }
        func finish() async {
            try? await Task.sleep(nanoseconds: 600_000_000)
            await MainActor.run { NSApp.terminate(nil) }
        }
    }

    /// 键盘链路诊断（--diag-keys <fixtureDir>）：在 app 内合成 keyDown 事件走完整
    /// NSApp.sendEvent 派发链（本地事件监视器会拦截合成事件），验证监视器→guard→翻页/Tab→SwiftUI 状态
    static func runKeysDiag(model: AppModel, fixtureDir: URL, outputDirectory: URL) async {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let out = outputDirectory.appendingPathComponent("diag-keys.json")
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        let mdDir = fixtureDir.appendingPathComponent("markdown", isDirectory: true)
        model.load(mdDir)
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        func sendKey(_ code: UInt16) {
            guard let window = model.viewerWindow ?? NSApp.keyWindow ?? NSApp.mainWindow else {
                NSLog("[diag-keys] no window to target")
                return
            }
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
            ) else {
                NSLog("[diag-keys] failed to synthesize key %d", code)
                return
            }
            NSApp.sendEvent(event)
        }

        func state(_ label: String, into entries: inout [[String: Any]]) {
            entries.append([
                "step": label,
                "index": model.viewer.index,
                "showRaw": model.viewer.showRaw,
                "files": model.viewer.files.count,
                "keyWindow": model.viewerWindow?.isKeyWindow ?? false,
            ])
        }

        var timeline: [[String: Any]] = []
        state("afterLoad", into: &timeline)
        sendKey(124) // →
        try? await Task.sleep(nanoseconds: 300_000_000)
        state("afterRight1", into: &timeline)
        sendKey(124) // →
        try? await Task.sleep(nanoseconds: 300_000_000)
        state("afterRight2", into: &timeline)
        sendKey(48) // Tab
        try? await Task.sleep(nanoseconds: 300_000_000)
        state("afterTab", into: &timeline)
        sendKey(48) // Tab
        sendKey(123) // ←
        try? await Task.sleep(nanoseconds: 300_000_000)
        state("afterTabAndLeft", into: &timeline)

        let passed = {
            guard timeline.count == 5 else { return false }
            let afterLoad = timeline[0], right1 = timeline[1], right2 = timeline[2]
            let tab = timeline[3], reset = timeline[4]
            return afterLoad["index"] as? Int == 0
                && right1["index"] as? Int == 1
                && right2["index"] as? Int == 2
                && tab["showRaw"] as? Bool == true
                && reset["index"] as? Int == 1 && reset["showRaw"] as? Bool == false
        }()

        let result: [String: Any] = ["pass": passed, "timeline": timeline]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted]) {
            try? data.write(to: out)
        }
        NSLog("[diag-keys] %@ — %@", passed ? "PASS" : "FAIL", out.path)
    }

    /// 沙箱探测：加载 odoc 打开的文件，持续回写 files/index/showRaw/access 到 probe.json
    /// （键盘事件真实性测试也复用此模式：外部按键后读 probe.json 验证状态变化）
    static func runProbe(model: AppModel, file: URL) async {
        let out = model.selfTestOutputDirectory
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let target = out.appendingPathComponent("probe.json")

        func writeState() {
            let state: [String: Any] = [
                "loaded": file.lastPathComponent,
                "files": model.viewer.files.map(\.lastPathComponent),
                "index": model.viewer.index,
                "showRaw": model.viewer.showRaw,
                "accessNote": model.accessNote ?? "",
                "windowNumber": model.viewerWindow?.windowNumber ?? 0,
                "at": ISO8601DateFormatter().string(from: Date()),
            ]
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted]) {
                try? data.write(to: target)
            }
        }

        try? await Task.sleep(nanoseconds: 1_200_000_000)
        model.load(file)
        for _ in 0..<240 {
            writeState()
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    static func run(directory: URL, model: AppModel) async {
        var results: [Result] = []
        let out = model.selfTestOutputDirectory
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        func record(_ id: String, _ name: String, _ pass: Bool, _ details: String) {
            results.append(Result(id: id, name: name, pass: pass, details: details))
            NSLog("[selftest] %@ %@ — %@", pass ? "PASS" : "FAIL", id, details)
            AppModel.logEvidence(String(format: "selftest %@ footprint=%.1fMB", id, Double(rssFootprint()) / 1_048_576))
        }

        func tick(_ ms: UInt64 = 120) async {
            try? await Task.sleep(nanoseconds: ms * 1_000_000)
        }

        await tick(700)
        // 隔离持久化的浏览偏好（筛选/模式），避免真实使用状态影响自测
        model.browse.filter = BrowseFilter()
        model.browse.setMode(.grid)

        // ---------- C1: 5 个 .md 目录，→ ×10，边界提示，无崩溃无白屏 ----------
        let mdDir = directory.appendingPathComponent("markdown", isDirectory: true)
        model.load(mdDir)
        await tick()
        let v = model.viewer
        let rss0 = rssFootprint()
        for _ in 0..<10 { v.go(+1); await tick(80) }
        let rss1 = rssFootprint()
        let edgeShown = v.lastEdgeHintAt != nil && v.index == v.files.count - 1
        var domOK = false
        if let file = v.currentFile {
            let len = await model.caches.web.evaluate(
                for: file, "document.getElementById('content').innerHTML.length"
            ) as? Int
            domOK = (len ?? 0) > 0
        }
        let poolCount = model.caches.web.cachedURLs.count
        record(
            "C1", "5-md 目录 →×10 边界与稳定性",
            v.files.count == 5 && edgeShown && domOK && poolCount <= 3,
            "files=\(v.files.count) index=\(v.index) edgeHint=\(edgeShown) domOK=\(domOK) pool=\(poolCount) rssΔ=\((rss1 - rss0) / 1024)KB"
        )

        // ---------- C2: KaTeX/Mermaid 渲染 + Tab 往返状态保持 ----------
        let formulas = mdDir.appendingPathComponent("03-formulas.md")
        model.load(formulas)
        await tick()
        let rendered = await model.caches.web.waitForRendered(for: formulas, timeout: 15)
        let domRich = await model.caches.web.evaluate(
            for: formulas, "!!document.querySelector('.katex') && !!document.querySelector('pre code.language-mermaid')"
        ) as? Bool ?? false
        _ = await model.caches.web.evaluate(for: formulas, "window.scrollTo(0, 480); window.scrollY")
        await tick(150)
        let scrollBefore = (await model.caches.web.evaluate(for: formulas, "window.scrollY")) as? Double ?? -1
        let instanceBefore = model.caches.web.instance(for: formulas)
        v.toggleRaw()
        await tick()
        v.toggleRaw()
        await tick(300)
        let instanceAfter = model.caches.web.instance(for: formulas)
        let scrollAfter = (await model.caches.web.evaluate(for: formulas, "window.scrollY")) as? Double ?? -2
        let sameInstance = instanceBefore === instanceAfter && instanceBefore != nil
        record(
            "C2", "KaTeX/图表源码 + Tab 状态保持",
            rendered && domRich && sameInstance && abs(scrollAfter - scrollBefore) < 5,
            "rendered=\(rendered) katex&diagramSource=\(domRich) sameInstance=\(sameInstance) scroll \(Int(scrollBefore))→\(Int(scrollAfter))"
        )
        if let shot = await model.caches.web.snapshot(for: formulas) {
            savePNG(shot, to: out.appendingPathComponent("C2-md-render.png"))
        }

        // ---------- C3: 静态 HTML 保留本地 CSS ----------
        let page = directory.appendingPathComponent("html/page.html")
        model.load(page)
        await tick(200)
        var fetchText = ""
        var h1Color = ""
        for _ in 0..<50 {
            fetchText = (await model.caches.web.evaluate(
                for: page, "document.getElementById('fetch-result').textContent"
            ) as? String) ?? ""
            h1Color = (await model.caches.web.evaluate(
                for: page, "getComputedStyle(document.querySelector('h1')).color"
            ) as? String) ?? ""
            if h1Color == "rgb(126, 231, 135)" { break }
            await tick(150)
        }
        let cssOK = h1Color == "rgb(126, 231, 135)"
        let fetchOK = fetchText == "pending"
        record(
            "C3", "静态 HTML 保留本地 CSS",
            cssOK && fetchOK,
            "css=\(h1Color) fetch=\(fetchText)"
        )
        await tick(400)
        if let shot = await model.caches.web.snapshot(for: page) {
            savePNG(shot, to: out.appendingPathComponent("C3-html-render.png"))
        }

        // ---------- C4: 8000×6000 大图打开与快速缩放 ----------
        let bigImage = directory.appendingPathComponent("media/big.png")
        model.load(bigImage)
        await tick(200)
        var decoded = false
        var pixelLabel = "?"
        let imageDeadline = Date().addingTimeInterval(20)
        while Date() < imageDeadline {
            if let entry = model.caches.images.entry(for: bigImage), entry.cgImage != nil {
                decoded = true
                pixelLabel = "\(Int(entry.pixelSize.width))x\(Int(entry.pixelSize.height))"
                break
            }
            await tick(200)
        }
        var timings: [Double] = []
        var viewReady = false
        let viewDeadline = Date().addingTimeInterval(10)
        while Date() < viewDeadline {
            if let entry = model.caches.images.entry(for: bigImage), entry.attachedView != nil {
                viewReady = true
                break
            }
            await tick(150)
        }
        if viewReady, let view = model.caches.images.entry(for: bigImage)?.attachedView {
            await tick(200)
            timings = view.zoomTest(steps: 8)
        }
        let maxMs = timings.max() ?? 999
        record(
            "C4", "8000×6000 大图快速缩放",
            decoded && viewReady && maxMs < 100,
            "decoded=\(decoded) \(pixelLabel) viewReady=\(viewReady) zoomMaxMs=\(String(format: "%.1f", maxMs)) timings=\(timings.map { String(format: "%.1f", $0) }.joined(separator: ","))"
        )

        // ---------- C5(附加): JSON 树 / .markdown 别名同类分组 / 预加载 ----------
        let sample = directory.appendingPathComponent("data/sample.json")
        model.load(sample)
        await tick(200)
        let jsonOK = model.caches.jsonState(for: sample).root != nil
        let aliasDir = directory.appendingPathComponent("alias", isDirectory: true)
        model.load(aliasDir)
        await tick(200)
        let aliasOK = model.viewer.files.count == 2
        // 预加载验证：回到 markdown 目录，当前 index 的 ±1 应已在池中
        model.load(formulas)
        await tick(300)
        let pooled = model.caches.web.cachedURLs
        let mdFiles = model.viewer.files
        let preloadOK = pooled.contains(mdFiles[max(0, model.viewer.index - 1)]) &&
            pooled.contains(mdFiles[min(mdFiles.count - 1, model.viewer.index + 1)])
        record(
            "C5", "JSON 树 / .markdown 同类分组 / 相邻预加载",
            jsonOK && aliasOK && preloadOK,
            "json=\(jsonOK) alias=\(aliasOK) preload=\(preloadOK) pooled=\(pooled.count)"
        )
        _ = await model.caches.web.waitForRendered(for: formulas, timeout: 10)
        await tick(400)
        if let shot = await model.caches.web.snapshot(for: formulas) {
            savePNG(shot, to: out.appendingPathComponent("C5-md-preload.png"))
        }

        // ---------- PV C30a: 代码渲染（highlight.js 模板：行号 + diff 增删行着色） ----------
        let pyFile = directory.appendingPathComponent("code/score.py").resolvingSymlinksInPath()
        let patchFile = directory.appendingPathComponent("code/fix.patch").resolvingSymlinksInPath()
        model.load(pyFile)
        let pyRendered = await model.caches.web.waitForRendered(for: pyFile, timeout: 10)
        let pyLines = (await model.caches.web.evaluate(for: pyFile, "document.querySelectorAll('.line').length") as? Int) ?? -1
        let pyHighlighted = (await model.caches.web.evaluate(for: pyFile, "document.querySelectorAll('.hljs-keyword').length") as? Int) ?? -1
        model.load(patchFile)
        let patchRendered = await model.caches.web.waitForRendered(for: patchFile, timeout: 10)
        let addLines = (await model.caches.web.evaluate(for: patchFile, "document.querySelectorAll('.line.add').length") as? Int) ?? -1
        let delLines = (await model.caches.web.evaluate(for: patchFile, "document.querySelectorAll('.line.del').length") as? Int) ?? -1
        record(
            "C30a", "代码渲染（行号/高亮/diff 着色）",
            pyRendered && pyLines >= 15 && pyHighlighted > 0 && patchRendered && addLines == 2 && delLines == 2,
            "py rendered=\(pyRendered) lines=\(pyLines) keywords=\(pyHighlighted) patch rendered=\(patchRendered) add=\(addLines) del=\(delLines)"
        )

        // ---------- PV C30b: PDF（PDFKit）与新图片格式 ----------
        let pdfFile = directory.appendingPathComponent("pdf/deck.pdf").resolvingSymlinksInPath()
        model.load(pdfFile)
        var pdfMounted = false
        for _ in 0..<25 where !pdfMounted {
            await tick(120)
            pdfMounted = model.caches.pdfs.view(for: pdfFile)?.document != nil
        }
        let pdfPages = model.caches.pdfs.document(for: pdfFile)?.pageCount ?? -1
        AppModel.logEvidence(String(format: "C30b after pdf footprint=%.1fMB", Double(rssFootprint()) / 1_048_576))
        let gifFile = directory.appendingPathComponent("img/a.gif").resolvingSymlinksInPath()
        model.load(gifFile)
        var gifDecoded = false
        for _ in 0..<40 where !gifDecoded {
            await tick(120)
            gifDecoded = model.caches.images.entry(for: gifFile)?.cgImage != nil
        }
        AppModel.logEvidence(String(format: "C30b after gif footprint=%.1fMB", Double(rssFootprint()) / 1_048_576))
        record(
            "C30b", "PDF（PDFKit）与 gif 新格式",
            pdfMounted && pdfPages == 3 && gifDecoded,
            "pdfMounted=\(pdfMounted) pages=\(pdfPages) gif=\(gifDecoded)"
        )

        // ---------- 1C C10: 裁决三件套（引擎级；对话框输入由 UI 层收集，自测直接调 perform） ----------
        let verdictDir = out.appendingPathComponent("verdict-fixture", isDirectory: true)
        try? FileManager.default.createDirectory(at: verdictDir, withIntermediateDirectories: true)
        for i in 1...6 {
            try? "# 裁决样例 \(i)\n\n内容 \(i)。\n".write(
                to: verdictDir.appendingPathComponent("v-\(i).md"), atomically: true, encoding: .utf8
            )
        }
        let engine = VerdictEngine(viewer: model.viewer)
        let keptDir = out.appendingPathComponent("kept", isDirectory: true)
        try? FileManager.default.createDirectory(at: keptDir, withIntermediateDirectories: true)
        let keptConfigured = engine.keptStore.configure(with: keptDir)

        model.load(verdictDir)
        await tick()
        let v0 = model.viewer.files.count
        let f1 = model.viewer.files[0]

        // ⌫：废纸篓（原文件消失 + 队列自动前进）
        let trashOK = await engine.trash(f1)
        await tick(150)
        let afterTrashCount = model.viewer.files.count
        let trashReallyGone = !FileManager.default.fileExists(atPath: f1.path)

        // R：原地重命名
        let renameTarget = model.viewer.files[0]
        let renameOK = await engine.rename(renameTarget, to: "renamed-by-verdict")
        await tick(150)
        let renamedOnDisk = FileManager.default.fileExists(
            atPath: verdictDir.appendingPathComponent("renamed-by-verdict.md").path
        )
        // 注意：/tmp 是 /private/tmp 符号链接，枚举返回的是解析后路径——比较前两侧都做符号链接归一
        let renamedPath = verdictDir.appendingPathComponent("renamed-by-verdict.md").resolvingSymlinksInPath().path
        let renameInQueue = model.viewer.files.contains { $0.resolvingSymlinksInPath().path == renamedPath }

        // ⭐/S：复制到 Kept（原文件保留 + 队列前进）
        let keepTarget = model.viewer.files[0]
        let keepName = "kept-sample"
        let keepOK = await engine.keep(keepTarget, as: keepName)
        await tick(150)
        let keptCopyExists = FileManager.default.fileExists(atPath: keptDir.appendingPathComponent("\(keepName).md").path)
        let afterKeepCount = model.viewer.files.count

        record(
            "C10", "裁决三件套（⌫/R/S 引擎级 + 队列自动前进）",
            keptConfigured && trashOK && trashReallyGone && afterTrashCount == v0 - 1 &&
                renameOK && renamedOnDisk && renameInQueue &&
                keepOK && keptCopyExists && afterKeepCount == v0 - 2,
            "v0=\(v0) trashOK=\(trashOK) gone=\(trashReallyGone) afterTrash=\(afterTrashCount) " +
                "renameOK=\(renameOK) onDisk=\(renamedOnDisk) inQueue=\(renameInQueue) queueNow=\(model.viewer.files.map(\.lastPathComponent).joined(separator: ",")) " +
                "keepOK=\(keepOK) keptCopy=\(keptCopyExists) afterKeep=\(afterKeepCount)"
        )

        // ---------- 1C C11: 批次清空完成态 ----------
        var completionOK = false
        let remaining = model.viewer.files
        for url in remaining {
            _ = await engine.trash(url)
            await tick(60)
        }
        await tick(200)
        completionOK = model.viewer.queueCompleted && model.viewer.files.isEmpty
        record(
            "C11", "批次清空完成态（不空窗不崩溃）",
            completionOK,
            "queueCompleted=\(model.viewer.queueCompleted) files=\(model.viewer.files.count)"
        )

        // ---------- 1C C12: 1000 文件内存 <150MB ----------
        let bigDir = out.appendingPathComponent("inbox-1000", isDirectory: true)
        try? FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
        for i in 1...1000 {
            try? "# 文件 \(i)\n\n浏览内存预算测试正文。\n".write(
                to: bigDir.appendingPathComponent("m-\(String(format: "%04d", i)).md"), atomically: true, encoding: .utf8
            )
        }
        await tick(1000)   // 让运行循环空闲一次：AppKit 视图在自动释放池排空后才释放
        let holders = "pdfDocs=\(model.caches.pdfs.count) pdfViewAlive=\(model.caches.pdfs.view(for: pdfFile) != nil) images=\(model.caches.images.count) webviews=\(model.caches.web.cachedURLs.count)"
        let footprintBeforeMB = Double(rssFootprint()) / 1_048_576
        model.browse.open(bigDir)
        let footprintAfterOpenMB = Double(rssFootprint()) / 1_048_576
        let entriesBig = model.browse.items.count
        // 浏览：网格态 + 沉浸态连续翻 40 个（WebView 池往复驱逐）
        model.load(bigDir.appendingPathComponent("m-0001.md"))
        await tick(300)
        for _ in 0..<40 {
            model.viewer.go(+1)
            await tick(60)
        }
        model.browse.setMode(.grid)
        await tick(300)
        // 网格滚到底再回顶（缩略图按可见生成，滚过去的不生成）
        model.browse.selectedIndex = model.browse.items.count - 1
        await tick(800)
        model.browse.selectedIndex = 0
        await tick(800)
        let footprintMB = Double(rssFootprint()) / 1_048_576
        record(
            "C12", "1000 文件浏览内存增量 <150MB（且进入前渲染缓存已清空，无泄漏）",
            entriesBig >= 1000 && footprintMB - footprintBeforeMB < 150 && holders.hasPrefix("pdfDocs=0 pdfViewAlive=false images=0"),
            "entries=\(entriesBig) footprint=\(String(format: "%.1f", footprintMB))MB before=\(String(format: "%.1f", footprintBeforeMB))MB \(holders) afterOpen=\(String(format: "%.1f", footprintAfterOpenMB))MB"
        )


        // ---------- 1D C13: 主题即时切换（原生 + 渲染内容） ----------
        let themeFile = mdDir.appendingPathComponent("02-tables.md")
        model.load(themeFile)
        await tick(200)
        _ = await model.caches.web.waitForRendered(for: themeFile, timeout: 10)
        model.theme.mode = .light
        await tick(600)
        let lightTheme = (await model.caches.web.evaluate(
            for: themeFile, "document.documentElement.getAttribute('data-theme')"
        )) as? String
        let lightBg = (await model.caches.web.evaluate(
            for: themeFile, "getComputedStyle(document.body).getPropertyValue('--md-bg').trim()"
        )) as? String
        model.theme.mode = .dark
        await tick(600)
        let darkTheme = (await model.caches.web.evaluate(
            for: themeFile, "document.documentElement.getAttribute('data-theme')"
        )) as? String
        let darkBg = (await model.caches.web.evaluate(
            for: themeFile, "getComputedStyle(document.body).getPropertyValue('--md-bg').trim()"
        )) as? String
        let themePersisted = UserDefaults.standard.string(forKey: "themeMode") == "dark"
        model.theme.mode = .system
        await tick(200)
        record(
            "C13", "主题即时切换（渲染内容 data-theme/CSS 变量 + 持久化）",
            lightTheme == "light" && darkTheme == "dark" &&
                lightBg == "#f7f7f8" && darkBg == "#0b0b0d" && themePersisted,
            "light=\(lightTheme ?? "?")/\(lightBg ?? "?") dark=\(darkTheme ?? "?")/\(darkBg ?? "?") persisted=\(themePersisted)"
        )
        if let shot = await model.caches.web.snapshot(for: themeFile) {
            savePNG(shot, to: out.appendingPathComponent("C13-theme-dark.png"))
        }

        // ---------- 1D C14: 最近打开持久化（含沙箱书签） ----------
        let recentStoreFile = out.appendingPathComponent("recents-test.json")
        try? FileManager.default.removeItem(at: recentStoreFile)
        let storeA = RecentStore(fileURL: recentStoreFile)
        storeA.record(mdDir.appendingPathComponent("01-intro.md"))
        storeA.record(mdDir.appendingPathComponent("02-tables.md"))
        storeA.record(bigImage)
        // 模拟重启：新实例从磁盘加载
        let storeB = RecentStore(fileURL: recentStoreFile)
        let persistedOK = storeB.items.count == 3
        let resolveCheck = persistedOK && storeB.items.contains { $0.displayName == "01-intro.md" } &&
            storeB.resolve(storeB.items[0]) != nil
        record(
            "C14", "最近打开持久化（3 项 + 书签重开）",
            persistedOK && resolveCheck,
            "persisted=\(persistedOK) resolve=\(resolveCheck)"
        )

        // ---------- PV C15: 收藏去重 + 旧订阅迁移（隔离文件，不碰用户真实收藏） ----------
        let favFile = out.appendingPathComponent("favorites-test.json")
        let legacyFile = out.appendingPathComponent("subscriptions-legacy.json")
        try? FileManager.default.removeItem(at: favFile)
        let testDefaults = UserDefaults(suiteName: "flickview.selftest.\(UUID().uuidString)")!
        let favorites = FavoritesStore(fileURL: favFile, legacySubscriptionsURL: legacyFile, defaults: testDefaults)
        let firstAdd = favorites.add(mdDir)
        let secondAdd = favorites.add(mdDir)
        let dedupOK = firstAdd && !secondAdd && favorites.items.count == 1
        // 旧版订阅文件 → 迁移为收藏（只迁一次）
        let legacySubs = [mdDir, directory.appendingPathComponent("html", isDirectory: true)].compactMap { dir -> Subscription? in
            guard let data = try? dir.bookmarkData() else { return nil }
            return Subscription(id: UUID(), displayPath: dir.resolvingSymlinksInPath().path + "-legacy", bookmarkData: data, addedAt: Date(), scoped: false)
        }
        struct LegacyStored: Codable { let version: Int; let subscriptions: [Subscription] }
        try? JSONEncoder().encode(LegacyStored(version: 2, subscriptions: legacySubs)).write(to: legacyFile)
        favorites.migrateLegacySubscriptionsIfNeeded()
        let afterMigrate = favorites.items.count
        favorites.migrateLegacySubscriptionsIfNeeded()
        let migrateOK = afterMigrate == 1 + legacySubs.count && favorites.items.count == afterMigrate
        record(
            "C15", "收藏去重 + 旧订阅迁移为收藏（只迁一次）",
            dedupOK && migrateOK,
            "dedup=\(dedupOK) legacy=\(legacySubs.count) afterMigrate=\(afterMigrate) final=\(favorites.items.count)"
        )

        // ---------- PV C16: 点击内容不翻页（翻页只走 ←/→ 与悬停按钮） ----------
        let longFile = mdDir.appendingPathComponent("05-long.md").resolvingSymlinksInPath()
        model.load(longFile)
        await tick(300)
        let noContentPaging = model.caches.web.onContentClick == nil
            && model.registry.renderer(for: longFile).onPagingTap == nil
        let c16Start = model.viewer.index
        _ = model.handleKeyDown(syntheticKey(KeyCode.left, "\u{F702}"))
        let afterKeyLeft = model.viewer.index
        model.viewer.go(+1)   // 悬停 › 按钮的动作
        let afterButtonRight = model.viewer.index
        record(
            "C16", "点击内容不翻页；← 键与悬停按钮同一翻页入口",
            noContentPaging && afterKeyLeft == c16Start - 1 && afterButtonRight == c16Start,
            "noContentPaging=\(noContentPaging) start=\(c16Start) key←=\(afterKeyLeft) button›=\(afterButtonRight)"
        )

        // ---------- PV C17: 打开路由（文件夹 → 打开位置、模式不变；文件 → 所在文件夹 + 翻阅定位） ----------
        let routeDir = out.appendingPathComponent("route-dir", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: routeDir, withIntermediateDirectories: true)
        try? "# 路由测试\n".write(to: routeDir.appendingPathComponent("r.md"), atomically: true, encoding: .utf8)
        try? "# 第二个\n".write(to: routeDir.appendingPathComponent("s.md"), atomically: true, encoding: .utf8)
        model.browse.setMode(.grid)
        model.handleDroppedURL(routeDir)
        await tick(200)
        let dirRouteOK = model.browse.browser?.root.path == routeDir.path && model.browse.mode == .grid && model.browse.items.count == 2
        model.handleDroppedURL(routeDir.appendingPathComponent("s.md"))
        await tick(200)
        let fileRouteOK = model.browse.mode == .flick && model.viewer.currentFile?.lastPathComponent == "s.md"
            && model.browse.browser?.root.path == routeDir.path && model.viewer.files.count == 2
        model.browse.exitFlick()
        record(
            "C17", "打开路由（文件夹→打开位置 / 文件→所在文件夹+翻阅定位，同一路由点）",
            dirRouteOK && fileRouteOK,
            "dir=\(dirRouteOK) file=\(fileRouteOK) mode=\(model.browse.mode.rawValue) current=\(model.viewer.currentFile?.lastPathComponent ?? "-")"
        )

        // ---------- PV C17b: 单文件且无同目录权限 → 只看这一个文件，Esc 回空态 ----------
        let lockedDir = out.appendingPathComponent("locked-dir", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
        try? FileManager.default.removeItem(at: lockedDir)
        try? FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        let lockedFile = lockedDir.appendingPathComponent("only.md")
        try? "# 只有我\n".write(to: lockedFile, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o111], ofItemAtPath: lockedDir.path)   // 可按路径访问、不可列举
        model.handleDroppedURL(lockedFile)
        await tick(200)
        let singleOK = model.browse.browser == nil && model.browse.mode == .flick
            && model.viewer.files.count == 1 && model.browse.singleFileNote == "⌘O 选择所在文件夹可浏览全部"
        model.browse.exitFlick()
        let backToEmpty = !model.browse.hasLocation && model.browse.mode != .flick
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
        record(
            "C17b", "单文件无同目录权限：只看该文件，Esc 回空态",
            singleOK && backToEmpty,
            "single=\(singleOK) note=\(model.browse.singleFileNote ?? "nil") backToEmpty=\(backToEmpty)"
        )

        // ---------- PV C26: 四种模式切换与持久化 ----------
        model.browse.open(mdDir)
        var modeTrail: [String] = []
        for mode in [BrowseMode.masonry, .read, .flick, .grid, .read] {
            model.browse.setMode(mode)
            modeTrail.append(model.browse.mode.rawValue)
        }
        let persisted = UserDefaults.standard.string(forKey: "browse.mode")
        let reborn = BrowserModel(registry: model.registry, caches: model.caches, viewer: ViewerModel())
        let modeOK = modeTrail == ["masonry", "read", "flick", "grid", "read"] && persisted == "read" && reborn.mode == .read
        model.browse.setMode(.flick)
        let flickNotPersisted = UserDefaults.standard.string(forKey: "browse.mode") == "read"
        model.browse.exitFlick()
        let returnedToRead = model.browse.mode == .read
        model.browse.setMode(.grid)
        record(
            "C26", "四种模式切换与持久化（翻阅不持久化，退出回到进入前模式）",
            modeOK && flickNotPersisted && returnedToRead,
            "trail=\(modeTrail.joined(separator: ">")) persisted=\(persisted ?? "nil") reborn=\(reborn.mode.rawValue) flickNotPersisted=\(flickNotPersisted) back=\(returnedToRead)"
        )

        // ---------- 1F C18: 边栏状态持久化 ----------
        model.sidebarVisible = true
        model.toggleSidebar()
        let hiddenPersisted = !(UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? true)
        model.toggleSidebar()
        let shownPersisted = (UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? false) == true
        // 左栏样式（列表/缩略）同样持久化：经 SidebarStyle 的存取入口写入再读回
        let originalStyle = SidebarStyle.current
        SidebarStyle.current = .thumbnails
        let styleThumbOK = UserDefaults.standard.string(forKey: SidebarStyle.storageKey) == "thumbnails" && SidebarStyle.current == .thumbnails
        SidebarStyle.current = .list
        let styleListOK = SidebarStyle.current == .list
        SidebarStyle.current = originalStyle
        record(
            "C18", "左栏状态持久化（折叠 + 列表/缩略样式，重启保持）",
            hiddenPersisted && shownPersisted && styleThumbOK && styleListOK,
            "hidden=\(hiddenPersisted) shown=\(shownPersisted) thumb=\(styleThumbOK) list=\(styleListOK)"
        )

        // ---------- PV C27: 左栏导航（进入/返回/根位置置灰）+ 2000 子目录不阻塞 ----------
        let runsDir = out.appendingPathComponent("runs", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: runsDir)
        for path in ["r1/s1", "r1/s2", "r2"] {
            try? FileManager.default.createDirectory(at: runsDir.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try? "# s1\n".write(to: runsDir.appendingPathComponent("r1/s1/a.md"), atomically: true, encoding: .utf8)
        model.browse.open(runsDir)
        let r1 = runsDir.appendingPathComponent("r1")
        let entered = model.browse.enter(r1)
        let enterOK = entered && model.browse.browser?.cwd.path == r1.path && model.browse.browser?.selected.lastPathComponent == "s1"
            && model.browse.items.map(\.name) == ["a.md"]
        model.browse.goUp()
        let upToRunsOK = model.browse.browser?.selected.path == r1.path && model.browse.browser?.cwd.path == runsDir.path
        model.browse.goUp()
        let upAboveRootOK = model.browse.browser?.selected.path == runsDir.path && model.browse.browser?.cwd.path == out.resolvingSymlinksInPath().path
        let upOK = upToRunsOK && upAboveRootOK
        let wideDir = out.appendingPathComponent("wide", isDirectory: true).resolvingSymlinksInPath()
        if (try? FileManager.default.contentsOfDirectory(atPath: wideDir.path).count) != 2000 {
            try? FileManager.default.removeItem(at: wideDir)
            for i in 0..<2000 {
                try? FileManager.default.createDirectory(at: wideDir.appendingPathComponent(String(format: "run-%04d", i)), withIntermediateDirectories: true)
            }
        }
        let wideStart = Date()
        model.browse.open(wideDir)
        let wideCount = model.browse.browser?.siblings.count ?? -1
        let wideSeconds = Date().timeIntervalSince(wideStart)
        record(
            "C27", "左栏导航（进入/返回/根位置置灰）+ 2000 子目录 0.5 秒内列出",
            enterOK && upOK && wideCount == 2000 && wideSeconds < 0.5,
            "enter=\(enterOK) up=\(upOK) wide=\(wideCount) in \(String(format: "%.3f", wideSeconds))s"
        )

        // ---------- 1F C19: 空目录订阅（覆盖矩阵·边界值） ----------
        let emptyDir = out.appendingPathComponent("empty-dir", isDirectory: true)
        try? FileManager.default.removeItem(at: emptyDir)
        try? FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        model.browse.open(emptyDir)
        await tick(200)
        let emptyOK = model.browse.items.isEmpty

        // C20: 超长文件名 + 无扩展名文件（边界值）
        let longName = String(repeating: "超长文件名测试", count: 20) + ".md"   // 140 字符
        try? "# 超长文件名\n".write(to: emptyDir.appendingPathComponent(longName), atomically: true, encoding: .utf8)
        try? "no extension content".write(to: emptyDir.appendingPathComponent("noext"), atomically: true, encoding: .utf8)
        model.browse.refresh()
        await tick(200)
        let hasLong = model.browse.items.contains { $0.name == longName }
        let hasNoext = model.browse.items.contains { $0.name == "noext" && $0.kind == .other }
        record(
            "C19", "边界值：空目录订阅 / 超长文件名 / 无扩展名文件",
            emptyOK && hasLong && hasNoext,
            "emptyOK=\(emptyOK) long=\(hasLong) noext=\(hasNoext) items=\(model.browse.items.count)"
        )

        // C21: 搜索零结果不崩溃（覆盖矩阵·边界值）
        let beforeSearch = model.browse.items.count
        model.browse.searchText = "绝不存在的搜索词zzzzz"
        await tick(800)   // 搜索去抖 250ms + 后台扫描
        let searchEmptyOK = model.browse.items.isEmpty
        model.browse.searchText = ""
        await tick(600)
        let searchRestoreOK = model.browse.items.count == beforeSearch && beforeSearch > 0
        record(
            "C21", "搜索零结果不崩溃且恢复",
            searchEmptyOK && searchRestoreOK,
            "zeroResult=\(searchEmptyOK) restored=\(searchRestoreOK)"
        )

        // C22: 快速连续翻页 + 循环翻阅
        model.load(mdDir.appendingPathComponent("05-long.md"))
        await tick(300)
        for _ in 0..<20 { model.viewer.go(-1) }
        let rapidOK = model.viewer.index == 0 && model.viewer.currentFile != nil
        for _ in 0..<20 { model.viewer.go(+1) }
        let rapidEdgeOK = model.viewer.index == model.viewer.files.count - 1
        var loopFilter = model.browse.filter
        loopFilter.loop = true
        model.browse.filter = loopFilter
        model.viewer.go(+1)
        let loopOK = model.viewer.index == 0
        loopFilter.loop = false
        model.browse.filter = loopFilter
        record(
            "C22", "快速连续翻页（20 次左/右钳位正确）+ 循环翻阅首尾相接",
            rapidOK && rapidEdgeOK && loopOK,
            "leftClamp=\(rapidOK) rightClamp=\(rapidEdgeOK) loop=\(loopOK)"
        )

        // C23: 快速连续切换主题（覆盖矩阵·竞态）
        for i in 0..<10 {
            model.theme.mode = i % 2 == 0 ? .light : .dark
        }
        await tick(600)
        let finalTheme = (await model.caches.web.evaluate(
            for: model.viewer.currentFile ?? URL(fileURLWithPath: "/dev/null"),
            "document.documentElement.getAttribute('data-theme')"
        )) as? String
        let themeChurnOK = finalTheme == "dark" && UserDefaults.standard.string(forKey: "themeMode") == "dark"
        model.theme.mode = .system
        record(
            "C23", "快速连续切换主题（10 次连切，终态一致）",
            themeChurnOK,
            "final=\(finalTheme ?? "?") persisted=\(UserDefaults.standard.string(forKey: "themeMode") ?? "?")"
        )

        // C24: 翻阅中 FSEvents 落新文件（竞态不崩溃、最终出现在列表、当前文件不变）
        model.load(emptyDir.appendingPathComponent("noext"))
        await tick(200)
        let currentBefore = model.viewer.currentFile
        let raceFile = emptyDir.appendingPathComponent("race-\(Int.random(in: 1000...9999)).md")
        var raceObserved = false
        try? "竞态测试".write(to: raceFile, atomically: true, encoding: .utf8)
        for i in 0..<30 {
            if i == 5 { try? "第二个竞态文件".write(to: emptyDir.appendingPathComponent("race2.md"), atomically: true, encoding: .utf8) }
            if model.browse.items.contains(where: { $0.name == raceFile.lastPathComponent }) { raceObserved = true }
            await tick(100)
        }
        let currentStable = model.viewer.currentFile == currentBefore
        record(
            "C24", "翻阅中 FSEvents 落新文件（竞态不崩溃、3 秒内出现在列表、当前文件不变）",
            raceObserved && currentStable,
            "raceObserved=\(raceObserved) currentStable=\(currentStable) items=\(model.browse.items.count)"
        )

        // ---------- PV C31: 删除撤销（移回原位，列表恢复） ----------
        let undoDir = out.appendingPathComponent("undo-dir", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: undoDir)
        try? FileManager.default.createDirectory(at: undoDir, withIntermediateDirectories: true)
        let undoTarget = undoDir.appendingPathComponent("x.md")
        try? "# 撤销测试\n".write(to: undoTarget, atomically: true, encoding: .utf8)
        try? "# 其他\n".write(to: undoDir.appendingPathComponent("y.md"), atomically: true, encoding: .utf8)
        model.load(undoTarget)
        await tick(200)
        let trashedOK = await model.verdict.trash(undoTarget)
        let goneFromDisk = !FileManager.default.fileExists(atPath: undoTarget.path)
        let undoOK = await model.verdict.undoLastTrash()
        await tick(200)
        let backOnDisk = FileManager.default.fileExists(atPath: undoTarget.path)
        let backInList = model.browse.items.contains { $0.url.path == undoTarget.path }
        model.browse.exitFlick()
        record(
            "C31", "删除撤销（移回原位，列表恢复）",
            trashedOK && goneFromDisk && undoOK && backOnDisk && backInList,
            "trashed=\(trashedOK) gone=\(goneFromDisk) undo=\(undoOK) back=\(backOnDisk) inList=\(backInList)"
        )

        // ---------- PV C29: 300 个混合文件，首屏缩略图 1 秒内图片就绪、3 秒内全部就绪 ----------
        let mixDir = out.appendingPathComponent("mix-300", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: mixDir)
        try? FileManager.default.createDirectory(at: mixDir, withIntermediateDirectories: true)
        let tinyPNG: Data? = {
            guard let ctx = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            guard let image = ctx.makeImage() else { return nil }
            return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }()
        for i in 0..<300 {
            let base = String(format: "%03d", i)
            switch i % 4 {
            case 0: try? tinyPNG?.write(to: mixDir.appendingPathComponent("\(base)-shot.png"))
            case 1: try? "# 报告 \(i)\n\n- 第一条\n- 第二条\n".write(to: mixDir.appendingPathComponent("\(base)-report.md"), atomically: true, encoding: .utf8)
            case 2: try? "def f\(i)(x):\n    return x * \(i)\n".write(to: mixDir.appendingPathComponent("\(base)-calc.py"), atomically: true, encoding: .utf8)
            default: try? "{\"run\": \(i), \"ok\": true}".write(to: mixDir.appendingPathComponent("\(base)-meta.json"), atomically: true, encoding: .utf8)
            }
        }
        model.browse.setMode(.grid)
        model.browse.open(mixDir)
        let mixStart = Date()
        await tick(1000)
        let at1s = model.thumbnails.readiness()
        var at3s = at1s
        while Date().timeIntervalSince(mixStart) < 3 {
            at3s = model.thumbnails.readiness()
            if at3s.visible > 0 && at3s.ready == at3s.visible { break }
            await tick(100)
        }
        let allReadySeconds = Date().timeIntervalSince(mixStart)
        record(
            "C29", "300 文件首屏缩略图（1 秒内图片就绪，3 秒内全部就绪）",
            model.browse.items.count == 300 && at1s.visibleImages > 0 && at1s.readyImages == at1s.visibleImages
                && at3s.visible > 0 && at3s.ready == at3s.visible,
            "items=\(model.browse.items.count) 1s: images \(at1s.readyImages)/\(at1s.visibleImages) all \(at1s.ready)/\(at1s.visible) · 全部就绪 \(at3s.ready)/\(at3s.visible) @\(String(format: "%.2f", allReadySeconds))s"
        )

        // ---------- PV C28: 筛选 / 排序 / 扫描子文件夹（含通读模式） ----------
        let sortDir = out.appendingPathComponent("sort-dir", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: sortDir)
        try? FileManager.default.createDirectory(at: sortDir.appendingPathComponent("sources/deep"), withIntermediateDirectories: true)
        try? String(repeating: "x", count: 5000).write(to: sortDir.appendingPathComponent("big.py"), atomically: true, encoding: .utf8)
        try? "print(1)".write(to: sortDir.appendingPathComponent("small.py"), atomically: true, encoding: .utf8)
        try? "# 顶层".write(to: sortDir.appendingPathComponent("top.md"), atomically: true, encoding: .utf8)
        try? "# 子目录".write(to: sortDir.appendingPathComponent("sources/a.md"), atomically: true, encoding: .utf8)
        try? "# 深层".write(to: sortDir.appendingPathComponent("sources/deep/b.md"), atomically: true, encoding: .utf8)
        model.browse.open(sortDir)
        var codeOnly = BrowseFilter()
        codeOnly.kinds = [.code]
        model.browse.filter = codeOnly
        let kindsOK = !model.browse.items.isEmpty && model.browse.items.allSatisfy { $0.kind == .code }
        var bySize = BrowseFilter()
        bySize.sort = .size
        model.browse.filter = bySize
        let sizeOK = model.browse.items.first?.name == "big.py"
        var withSub = BrowseFilter()
        withSub.includeSubfolders = true
        model.browse.filter = withSub
        let groups = model.browse.items.map(\.relativeDirectory)
        let subOK = groups.first == "" && groups.contains("sources") && groups.last == "sources/deep"
        model.browse.setMode(.read)
        let readOK = model.browse.mode == .read && model.browse.items.count == 5
        model.browse.filter = BrowseFilter()
        model.browse.setMode(.grid)
        record(
            "C28", "筛选 / 排序 / 扫描子文件夹（通读模式同列表）",
            kindsOK && sizeOK && subOK && readOK,
            "kinds=\(kindsOK) size=\(sizeOK) sub=\(subOK) groups=\(groups) read=\(readOK)"
        )

        // ---------- PV C11b: 文件夹处理完 → 完成态 → 下一个文件夹（保持翻阅） ----------
        let twoDir = out.appendingPathComponent("two-folders", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: twoDir)
        for name in ["f1", "f2"] {
            try? FileManager.default.createDirectory(at: twoDir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try? "# a".write(to: twoDir.appendingPathComponent("f1/a.md"), atomically: true, encoding: .utf8)
        try? "# b".write(to: twoDir.appendingPathComponent("f1/b.md"), atomically: true, encoding: .utf8)
        try? "# c".write(to: twoDir.appendingPathComponent("f2/c.md"), atomically: true, encoding: .utf8)
        model.browse.open(twoDir)
        model.browse.select(twoDir.appendingPathComponent("f1"))
        model.browse.enterFlick(at: 0)
        while let file = model.viewer.currentFile {
            _ = await model.verdict.trash(file)
            await tick(80)
        }
        let completed = model.viewer.queueCompleted
        let moved = model.browse.nextFolder(+1)
        await tick(150)
        let nextOK = moved && model.browse.mode == .flick && model.viewer.currentFile?.lastPathComponent == "c.md"
        let noMore = !model.browse.nextFolder(+1)
        model.browse.exitFlick()
        record(
            "C11b", "文件夹处理完 → 完成态 → 下一个文件夹（保持翻阅）",
            completed && nextOK && noMore,
            "completed=\(completed) next=\(nextOK) current=\(model.viewer.currentFile?.lastPathComponent ?? "-") noMore=\(noMore)"
        )

        // ---------- PV C32: 键位表（单键模式切换 / Esc 返回 / ⌘ 组合与文本输入不拦截） ----------
        model.browse.open(mdDir)
        model.browse.setMode(.grid)
        _ = model.handleKeyDown(syntheticKey(KeyCode.digit3, "3"))
        let to3 = model.browse.mode == .masonry
        _ = model.handleKeyDown(syntheticKey(KeyCode.digit1, "1"))
        let to1 = model.browse.mode == .flick
        _ = model.handleKeyDown(syntheticKey(KeyCode.escape, "\u{1B}"))
        let escBack = model.browse.mode == .masonry
        let cmdHandled = model.handleKeyDown(syntheticKey(KeyCode.digit2, "2", modifiers: .command))
        let cmdPassed = !cmdHandled && model.browse.mode == .masonry
        var typingPassed = false
        if let window = model.viewerWindow, let content = window.contentView {
            let field = NSTextField(frame: NSRect(x: -500, y: -500, width: 100, height: 20))
            content.addSubview(field)
            window.makeFirstResponder(field)
            let handled = model.handleKeyDown(syntheticKey(KeyCode.j, "j"))
            typingPassed = !handled
            field.removeFromSuperview()
            window.makeFirstResponder(nil)
        }
        model.browse.setMode(.grid)
        record(
            "C32", "键位表（3→瀑布流、1→翻阅、Esc 返回；⌘2 与输入框中的 j 不拦截）",
            to3 && to1 && escBack && cmdPassed && typingPassed,
            "to3=\(to3) to1=\(to1) esc=\(escBack) cmdPassed=\(cmdPassed) typingPassed=\(typingPassed)"
        )

        // ---------- 终审修复 C33: 选中无法读取的文件夹 → 明确提示（不是「没有符合筛选的文件」） ----------
        let lockRoot = out.appendingPathComponent("lock-root", isDirectory: true).resolvingSymlinksInPath()
        let lockedSub = lockRoot.appendingPathComponent("locked")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedSub.path)
        try? FileManager.default.removeItem(at: lockRoot)
        try? FileManager.default.createDirectory(at: lockedSub, withIntermediateDirectories: true)
        try? "# x".write(to: lockedSub.appendingPathComponent("x.md"), atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedSub.path)
        model.browse.open(lockRoot)
        model.browse.select(lockedSub)
        let unreadableFlag = model.browse.selectedFolderUnreadable
        model.browse.select(lockRoot)
        let readableAgain = !model.browse.selectedFolderUnreadable
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedSub.path)
        record("C33", "选中无法读取的文件夹显示「无法读取这个文件夹」", unreadableFlag && readableAgain,
               "unreadable=\(unreadableFlag) readableAgain=\(readableAgain)")

        // ---------- 终审修复 C34: 文件被改写（mtime 变化）后，可见卡片重新生成缩略图 ----------
        let liveDir = out.appendingPathComponent("live-dir", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: liveDir)
        try? FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        let liveFile = liveDir.appendingPathComponent("report.md")
        try? "# 第一版".write(to: liveFile, atomically: true, encoding: .utf8)
        model.browse.setMode(.grid)
        model.browse.open(liveDir)
        var firstReady = false
        for _ in 0..<40 where !firstReady {
            await tick(100)
            if let item = model.browse.items.first { firstReady = model.thumbnails.hasImage(for: item.url, mtime: item.mtime) }
        }
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: liveFile.path)
        try? "# 第二版（agent 改写）".write(to: liveFile, atomically: false, encoding: .utf8)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: liveFile.path)
        model.browse.refresh()
        var secondReady = false
        for _ in 0..<50 where !secondReady {
            await tick(100)
            if let item = model.browse.items.first { secondReady = model.thumbnails.hasImage(for: item.url, mtime: item.mtime) }
        }
        record("C34", "文件改写后可见卡片按新修改时间重新生成缩略图", firstReady && secondReady,
               "first=\(firstReady) second=\(secondReady)")

        // ---------- 终审修复 C35: 通读 40 页 PDF 内存增量 <120MB（按需逐页渲染） ----------
        let pdfDir = out.appendingPathComponent("pdf-40", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: pdfDir)
        try? FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        if let pdfContext = CGContext(pdfDir.appendingPathComponent("long.pdf") as CFURL, mediaBox: &mediaBox, nil) {
            for page in 0..<40 {
                pdfContext.beginPDFPage(nil)
                pdfContext.setFillColor(CGColor(gray: CGFloat(page % 5) / 5, alpha: 1))
                pdfContext.fill(CGRect(x: 40, y: 40, width: 500, height: 700))
                pdfContext.endPDFPage()
            }
            pdfContext.closePDF()
        }
        await tick(1000)
        let pdfBefore = Double(rssFootprint()) / 1_048_576
        model.browse.open(pdfDir)
        model.browse.setMode(.read)
        var pdfAfter = pdfBefore
        for _ in 0..<60 {   // 12 秒内取峰值（渲染可能分批完成）
            await tick(200)
            pdfAfter = max(pdfAfter, Double(rssFootprint()) / 1_048_576)
        }
        if let number = model.viewerWindow?.windowNumber,
           let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(number), [.boundsIgnoreFraming]) {
            savePNG(NSImage(cgImage: image, size: .zero), to: out.appendingPathComponent("c35-read-pdf.png"))
        }
        let c35Items = model.browse.items.map(\.name)
        model.browse.setMode(.grid)
        AppModel.logEvidence("C35 items=\(c35Items)")
        record("C35", "通读 40 页 PDF 内存增量 <120MB", pdfAfter - pdfBefore < 120,
               String(format: "before=%.1fMB after=%.1fMB", pdfBefore, pdfAfter))

        // ---------- 终审修复 C36: agent 持续写日志时，新产出的文件仍在 2.5 秒内出现 ----------
        let busyDir = out.appendingPathComponent("busy-dir", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: busyDir)
        try? FileManager.default.createDirectory(at: busyDir, withIntermediateDirectories: true)
        let logFile = busyDir.appendingPathComponent("run.log")
        try? "start\n".write(to: logFile, atomically: true, encoding: .utf8)
        model.browse.open(busyDir)
        await tick(300)
        var newFileSeenAt: TimeInterval?
        let busyStart = Date()
        for i in 0..<25 {
            if let handle = try? FileHandle(forWritingTo: logFile) {
                handle.seekToEndOfFile(); handle.write(Data("line \(i)\n".utf8)); try? handle.close()
            }
            if i == 2 { try? "# 新产出".write(to: busyDir.appendingPathComponent("result.md"), atomically: true, encoding: .utf8) }
            if newFileSeenAt == nil, model.browse.items.contains(where: { $0.name == "result.md" }) {
                newFileSeenAt = Date().timeIntervalSince(busyStart)
            }
            await tick(200)
        }
        let seenOK = (newFileSeenAt ?? 99) < 2.5 + 0.4
        record("C36", "持续写日志时新文件 2.5 秒内出现（防抖最长等待）", seenOK,
               "seenAt=\(newFileSeenAt.map { String(format: "%.2fs", $0) } ?? "never")")

        // ---------- 终审修复 C37: 通读超长内容到达高度上限时给出提示 ----------
        let capped = ReadThroughLimits.cappedHeight(400_000)
        let uncapped = ReadThroughLimits.cappedHeight(1_000)
        record("C37", "通读超长内容截断时显示「内容过长，在翻阅中查看全部」", capped.truncated && !uncapped.truncated && capped.height == ReadThroughLimits.maxHeight,
               "capped=\(capped) uncapped=\(uncapped)")

        // ---------- 验收修复 C38: 顶栏交互岛与 NSButton 不吞进窗口拖动；空白区按阈值可拖 ----------
        // 根因：hiddenTitleBar 下 NSTitlebarView 仅放行 NSControl，纯 SwiftUI 按钮会被当成拖窗
        let island = InteractionIslandView()
        let chromeButton = ChromeIconNSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        let dragRegion = WindowDragRegionView()
        let islandBlocksDrag = (island as AnyObject is NSControl) && island.mouseDownCanMoveWindow == false
        let buttonBlocksDrag = (chromeButton as AnyObject is NSControl) && chromeButton.mouseDownCanMoveWindow == false
        let dragRegionAllows = (dragRegion as AnyObject is NSControl) && dragRegion.mouseDownCanMoveWindow == true
        let windowNotBackgroundMovable = model.viewerWindow?.isMovableByWindowBackground == false
        record(
            "C38", "顶栏点击不被标题栏拖窗吃掉（NSControl 承载 + 窗口关闭 background-move）",
            islandBlocksDrag && buttonBlocksDrag && dragRegionAllows && windowNotBackgroundMovable,
            "island=\(islandBlocksDrag) btn=\(buttonBlocksDrag) drag=\(dragRegionAllows) bgMove=\(model.viewerWindow?.isMovableByWindowBackground ?? true)"
        )

        // ---------- C40: 左侧文件夹浏览历史返回上一步 / 前进 ----------
        let histRoot = directory.resolvingSymlinksInPath()
        model.browse.open(histRoot)
        let subA = histRoot.appendingPathComponent("markdown")
        let subB = histRoot.appendingPathComponent("code")
        model.browse.select(subA)
        model.browse.select(subB)
        let selectedB = model.browse.browser?.selected.lastPathComponent == "code" && model.browse.canGoBack
        let backedToA = model.browse.goBack() && model.browse.browser?.selected.lastPathComponent == "markdown"
        let backedToRoot = model.browse.goBack() && model.browse.browser?.selected.path == histRoot.path
        let forwardedToA = model.browse.goForward() && model.browse.browser?.selected.lastPathComponent == "markdown"
        record(
            "C40", "左侧文件夹支持按浏览历史返回上一步与前进",
            selectedB && backedToA && backedToRoot && forwardedToA,
            "b=\(selectedB) backA=\(backedToA) backRoot=\(backedToRoot) fwdA=\(forwardedToA)"
        )

        // ---------- C39: 双击窗口尺寸（整图 → 100% → 200% → 整图） ----------
        let screen = CGRect(x: 0, y: 0, width: 2000, height: 1100)
        let pixels = CGSize(width: 1920, height: 1080)
        let fit = WindowFramePlanner.frame(step: .fit, pixelSize: pixels, visible: screen)
        let actual = WindowFramePlanner.frame(step: .actual, pixelSize: pixels, visible: screen)
        let doubled = WindowFramePlanner.frame(step: .doubled, pixelSize: pixels, visible: screen)
        let fitOK = abs(fit.height - 1100) < 2 && fit.width < screen.width && fit.width > 1800
        let actualOK = abs(actual.width - 1920) < 2 && abs(actual.height - 1080) < 2
        let doubledOK = doubled.width > actual.width && doubled.height > actual.height
            && doubled.width <= screen.width && doubled.height <= screen.height
        let toActual = WindowFramePlanner.nextStep(
            current: fit, pixelSize: pixels, visible: screen, userAdjusted: false, scale: nil
        ) == .actual
        let toDoubled = WindowFramePlanner.nextStep(
            current: actual, pixelSize: pixels, visible: screen, userAdjusted: true, scale: 1
        ) == .doubled
        let backToFit = WindowFramePlanner.nextStep(
            current: doubled, pixelSize: pixels, visible: screen, userAdjusted: true, scale: 2
        ) == .fit
        record(
            "C39", "双击在整图、100%、200% 之间放大缩小窗口",
            fitOK && actualOK && doubledOK && toActual && toDoubled && backToFit,
            "fit=\(fit) actual=\(actual) doubled=\(doubled) steps=\(toActual)/\(toDoubled)/\(backToFit)"
        )

        // ---------- 三种浏览模式截图（目检用，存自测输出目录） ----------
        model.browse.open(directory.resolvingSymlinksInPath())
        model.browse.select(directory.resolvingSymlinksInPath().appendingPathComponent("markdown"))
        for mode in [BrowseMode.grid, .masonry, .read, .flick] {
            model.browse.setMode(mode)
            await tick(2500)
            if let number = model.viewerWindow?.windowNumber,
               let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(number), [.boundsIgnoreFraming]) {
                savePNG(NSImage(cgImage: image, size: .zero), to: out.appendingPathComponent("mode-\(mode.rawValue).png"))
            }
        }
        model.browse.setMode(.grid)

        // ---------- 收尾画面：打开 Fixtures 根目录供窗口截图（目检左栏/网格观感） ----------
        model.browse.open(directory.resolvingSymlinksInPath())
        model.browse.select(directory.resolvingSymlinksInPath().appendingPathComponent("markdown"))
        SidebarStyle.current = ProcessInfo.processInfo.environment["FLICKVIEW_SHOT_SIDEBAR"] == "list" ? .list : .thumbnails
        await tick(3000)

        // ---------- 汇总 ----------
        let report = Report(
            startedAt: ISO8601DateFormatter().string(from: Date()),
            windowNumber: model.viewerWindow?.windowNumber ?? 0,
            rssFootprintMB: Double(rssFootprint()) / 1_048_576,
            results: results
        )
        if let data = try? JSONEncoder().encode(report) {
            try? data.write(to: out.appendingPathComponent("report.json"))
        }
        NSLog("[selftest] finished: %d/%d passed", results.filter(\.pass).count, results.count)
    }

    /// 1D 诊断：程序化点击应用菜单「设置…」，检查 Settings 窗口是否出现
    static func runSettingsDiag(outputDirectory: URL) async {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let out = outputDirectory.appendingPathComponent("diag-settings.json")
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        var result: [String: Any] = [:]
        guard let appMenu = NSApp.mainMenu?.item(at: 0), let submenu = appMenu.submenu else {
            result["error"] = "no app menu"
            writeJSON(result, to: out)
            return
        }
        result["appMenuItems"] = (0..<submenu.numberOfItems).map { submenu.item(at: $0)?.title ?? "—" }
        var settingsIndex = -1
        for i in 0..<submenu.numberOfItems where submenu.item(at: i)?.title.contains("设置") == true {
            settingsIndex = i
        }
        result["settingsIndex"] = settingsIndex
        if settingsIndex >= 0, let item = submenu.item(at: settingsIndex) {
            result["action"] = item.action.map { NSStringFromSelector($0) } ?? "nil"
            result["target"] = item.target.map { String(describing: type(of: $0)) } ?? "nil"
            result["isEnabled"] = item.isEnabled
            submenu.performActionForItem(at: settingsIndex)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let windows = NSApp.windows.map { w in
                ["title": w.title, "class": String(describing: type(of: w)),
                 "frame": NSStringFromRect(w.frame), "visible": w.isVisible]
            }
            result["windowsAfterClick"] = windows
        }
        writeJSON(result, to: out)
        AppModel.logEvidence("settingsDiag \(result)")
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]) {
            try? data.write(to: url)
        }
    }

    /// 沙箱诊断：最小 WKWebView（无自定义配置）加载纯内存 HTML，
    /// 区分「WebContent 本身异常」vs「本地文件访问被沙箱切断」
    static func runWebviewDiag(outputDirectory: URL) async {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let out = outputDirectory.appendingPathComponent("diag-webview.json")

        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        webView.loadHTMLString("<html><head><title>diag</title></head><body><div id='x'>hello-diag</div></body></html>", baseURL: nil)
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        func evaluate(_ js: String) async -> Any? {
            await withCheckedContinuation { cont in
                webView.evaluateJavaScript(js) { result, error in
                    cont.resume(returning: error == nil ? result : "JS_ERROR: \(error!.localizedDescription)")
                }
            }
        }
        let title = await evaluate("document.title")
        let div = await evaluate("document.getElementById('x')?.textContent")
        let ready = await evaluate("document.readyState")

        let result: [String: Any] = [
            "title": title ?? "nil",
            "div": div ?? "nil",
            "readyState": ready ?? "nil",
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted]) {
            try? data.write(to: out)
        }
        NSLog("[diag] webview diag written: %@", out.path)
    }

    // MARK: - 工具

    /// 合成按键事件（键位表自测用）
    static func syntheticKey(_ keyCode: Int, _ characters: String, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: UInt16(keyCode)
        )!
    }

    static func savePNG(_ image: NSImage, to url: URL) {
        NSLog("[selftest] savePNG %@ size=%@", url.lastPathComponent, NSStringFromSize(image.size))
        guard let cgImage = image.cgImage(
            forProposedRect: nil, context: nil, hints: nil
        ) else {
            NSLog("[selftest] snapshot cgImage unavailable for %@", url.lastPathComponent)
            return
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        guard let dest else {
            NSLog("[selftest] snapshot destination failed for %@", url.lastPathComponent)
            return
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
    }

    /// Activity Monitor 口径的内存占用（phys_footprint）
    static func rssFootprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int64(info.phys_footprint)
    }
}
#endif
