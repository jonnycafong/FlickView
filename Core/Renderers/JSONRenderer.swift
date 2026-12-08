import SwiftUI

/// JSON 渲染：可折叠树形视图，键值着色，展开状态跨 Tab 切换保留
final class JSONRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .json, badge: "JSON", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        AnyView(JSONTreeView(file: file, caches: caches, onPagingTap: onPagingTap))
    }

    override func prepare(for file: URL) {
        _ = caches.texts.content(for: file)
    }
}

typealias JSONPair = (key: String, value: JSONValue)

enum JSONValue {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([JSONPair])

    var children: [JSONPair]? {
        switch self {
        case .array(let items):
            return items.enumerated().map { (key: "[\($0.offset)]", value: $0.element) }
        case .object(let pairs):
            return pairs
        default:
            return nil
        }
    }

    var summary: String {
        switch self {
        case .array(let items): return "[\(items.count)]"
        case .object(let pairs): return "{\(pairs.count)}"
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return Self.format(n)
        case .string(let s): return "\"\(s)\""
        }
    }

    static func format(_ n: Double) -> String {
        if n.truncatingRemainder(dividingBy: 1) == 0, abs(n) < 1e15 {
            return String(Int64(n))
        }
        return String(n)
    }

    static func from(_ any: Any) -> JSONValue {
        switch any {
        case is NSNull:
            return .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            return .number(number.doubleValue)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(array.map(from))
        case let dict as [String: Any]:
            return .object(dict.map { (key: $0.key, value: from($0.value)) })
        default:
            return .string(String(describing: any))
        }
    }
}

final class JSONTreeState: ObservableObject {
    @Published var expanded: Set<String> = []
    var root: JSONValue?

    func toggle(_ path: String) {
        if expanded.contains(path) {
            expanded.remove(path)
        } else {
            expanded.insert(path)
        }
    }
}

struct JSONTreeView: View {
    let file: URL
    let caches: RenderCaches
    let onPagingTap: ((String) -> Void)?
    @ObservedObject var state: JSONTreeState

    init(file: URL, caches: RenderCaches, onPagingTap: ((String) -> Void)? = nil) {
        self.file = file
        self.caches = caches
        self.onPagingTap = onPagingTap
        self.state = caches.jsonState(for: file)
        if state.root == nil {
            state.root = Self.parse(caches.texts.content(for: file))
            if state.expanded.isEmpty, let root = state.root, root.children != nil {
                // 默认展开第一层
                state.expanded.insert("$")
            }
        }
    }

    static func parse(_ text: String) -> JSONValue? {
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        return JSONValue.from(any)
    }

    var body: some View {
        GeometryReader { geo in
            scrollView
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { }  // 吞双击，不算翻页
                .onTapGesture(count: 1) { point in
                    onPagingTap?(point.x < geo.size.width / 2 ? "left" : "right")
                }
        }
    }

    @ViewBuilder
    private var scrollView: some View {
        if state.root == nil {
            // 非法 JSON（例如 agent 还在写入的半截文件）：按文本显示，不崩溃
            VStack(spacing: 0) {
                Text("不是合法的 JSON，按文本显示")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.12))
                RawTextView(file: file, caches: caches)
            }
        } else {
            treeScrollView
        }
    }

    private var treeScrollView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let root = state.root {
                    node(value: root, key: nil, path: "$", depth: 0)
                } else {
                    Text("〈JSON 解析失败，按 Tab 查看源码〉")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func node(value: JSONValue, key: String?, path: String, depth: Int) -> some View {
        if let children = value.children {
            AnyView(collapsibleNode(value: value, children: children, key: key, path: path, depth: depth))
        } else {
            AnyView(leafNode(value: value, key: key, depth: depth))
        }
    }

    private func collapsibleNode(value: JSONValue, children: [JSONPair], key: String?, path: String, depth: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button {
                    state.toggle(path)
                } label: {
                    Image(systemName: state.expanded.contains(path) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.fvSecondary)
                        .frame(width: 14)
                }
                .buttonStyle(.plain)
                keyText(key)
                Text(value.summary)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.fvSecondary)
            }
            if state.expanded.contains(path) {
                ForEach(Array(children.enumerated()), id: \.offset) { _, pair in
                    node(
                        value: pair.value,
                        key: pair.key,
                        path: "\(path).\(pair.key)",
                        depth: depth + 1
                    )
                }
            }
        }
        .padding(.leading, CGFloat(depth == 0 ? 0 : 18))
    }

    private func leafNode(value: JSONValue, key: String?, depth: Int) -> some View {
        HStack(spacing: 6) {
            Color.clear
                .frame(width: 14)
            keyText(key)
            Text(value.summary)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(valueColor(value))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.leading, CGFloat(depth == 0 ? 0 : 18))
    }

    private func keyText(_ key: String?) -> some View {
        Group {
            if let key {
                Text(key.hasPrefix("[") ? key : "\(key):")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(red: 0.49, green: 0.78, blue: 1.0))
            }
        }
    }

    private func valueColor(_ value: JSONValue) -> Color {
        switch value {
        case .string: return Color(red: 0.6, green: 0.85, blue: 0.51)
        case .number: return Color(red: 0.96, green: 0.71, blue: 0.42)
        case .bool: return Color(red: 0.82, green: 0.66, blue: 1.0)
        case .null: return .gray
        default: return .fvLabel
        }
    }
}
