import SwiftUI

struct IOSRootView: View {
    @EnvironmentObject private var session: IOSSession
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var pickingFolder = false
    @State private var showingFilter = false
    @State private var didHandleLaunch = false

    var body: some View {
        Group {
            if sizeClass == .regular {
                NavigationSplitView {
                    sidebar
                } detail: {
                    detail
                }
            } else {
                NavigationStack {
                    sidebar
                        .navigationDestination(isPresented: folderPresented) {
                            detail
                        }
                }
            }
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            session.importFolder(result)
        }
        .sheet(isPresented: $showingFilter) {
            IOSFilterSheet()
                .environmentObject(session)
        }
        .fullScreenCover(isPresented: Binding(
            get: { session.showingFlick },
            set: { presented in
                if !presented { session.closeFlick() }
            }
        )) {
            IOSFlickView(viewer: session.viewer)
                .environmentObject(session)
                .environmentObject(session.theme)
        }
        .onAppear {
            session.restore()
            session.applyTheme(colorScheme)
            if !didHandleLaunch, ProcessInfo.processInfo.arguments.contains("--open-samples") {
                didHandleLaunch = true
                session.openFirstMarkdownAfterLoad = ProcessInfo.processInfo.arguments.contains("--open-first")
                session.openSamples()
            }
        }
        .onChange(of: colorScheme) { _, scheme in
            session.applyTheme(scheme)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session.absorbShareInbox()
            }
        }
        .alert("FlickView", isPresented: statusPresented) {
            Button("好") { session.status = nil }
        } message: {
            Text(session.status ?? "")
        }
    }

    private var folderPresented: Binding<Bool> {
        Binding(
            get: { session.browser != nil },
            set: { presented in
                if !presented { session.closeFolder() }
            }
        )
    }

    private var statusPresented: Binding<Bool> {
        Binding(get: { session.status != nil }, set: { if !$0 { session.status = nil } })
    }

    private var sidebar: some View {
        List {
            if session.locations.isEmpty {
                Text("还没有文件夹")
                    .foregroundStyle(.secondary)
            } else {
                Section("位置") {
                    ForEach(session.locations) { location in
                        Button {
                            session.selectLocation(location)
                        } label: {
                            Label(location.title, systemImage: location.persisted ? "folder" : "internaldrive")
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            if session.browser != nil {
                Section(session.currentFolderTitle) {
                    if session.canGoUp {
                        Button {
                            session.goUp()
                        } label: {
                            Label("上一级", systemImage: "arrow.up.left")
                        }
                    }
                    if session.subfolders.isEmpty {
                        Text("没有子文件夹")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.subfolders, id: \.path) { folder in
                        HStack {
                            Button {
                                session.selectSubfolder(folder)
                            } label: {
                                Label(folder.lastPathComponent, systemImage: "folder")
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                session.enterSubfolder(folder)
                            } label: {
                                Image(systemName: "chevron.right")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("进入 \(folder.lastPathComponent)")
                        }
                    }
                }
            }
        }
        .navigationTitle("FlickView")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("打开", systemImage: "folder.badge.plus") { pickingFolder = true }
            }
            ToolbarItem(placement: .bottomBar) {
                Button("示例") { session.openSamples() }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if session.browser == nil {
            empty
        } else {
            VStack(spacing: 0) {
                modeBar
                if session.unreadable {
                    ContentUnavailableView("无法读取这个文件夹", systemImage: "lock", description: Text("重新授权，或换一个文件夹"))
                } else if session.displayedItems.isEmpty {
                    ContentUnavailableView(
                        session.isLoading ? "正在读取" : "这个文件夹里没有符合筛选的文件",
                        systemImage: "doc",
                        description: Text(session.isLoading ? "文件多时需要一点时间" : "换筛选，或打开另一个文件夹")
                    )
                } else {
                    switch session.mode {
                    case .flick, .grid:
                        IOSGrid(items: session.displayedItems) { session.openFlick(at: $0) }
                    case .masonry:
                        IOSMasonry(items: session.displayedItems) { session.openFlick(at: $0) }
                    case .read:
                        IOSReadThrough(items: session.displayedItems)
                    }
                }
            }
            .navigationTitle(session.currentFolderTitle)
            .searchable(text: Binding(get: { session.searchText }, set: { session.searchText = $0 }), prompt: "文件名")
            .refreshable { await session.reload() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("筛选", systemImage: "line.3.horizontal.decrease.circle") { showingFilter = true }
                }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text("把 agent 的产出文件夹打开")
                .font(.title3)
            Text("授权后可以翻阅、网格、瀑布流和通读。文件留在原处。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("打开文件夹") { pickingFolder = true }
                .buttonStyle(.borderedProminent)
            Button("先看示例") { session.openSamples() }
        }
        .padding(28)
    }

    private var modeBar: some View {
        Picker("查看", selection: Binding(get: { session.mode }, set: { session.mode = $0 })) {
            ForEach(IOSBrowseMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .onChange(of: session.mode) { _, mode in
            if mode == .flick, let first = session.displayedItems.first {
                session.openFlick(at: first)
                session.mode = .grid
            }
        }
    }
}

struct IOSFilterSheet: View {
    @EnvironmentObject private var session: IOSSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("类型") {
                    ForEach(FileKind.allCases, id: \.self) { kind in
                        Toggle(kindLabel(kind), isOn: binding(kind))
                    }
                }
                Toggle("包含子文件夹", isOn: filterBinding(\.includeSubfolders))
                Picker("排序", selection: filterBinding(\.sort)) {
                    Text("名称").tag(BrowseSort.name)
                    Text("修改时间").tag(BrowseSort.modified)
                    Text("大小").tag(BrowseSort.size)
                    Text("类型").tag(BrowseSort.kind)
                }
                Toggle("翻阅循环", isOn: filterBinding(\.loop))
            }
            .navigationTitle("筛选")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: session.filter) { _, filter in
                session.viewer.loops = filter.loop
                Task { await session.reload() }
            }
        }
    }

    private func binding(_ kind: FileKind) -> Binding<Bool> {
        Binding(
            get: { session.filter.kinds.contains(kind) },
            set: { on in
                var next = session.filter
                if on { next.kinds.insert(kind) } else { next.kinds.remove(kind) }
                session.filter = next
            }
        )
    }

    private func filterBinding<Value>(_ keyPath: WritableKeyPath<BrowseFilter, Value>) -> Binding<Value> {
        Binding(
            get: { session.filter[keyPath: keyPath] },
            set: { newValue in
                var next = session.filter
                next[keyPath: keyPath] = newValue
                session.filter = next
            }
        )
    }

    private func kindLabel(_ kind: FileKind) -> String {
        switch kind {
        case .markdown: return "Markdown"
        case .html: return "HTML"
        case .pdf: return "PDF"
        case .code: return "代码与文本"
        case .json: return "JSON"
        case .image: return "图片"
        case .video: return "视频"
        case .document: return "文档"
        case .other: return "其他"
        }
    }
}

struct IOSGrid: View {
    @EnvironmentObject private var session: IOSSession
    let items: [BrowseItem]
    let onOpen: (BrowseItem) -> Void
    private let columns = [GridItem(.adaptive(minimum: 148), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(items) { item in
                    Button { onOpen(item) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            IOSThumbnail(item: item, width: 160)
                                .frame(height: 110)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(item.name)
                                .font(.caption)
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                            HStack {
                                Text(FileKind.badge(for: item.url))
                                if session.keptPaths.contains(item.url.path) {
                                    Text("已保留")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
    }
}

struct IOSMasonry: View {
    @EnvironmentObject private var session: IOSSession
    let items: [BrowseItem]
    let onOpen: (BrowseItem) -> Void

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 12) {
                column(items.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element))
                column(items.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map(\.element))
            }
            .padding(16)
        }
    }

    private func column(_ columnItems: [BrowseItem]) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(columnItems) { item in
                Button { onOpen(item) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        IOSThumbnail(item: item, width: 180)
                            .frame(height: height(for: item))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(item.name).font(.caption).lineLimit(2).foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func height(for item: BrowseItem) -> CGFloat {
        switch item.kind {
        case .image, .video: return 150
        case .markdown, .html, .pdf, .document: return 220
        default: return 120
        }
    }
}

struct IOSReadThrough: View {
    @EnvironmentObject private var session: IOSSession
    let items: [BrowseItem]
    private var shown: [BrowseItem] { Array(items.prefix(40)) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                if items.count > shown.count {
                    Text("通读先显示前 \(shown.count) 个，共 \(items.count) 个")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(shown) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.name).font(.headline)
                        session.registry.makeView(for: item.url)
                            .frame(minHeight: 320)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(16)
        }
    }
}

struct IOSThumbnail: View {
    @EnvironmentObject private var session: IOSSession
    @Environment(\.colorScheme) private var colorScheme
    let item: BrowseItem
    let width: CGFloat
    @State private var entry: ThumbnailEntry?

    var body: some View {
        ZStack {
            if let image = entry?.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(Color.fvSeparator.opacity(0.35))
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: "\(item.url.path)|\(item.mtime.timeIntervalSince1970)|\(colorScheme)") {
            let theme = session.theme.resolvedRenderTheme(matching: colorScheme)
            entry = session.thumbnails.entry(
                for: item.url, kind: item.kind, mtime: item.mtime,
                pixelWidth: width * 2, theme: theme
            )
            session.thumbnails.setVisible(item.url, true)
        }
        .onDisappear { session.thumbnails.setVisible(item.url, false) }
    }

    private var symbol: String {
        switch item.kind {
        case .markdown: return "doc.richtext"
        case .html: return "globe"
        case .pdf, .document: return "doc.text"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .json: return "curlybraces"
        case .image: return "photo"
        case .video: return "film"
        case .other: return "doc"
        }
    }
}
