// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DnevnikCore",
    products: [.library(name: "DnevnikCore", targets: ["DnevnikCore"])],
    targets: [
        .target(name: "DnevnikCore", path: "Sources/Core", exclude: ["WidgetSnapshot.swift"]),
        .testTarget(name: "CoreTests", dependencies: ["DnevnikCore"], path: "Tests")
    ]
)
