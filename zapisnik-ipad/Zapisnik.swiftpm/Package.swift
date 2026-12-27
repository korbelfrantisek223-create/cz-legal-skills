// swift-tools-version: 5.9

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Zapisnik",
    defaultLocalization: "cs",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .iOSApplication(
            name: "Zapisnik",
            targets: ["AppModule"],
            bundleIdentifier: "cz.zapisnik.ipad",
            displayVersion: "2.1",
            bundleVersion: "3",
            appIcon: .placeholder(icon: .pencil),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [
                .pad
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "."
        )
    ]
)
