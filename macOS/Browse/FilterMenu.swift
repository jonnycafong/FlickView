import AppKit
import SwiftUI

/// 筛选与排序（spec §3.5）：文件类型多选、扫描子文件夹、循环翻阅、排序单选（原生 NSMenu 承载）
struct FilterMenu: View {
    @ObservedObject var browse: BrowserModel

    private static let kinds: [FileKind] = [.markdown, .html, .document, .pdf, .code, .json, .image, .video]
    private static let sorts: [(BrowseSort, String)] = [
        (.name, "按名称"),
        (.modified, "按修改时间（新→旧）"),
        (.size, "按文件大小"),
        (.kind, "按文件类型"),
    ]

    var body: some View {
        ChromeMenuButton(
            symbol: "line.3.horizontal.decrease",
            help: "筛选与排序",
            isOn: isFiltered
        ) {
            buildMenu()
        }
        .frame(width: 24, height: 22)
        .disabled(!browse.hasLocation)
    }

    private var isFiltered: Bool {
        browse.filter.kinds != Set(FileKind.allCases) || !browse.filter.includeSubfolders
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(.sectionHeader(title: "文件类型"))
        for kind in Self.kinds {
            let checked = browse.filter.kinds.contains(kind)
            menu.addItem(.action(kind.filterLabel, state: checked ? .on : .off) {
                var f = browse.filter
                if f.kinds.contains(kind) {
                    f.kinds.remove(kind)
                } else {
                    f.kinds.insert(kind)
                }
                browse.filter = f
            })
        }

        menu.addItem(.separator())
        menu.addItem(.action("扫描子文件夹", state: browse.filter.includeSubfolders ? .on : .off) {
            var f = browse.filter
            f.includeSubfolders.toggle()
            browse.filter = f
        })
        menu.addItem(.action("循环翻阅", state: browse.filter.loop ? .on : .off) {
            var f = browse.filter
            f.loop.toggle()
            browse.filter = f
        })

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "排序"))
        for (sort, title) in Self.sorts {
            menu.addItem(.action(title, state: browse.filter.sort == sort ? .on : .off) {
                var f = browse.filter
                f.sort = sort
                browse.filter = f
            })
        }

        return menu
    }
}
