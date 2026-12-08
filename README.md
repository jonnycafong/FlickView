# FlickView

FlickView 是一个本地文件查看器，用来翻阅 AI 生成的文档和素材。macOS 用键盘，iOS 用手势。文件留在原处。

## 能做什么

- 预览 Markdown、代码与文本、HTML、图片、PDF、JSON，以及视频和文档。
- macOS：按目录浏览，方向键翻阅，Tab 切换渲染与源码。工程里有主应用和 Finder Quick Look 扩展。
- iOS（iPhone / iPad，iOS 17+）：用「文件」授权文件夹，网格、瀑布流、通读和左右滑动翻阅。可以保留到 App 的 Kept、重命名，或把授权文件夹里的文件从列表隐藏（不删除原文件）。分享扩展把文件收进「导入」。Quick Look 用本应用的离线模板预览 Markdown 和 HTML。侧栏里的「示例」不需要先授权文件夹。

Markdown 渲染组件随项目提供。公式本地渲染；Mermaid 代码块在首个公开版本显示源码。

## 从源码构建

macOS 14 或更新版本：打开 `FlickView.xcodeproj`，选择 `FlickView`。

```sh
xcodebuild -project FlickView.xcodeproj -scheme FlickView -configuration Release CODE_SIGNING_ALLOWED=NO build
swift test
```

iOS 17 或更新版本：选择 `FlickView-iOS`。模拟器检查：

```sh
xcodebuild -project FlickView.xcodeproj -scheme FlickView-iOS -destination 'platform=iOS Simulator,name=iPhone 17' -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

`Scripts/build.sh` 为 macOS 本地开发脚本，目标为 Apple Silicon；构建使用 App Sandbox，目录访问受 macOS 授权限制。

## 这段代码是谁写的

2026 年 10 月的 macOS 切片由 Claude Code 完成，提交说明里保留了当时的署名。2026-12-08 整理 macOS 并公开这个仓库。同一天在 Grok Build 里补上 iOS 应用、分享扩展和 Quick Look，并更新本说明。这次没有改写更早的提交。

## 文件来源

打开文件前，请确认来源可信。HTML 仅提供静态预览，不执行页面脚本，也不加载外部网络资源。Markdown 清理 HTML 并限制加载远程内容；主动点击外链可能交给系统浏览器。WebKit 在 macOS 上需要网络进程权限才能渲染本地文件，预览加载限制由应用另行执行。

自有代码采用 [MIT](LICENSE)。第三方资源见 [第三方声明](THIRD_PARTY_NOTICES.md)。
