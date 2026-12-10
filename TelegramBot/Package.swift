// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ConfluenceTelegramBot",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "ConfluenceTelegramBot",
            targets: ["ConfluenceTelegramBot"]
        ),
        .library(
            name: "ConfluenceTelegramBotCore",
            targets: ["ConfluenceTelegramBotCore"]
        )
    ],
    dependencies: [
        .package(path: "../Packages/SignalEngine")
    ],
    targets: [
        .target(
            name: "ConfluenceTelegramBotCore",
            dependencies: [
                .product(name: "SignalEngine", package: "SignalEngine")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "ConfluenceTelegramBot",
            dependencies: [
                "ConfluenceTelegramBotCore",
                .product(name: "SignalEngine", package: "SignalEngine")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "ConfluenceTelegramBotTests",
            dependencies: [
                "ConfluenceTelegramBotCore",
                .product(name: "SignalEngine", package: "SignalEngine")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
