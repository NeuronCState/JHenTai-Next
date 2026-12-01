// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JHenTaiNativeUI",
    platforms: [
        .iOS(.v16),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "JHenTaiNativeUI",
            targets: ["JHenTaiNativeUI"]
        ),
    ],
    targets: [
        .target(
            name: "JHenTaiNativeUI",
            path: "Sources/JHenTaiNativeUI"
        ),
        .testTarget(
            name: "JHenTaiNativeUITests",
            dependencies: ["JHenTaiNativeUI"],
            path: "Tests/JHenTaiNativeUITests"
        ),
    ]
)
