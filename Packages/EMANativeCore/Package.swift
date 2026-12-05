// swift-tools-version: 5.9
import PackageDescription

// Native EMA engine. No UIKit/SwiftUI/WebKit dependency, extension-safe.
// ONNX Runtime and the Rust normalizer are linked by the final product (Xcode targets link the
// xcframeworks; Linux CI passes -Xlinker flags), so this package carries no binary of its own.
let package = Package(
    name: "EMANativeCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "EMANativeCore", targets: ["EMANativeCore"]),
        .library(name: "EMATextPipeline", targets: ["EMATextPipeline"]),
    ],
    targets: [
        .target(name: "CEMACore", cSettings: [.headerSearchPath("third_party/onnxruntime")]),
        .target(name: "EMATextPipeline"),
        .target(name: "EMANativeCore", dependencies: ["CEMACore", "EMATextPipeline"]),
        .testTarget(name: "EMANativeCoreTests", dependencies: ["EMANativeCore", "EMATextPipeline"]),
    ]
)
