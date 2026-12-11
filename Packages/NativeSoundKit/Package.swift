// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "NativeSoundKit", platforms: [.iOS(.v17)], products: [.library(name: "NativeSoundKit", targets: ["NativeSoundKit"])], targets: [.target(name: "NativeSoundKit", resources: [.process("Resources")])])
