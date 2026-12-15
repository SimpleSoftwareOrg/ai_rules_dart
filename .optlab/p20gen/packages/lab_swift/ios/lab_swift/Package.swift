// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "lab_swift",
    platforms: [.iOS("13.0")],
    products: [.library(name: "lab-swift", targets: ["lab_swift"])],
    dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
    targets: [
        .target(
            name: "lab_swift",
            dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")]
        )
    ]
)
