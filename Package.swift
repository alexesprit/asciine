// swift-tools-version: 6.0
import PackageDescription

let sourceRoot = "Sources/Asciine"
let package = Package(
    name: "AsciineTests",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AsciineEngine", targets: ["AsciineEngine"])],
    targets: [
        .target(
            name: "AsciineEngine",
            path: sourceRoot,
            exclude: [
                "ASCII/ASCII.metal", "Rendering/Shaders",
                "Reef/Rendering/Shaders/Reef.h", "Reef/Rendering/Shaders/ReefGeometry.metal",
                "Reef/Rendering/Shaders/ReefRaster.metal", "Reef/Rendering/Shaders/ReefResolve.metal",
                "Spheres/Rendering/Shaders/Spheres.metal",
                "OceanDrive/Rendering/Shaders/OceanDrive.metal", "OceanDrive/Rendering/Shaders/OceanDriveConstants.h",
            ]),
        .executableTarget(
            name: "AsciineBenchmark",
            dependencies: ["AsciineEngine"],
            path: "Tools",
            exclude: ["asciine", "config", "dmg", "host", "lifecycle-check", "render", "testing"],
            sources: ["benchmark", "cli"]),
        .systemLibrary(name: "AsciineShaderConstants", path: "Tests/AsciineShaderConstants"),
        .testTarget(name: "AsciineEngineTests", dependencies: ["AsciineEngine", "AsciineShaderConstants"]),
        .testTarget(name: "AsciineBenchmarkTests", dependencies: ["AsciineBenchmark", "AsciineEngine"]),
        .testTarget(name: "AsciineCLITests"),
        .testTarget(name: "AsciineMetalTests", dependencies: ["AsciineEngine"]),
        .testTarget(name: "AsciineHostTests", dependencies: ["AsciineEngine"]),
    ],
    swiftLanguageModes: [.v5])
