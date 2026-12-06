// swift-tools-version: 6.0
import Foundation
import PackageDescription

let sourceRoot = "Sources/Asciine"
let rendererOnly = [
    "Shaders", "CPUGrid.swift", "CellBuffer.swift", "DisplayLayout.swift", "GPURenderer.swift", "GPUStageTimings.swift",
    "IndexedBuffers.swift", "RenderHUD.swift", "Renderer.swift", "SceneFactory.swift", "SceneRendering.swift",
    "ShaderLibrary.swift", "SharedWorld.swift",
].map { "Rendering/\($0)" }
let otherScenes = ["ASCII", "Reef", "Spheres"]
let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let localOutput = ["build", "promo"].filter {
    FileManager.default.fileExists(atPath: checkout.appendingPathComponent($0).path)
}

let package = Package(
    name: "AsciineTests",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "AsciineCore",
            path: sourceRoot,
            exclude: otherScenes + rendererOnly + [
                "Host", "Rendering/RenderBackend.swift",
                "OceanDrive/Geometry", "OceanDrive/OceanDriveScene.swift",
                "OceanDrive/Rendering/Shaders", "OceanDrive/Rendering/LampReflections.swift",
                "OceanDrive/Rendering/OceanDriveCPU.swift", "OceanDrive/Rendering/OceanDriveGPU.swift",
                "OceanDrive/Rendering/OceanDriveLens.swift", "OceanDrive/Rendering/OceanDriveSurface.swift",
                "OceanDrive/Rendering/PalmPose.swift", "OceanDrive/Rendering/RainDrawing.swift",
                "OceanDrive/Rendering/VehiclePose.swift",
                "OceanDrive/World/OceanDriveClock.swift", "OceanDrive/World/OceanDriveEnvironment.swift",
            ],
            sources: [
                "OceanDrive/Rendering/RainGeneration.swift", "OceanDrive/World/OceanDriveTraffic.swift",
                "OceanDrive/World/OceanDriveWeather.swift", "OceanDrive/World/StreetCar.swift",
                "OceanDrive/World/TrafficSettings.swift", "Rendering/Core.swift",
            ]),
        .executableTarget(
            name: "AsciineBenchmark",
            path: ".",
            exclude: localOutput
                + (otherScenes + rendererOnly + [
                    "OceanDrive", "Host/AsciineView.swift", "Host/HUDOverlay.swift", "Host/ScreenLayout.swift",
                    "Host/Settings.swift", "Rendering/Core.swift",
                ]).map { "\(sourceRoot)/\($0)" } + [
                    "AGENTS.md", "Archive", "LICENSE", "Makefile", "README.md", "Resources", "Tests", "docs",
                    "lefthook.yml", "Tools/asciine", "Tools/config", "Tools/dmg", "Tools/host", "Tools/lifecycle-check",
                    "Tools/render",
                ],
            sources: [
                "Tools/benchmark", "Tools/cli", "Sources/Asciine/Host/BenchmarkReef.swift",
                "Sources/Asciine/Host/FrameLimit.swift", "Sources/Asciine/Rendering/RenderBackend.swift",
            ],
            swiftSettings: [.define("ASCIINE_ENERGY_BENCHMARK")]),
        .testTarget(name: "AsciineCoreTests", dependencies: ["AsciineCore"]),
        .testTarget(name: "AsciineBenchmarkTests", dependencies: ["AsciineBenchmark"]),
        .testTarget(name: "AsciineCLITests"),
    ],
    swiftLanguageModes: [.v5])
