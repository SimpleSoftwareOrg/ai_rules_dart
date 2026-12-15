// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "lab_objc",
    platforms: [.iOS("13.0")],
    products: [.library(name: "lab-objc", targets: ["lab_objc"])],
    dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
    targets: [
        .target(
            name: "lab_objc",
            dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")]
        )
    ]
)
