# 阅读笔记

## 代码块高亮

```swift
protocol CardRenderer {
    var supportedExtensions: Set<String> { get }
    func makeView(for file: URL) -> AnyView
}
```

```python
def fib(n):
    return n if n < 2 else fib(n - 1) + fib(n - 2)
```

## 链接与图片占位

参考 [marked.js](https://marked.js.org) 与 [KaTeX](https://katex.org)。

- 中文与 English 混排测试
- **加粗**、*斜体*、~~删除线~~
