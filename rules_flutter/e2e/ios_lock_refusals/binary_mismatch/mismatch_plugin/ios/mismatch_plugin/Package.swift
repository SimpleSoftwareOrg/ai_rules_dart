// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "mismatch_plugin",
    products: [.library(name: "mismatch_plugin", targets: ["mismatch_plugin"])],
    targets: [
        .target(name: "mismatch_plugin", dependencies: ["BadBinary"]),
        .binaryTarget(name: "BadBinary", url: "file://SWIFTPM_BINARY_FIXTURE/bad_binary.zip", checksum: "0000000000000000000000000000000000000000000000000000000000000000"),
    ]
)
