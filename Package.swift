// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Cliche",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Cliche",
            path: "Sources/Cliche",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "ClicheTests",
            dependencies: ["Cliche"],
            path: "Tests/ClicheTests"
        )
    ]
)
