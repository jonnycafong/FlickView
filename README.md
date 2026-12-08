# FlickView for macOS

FlickView 是一个本地文件查看器，用键盘翻阅 AI 生成的文档和素材。这个仓库只包含 macOS 版。

## 能做什么

- 预览 Markdown、代码与文本、HTML、图片、PDF 和 JSON。
- 按目录浏览文件，使用方向键翻阅，用 Tab 切换渲染与源码视图。
- Markdown 渲染组件随项目提供。公式本地渲染；Mermaid 代码块在首个公开版本显示源码。
- Xcode 工程包含主应用和 Finder Quick Look 扩展。

## 从源码构建

运行目标为 macOS 14 或更新版本。打开 `FlickView.xcodeproj`，选择 `FlickView` scheme，在 Xcode 中构建。可用以下命令检查不签名的 Release 构建及核心单元测试：

```sh
xcodebuild -project FlickView.xcodeproj -scheme FlickView -configuration Release CODE_SIGNING_ALLOWED=NO build
swift test
```

`Scripts/build.sh` 为本地开发脚本，目标为 Apple Silicon；构建使用 App Sandbox，目录访问受 macOS 授权限制。

## 文件来源

打开文件前，请确认来源可信。HTML 仅提供静态预览，不执行页面脚本，也不加载外部网络资源。Markdown 清理 HTML 并限制加载远程内容；主动点击外链可能交给系统浏览器。WebKit 在 macOS 上需要网络进程权限才能渲染本地文件，预览加载限制由应用另行执行。

自有代码采用 [MIT](LICENSE)。第三方资源见 [第三方声明](THIRD_PARTY_NOTICES.md)。
