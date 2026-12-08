import SwiftUI

struct IOSFlickView: View {
    @EnvironmentObject private var session: IOSSession
    @ObservedObject var viewer: ViewerModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var page = 0
    @State private var renaming = false
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if viewer.queueCompleted || viewer.currentFile == nil {
                    finished
                } else {
                    pager
                    if let hint = viewer.edgeHint {
                        Text(hint.label)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, 8)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            }
            .navigationTitle(viewer.positionLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { session.closeFlick() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(viewer.showRaw ? "渲染" : "源码") { viewer.toggleRaw() }
                        .disabled(viewer.currentFile == nil)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("保留", systemImage: "star") { Task { await session.keepCurrent() } }
                        .disabled(viewer.currentFile == nil)
                    Button("重命名", systemImage: "pencil") {
                        renameText = viewer.currentFile?.deletingPathExtension().lastPathComponent ?? ""
                        renaming = true
                    }
                    .disabled(viewer.currentFile == nil)
                    Button("移出", systemImage: "trash") { Task { await session.discardCurrent() } }
                        .disabled(viewer.currentFile == nil)
                }
            }
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .onAppear {
            page = viewer.index
            session.applyTheme(colorScheme)
        }
        .onChange(of: viewer.index) { _, index in
            if page != index { page = index }
        }
        .alert("重命名", isPresented: $renaming) {
            TextField("文件名", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("重命名") { Task { await session.renameCurrent(to: renameText) } }
        } message: {
            Text("保留原来的扩展名。同名文件已存在时不会覆盖。")
        }
        .background {
            Group {
                Button("") { viewer.go(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("") { viewer.go(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("") { viewer.go(1) }.keyboardShortcut("j", modifiers: [])
                Button("") { viewer.go(-1) }.keyboardShortcut("k", modifiers: [])
                Button("") { session.closeFlick() }.keyboardShortcut(.escape, modifiers: [])
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var pager: some View {
        if viewer.files.isEmpty {
            Color.clear
        } else {
            TabView(selection: $page) {
                ForEach(Array(viewer.files.enumerated()), id: \.offset) { index, url in
                    pageBody(url)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: page) { _, newPage in
                if newPage != viewer.index {
                    viewer.setIndex(newPage)
                }
                if newPage == 0 || newPage == viewer.files.count - 1 {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
        }
    }

    @ViewBuilder
    private func pageBody(_ url: URL) -> some View {
        Group {
            if viewer.showRaw && viewer.currentFile == url {
                RawTextView(file: url, caches: session.caches)
            } else {
                session.registry.makeView(for: url)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.fvWindow)
    }

    private var finished: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 42, weight: .light))
            Text("这个列表已经处理完")
                .font(.title3)
            Button("返回") { session.closeFlick() }
                .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
    }
}
