// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "SumiMac",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "SumiMac", targets: ["SumiMac"]),
        .library(name: "SumiMacCore", targets: ["SumiMacCore"]),
    ],
    targets: [
        .target(name: "SumiMacCore"),
        .executableTarget(name: "SumiMac", dependencies: ["SumiMacCore"]),
        .testTarget(name: "SumiMacCoreTests", dependencies: ["SumiMacCore"]),
    ]
)
