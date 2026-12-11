// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AgentCore",
    platforms: [
        .iOS(.v17),
        .watchOS(.v10),
        .macOS(.v14),
    ],
    products: [
        .library(name: "AgentCore", targets: ["AgentCore"]),
    ],
    dependencies: [
        // Used only on non-Apple platforms (Android/Linux) where Apple CryptoKit is unavailable.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "AgentCore",
            dependencies: [
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux, .android])
                ),
            ]
        ),
        .testTarget(
            name: "AgentCoreTests",
            dependencies: [
                "AgentCore",
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux, .android])
                ),
            ]
        ),
    ]
)
