// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Frame",
    platforms: [.iOS("27.0")],
    products: [.library(name: "Frame", targets: ["Frame"])],
    targets: [
        .target(name: "FrameCore"),
        .target(name: "Frame", dependencies: ["FrameCore"]),
        .testTarget(name: "FrameCoreTests", dependencies: ["FrameCore"])
    ],
    swiftLanguageModes: [.v5]
)
