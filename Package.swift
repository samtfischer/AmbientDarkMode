// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "StudioLightMode",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "StudioLightMode", targets: ["StudioLightMode"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        .executableTarget(
            name: "StudioLightMode",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
    ]
)
