// swift-tools-version:5.9
// 仅用于 `swift test`：把 Core/ 编成可测试模块跑单元测试。
// App 工程仍以文件系统同步组直接引用 Core/（不依赖本包，访问级别不变）。
import PackageDescription

let package = Package(
    name: "FlickViewCore",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FlickViewCore", path: "Core"),
        .testTarget(name: "FlickViewCoreTests", dependencies: ["FlickViewCore"], path: "CoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
