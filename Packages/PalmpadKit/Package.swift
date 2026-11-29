// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PalmpadKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PalmpadKit", targets: ["PalmpadKit"]),
    ],
    dependencies: [
        // Builds the self-signed X.509 certificates for mutual TLS (design doc 5.5).
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.0.0"),
        // DER serialization of those certificates.
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "PalmpadKit",
            dependencies: [
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ]
        ),
        .testTarget(
            name: "PalmpadKitTests",
            dependencies: ["PalmpadKit"],
            // Real recorded gestures, replayed through the scroll engine.
            resources: [.copy("Fixtures")]
        ),
    ]
)
