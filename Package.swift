// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "Threadleaf", platforms: [.macOS(.v14)], targets: [
    .executableTarget(name: "Threadleaf", resources: [.copy("Marked")]),
    .testTarget(name: "ThreadleafTests", dependencies: ["Threadleaf"])
])
