// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AIQuotaHover",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AIQuotaHover", targets: ["AIQuotaHover"])
    ],
    dependencies: [
        .package(url: "https://github.com/nalexn/ViewInspector.git", exact: "0.10.5")
    ],
    targets: [
        .target(
            name: "QuotaAdapters",
            path: "Sources/CodexBarLocalBridge"
        ),
        .executableTarget(
            name: "AIQuotaHover",
            dependencies: ["QuotaAdapters"],
            path: "Sources/AIQuotaHover"
        ),
        .testTarget(name: "AIQuotaHoverTests", dependencies: ["AIQuotaHover", "QuotaAdapters", .product(name: "ViewInspector", package: "ViewInspector")])
    ]
)
