// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DaybookCore",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DaybookCore", path: ".", exclude: ["build", "daybook.xcodeproj", "CoreTests", "Resources", "UITests", "project.yml", "uicloud.sh", "uitest.sh"], sources: ["Core", "App"], swiftSettings: [.define("PACKAGE")]),
        .testTarget(name: "DaybookCoreTests", dependencies: ["DaybookCore"], path: "CoreTests"),
    ]
)
