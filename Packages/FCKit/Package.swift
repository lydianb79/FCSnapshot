// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FCKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FCKit", targets: ["FCKit"]),
        .executable(name: "matrix-doc", targets: ["matrix-doc"]),
    ],
    targets: [
        .target(
            name: "FCKit",
            resources: [.process("Resources")],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreServices"), .linkedFramework("IOUSBHost")]
        ),
        .executableTarget(name: "matrix-doc", dependencies: ["FCKit"]),
        .testTarget(name: "FCKitTests", dependencies: ["FCKit"]),
    ]
)
