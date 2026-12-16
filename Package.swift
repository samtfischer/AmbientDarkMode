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
    targets: [
        .executableTarget(
            name: "StudioLightMode",
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
            ]
        ),
    ]
)
