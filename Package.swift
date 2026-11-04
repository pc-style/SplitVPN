// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SplitVPN",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SplitVPN", path: "Sources/SplitVPN")
    ]
)
