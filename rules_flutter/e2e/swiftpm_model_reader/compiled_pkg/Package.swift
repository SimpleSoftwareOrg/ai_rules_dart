// swift-tools-version:5.9
import PackageDescription

// One target per kind of resource that `.process` compiles. `e2e/swiftpm_model_reader` builds each one
// with rules_apple and compares its bundle with the list `xcodebuild` makes (`oracle/<Target>.txt`).
let package = Package(
    name: "Compiled",
    platforms: [.iOS(.v13)],
    products: [.library(name: "Compiled", targets: ["Catalog", "Story", "Xib", "DataModel", "Mapping", "Strings", "Metal", "MLModel"])],
    targets: [
        .target(name: "Catalog", resources: [.process("Assets.xcassets")]),
        .target(name: "Story", resources: [.process("Main.storyboard")]),
        .target(name: "Xib", resources: [.process("View.xib")]),
        .target(name: "DataModel", resources: [.process("Model.xcdatamodeld")]),
        .target(name: "Mapping", resources: [.process("Map.xcmappingmodel")]),
        .target(name: "Strings", resources: [.process("Localizable.xcstrings")], ),
        .target(name: "Metal", resources: [.process("Shader.metal")]),
        .target(name: "MLModel", resources: [.process("Tiny.mlmodel")]),
    ]
)
