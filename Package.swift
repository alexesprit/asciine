// swift-tools-version: 6.0
import Foundation
import PackageDescription

let buildMode = ProcessInfo.processInfo.environment["ASCIINE_SWIFTPM_MODE"]
let instrumentedSaver = buildMode == "energy"
let renderTool = buildMode == "render"

let testTargets: [Target] = [
    .executableTarget(
        name: "AsciineBenchmark",
        dependencies: ["AsciineEngine"],
        path: "Tools",
        exclude: ["asciine", "blender", "config", "dmg", "host", "lifecycle-check", "raytrace", "render", "testing"],
        sources: ["benchmark", "cli"]),
    .systemLibrary(name: "AsciineShaderConstants", path: "Tests/AsciineShaderConstants"),
    .testTarget(
        name: "AsciineEngineTests", dependencies: ["AsciineEngine", "AsciineShaderConstants"]),
    .testTarget(name: "AsciineBenchmarkTests", dependencies: ["AsciineBenchmark", "AsciineEngine"]),
    .testTarget(name: "AsciineCLITests"),
    .testTarget(name: "AsciineMetalTests", dependencies: ["AsciineEngine"]),
    .testTarget(name: "AsciineHostTests", dependencies: ["AsciineEngine"]),
]

// The render CLI and the Metal suite compile the same offscreen diagnostics in separate build modes.
let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let oceanSources = "OceanDrive/Assets/Sources"
let oceanRuntime = "OceanDrive/Assets/Runtime"
let renderExcludes = [
    "AGENTS.md", "Archive", "LICENSE", "Makefile", "README.md", "Resources", "Sources", "build",
    "docs",
    "lefthook.yml", "promo", "Tests/AsciineBenchmarkTests", "Tests/AsciineCLITests",
    "Tests/AsciineEngineTests",
    "Tests/AsciineHostTests", "Tests/AsciineMetalTests/Rendering", "Tests/AsciineShaderConstants",
    "Tests/cli",
    "Tests/layouts", "Tests/visual", "Tools/asciine", "Tools/benchmark", "Tools/blender", "Tools/cli", "Tools/config",
    "Tools/dmg",
    "Tools/host", "Tools/lifecycle-check", "Tools/testing",
    "Tools/raytrace/benchmark.sh", "Tools/raytrace/denoise_metrics.py",
].filter { FileManager.default.fileExists(atPath: checkout.appendingPathComponent($0).path) }

let package = Package(
    name: "AsciineTests",
    platforms: [.macOS(buildMode == nil ? .v14 : .v13)],
    products: [
        .library(
            name: "AsciineEngine", type: buildMode == nil ? nil : .static, targets: ["AsciineEngine"])
    ]
        + (renderTool ? [.executable(name: "asciine-render", targets: ["AsciineRender"])] : []),
    targets: [
        .target(
            name: "AsciineEngine",
            path: "Sources/Asciine",
            exclude: [
                "ASCII/ASCII.metal", "Rendering/Shaders",
                "Reef/Rendering/Shaders/Reef.h", "Reef/Rendering/Shaders/ReefGeometry.metal",
                "Reef/Rendering/Shaders/ReefRaster.metal", "Reef/Rendering/Shaders/ReefResolve.metal",
                "Spheres/Rendering/Shaders/Spheres.metal",
                "OceanDrive/Rendering/Shaders/OceanDrive.metal",
                "OceanDrive/Rendering/Shaders/OceanDriveConstants.h",
                "OceanDrive/Rendering/TraceShaders",
            ] + [oceanSources] + (buildMode == nil ? [] : [oceanRuntime]),
            resources: buildMode == nil ? [.copy(oceanRuntime)] : [],
            swiftSettings: (buildMode == nil ? [.define("ASCIINE_SWIFTPM_RESOURCES")] : [])
                + (instrumentedSaver ? [.define("ASCIINE_ENERGY_BENCHMARK")] : []))
    ] + (buildMode == nil ? testTargets : [])
        + (renderTool
            ? [
                .executableTarget(
                    name: "AsciineRender",
                    dependencies: ["AsciineEngine"],
                    path: ".",
                    exclude: renderExcludes,
                    sources: ["Tools/render", "Tools/raytrace", "Tests/AsciineMetalTests/RenderToolSupport"])
            ] : []),
    swiftLanguageModes: [.v5])
