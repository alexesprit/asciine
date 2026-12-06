// swift-tools-version: 6.0
import Foundation
import PackageDescription

let sourceRoot = "Sources/Asciine"
let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let localOutput = ["build", "promo"].filter {
    FileManager.default.fileExists(atPath: checkout.appendingPathComponent($0).path)
}

let package = Package(
    name: "AsciineTests",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AsciineEngine", targets: ["AsciineEngine"])],
    targets: [
        .target(
            name: "AsciineEngine",
            path: sourceRoot,
            exclude: [
                "ASCII/ASCII.metal", "Rendering/Shaders", "Host/BenchmarkReef.swift",
                "Reef/Rendering/Shaders/Reef.h", "Reef/Rendering/Shaders/ReefGeometry.metal",
                "Reef/Rendering/Shaders/ReefRaster.metal", "Reef/Rendering/Shaders/ReefResolve.metal",
                "Spheres/Rendering/Shaders/Spheres.metal",
                "OceanDrive/Rendering/Shaders/OceanDrive.metal", "OceanDrive/Rendering/Shaders/OceanDriveConstants.h",
            ]),
        .executableTarget(
            name: "AsciineBenchmark",
            dependencies: ["AsciineEngine"],
            path: ".",
            exclude: localOutput
                + [
                    "ASCII", "Reef", "Spheres", "OceanDrive", "Rendering", "Host/AsciineView.swift",
                    "Host/FrameLimit.swift", "Host/HUDOverlay.swift", "Host/ScreenLayout.swift", "Host/Settings.swift",
                ].map { "\(sourceRoot)/\($0)" } + [
                    "AGENTS.md", "Archive", "LICENSE", "Makefile", "README.md", "Resources", "Tests", "docs",
                    "lefthook.yml", "Tools/asciine", "Tools/config", "Tools/dmg", "Tools/host", "Tools/lifecycle-check",
                    "Tools/render",
                ],
            sources: [
                "Tools/benchmark", "Tools/cli", "Sources/Asciine/Host/BenchmarkReef.swift",
            ],
            swiftSettings: [.define("ASCIINE_ENERGY_BENCHMARK")]),
        .systemLibrary(name: "AsciineShaderConstants", path: "Tests/AsciineShaderConstants"),
        .testTarget(name: "AsciineEngineTests", dependencies: ["AsciineEngine", "AsciineShaderConstants"]),
        .testTarget(name: "AsciineBenchmarkTests", dependencies: ["AsciineBenchmark", "AsciineEngine"]),
        .testTarget(name: "AsciineCLITests"),
        .testTarget(name: "AsciineMetalTests", dependencies: ["AsciineEngine"]),
        .testTarget(name: "AsciineHostTests", dependencies: ["AsciineEngine"]),
    ],
    swiftLanguageModes: [.v5])
