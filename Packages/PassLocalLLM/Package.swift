// swift-tools-version: 5.10
import PackageDescription

// Explicitly opt-in build. The official binary is pinned to the release and checksum
// published in upstream docs/xcframework.md. Never silently float to another ABI.
let package = Package(
    name: "PassLocalLLM",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PassLocalLLM", targets: ["PassLocalLLM"])],
    targets: [
        .binaryTarget(name: "llama", url: "https://github.com/ggml-org/llama.cpp/releases/download/b5046/llama-b5046-xcframework.zip", checksum: "c19be78b5f00d8d29a25da41042cb7afa094cbf6280a225abe614b03b20029ab"),
        .target(name: "PassLocalLLM", dependencies: ["llama"])
    ]
)
