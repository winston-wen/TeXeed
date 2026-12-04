// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TeXeedMac",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "TeXeedMac")]
)
