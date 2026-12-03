// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RSCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "RSCore", targets: ["RSCore"]),
        .executable(name: "rscli", targets: ["rscli"]),
    ],
    targets: [
        .target(name: "RSCore"),
        .executableTarget(name: "rscli", dependencies: ["RSCore"]),
    ]
)
