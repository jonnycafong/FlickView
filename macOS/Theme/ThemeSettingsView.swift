import SwiftUI

/// 设置窗口（⌘,）——本切片仅含主题一项
struct ThemeSettingsView: View {
    @EnvironmentObject var theme: ThemeManager

    var body: some View {
        Form {
            Picker("外观", selection: $theme.mode) {
                ForEach(ThemeManager.Mode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            Text("渲染内容（Markdown 公式、代码高亮、图表）会立即跟随切换。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 420)
    }
}