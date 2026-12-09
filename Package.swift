// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GitBoard",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "GitBoard", targets: ["GitBoard"])
    ],
    targets: [
        .executableTarget(
            name: "GitBoard",
            path: "Sources/GitBoard"
        )
    ]
)
