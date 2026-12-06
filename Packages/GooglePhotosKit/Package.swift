// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GooglePhotosKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "GooglePhotosKit", targets: ["GooglePhotosKit"])
    ],
    targets: [
        .target(name: "GooglePhotosKit"),
        .testTarget(name: "GooglePhotosKitTests", dependencies: ["GooglePhotosKit"]),
    ]
)
