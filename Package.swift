// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HomeNetWatch",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "HomeNetWatch", targets: ["HomeNetWatch"])
    ],
    targets: [
        .executableTarget(
            name: "HomeNetWatch",
            path: "Sources/HomeNetWatch"
        )
    ]
)
