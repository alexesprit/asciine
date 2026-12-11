// swift-tools-version: 6.0
import Foundation
import PackageDescription

let buildMode = ProcessInfo.processInfo.environment["ASCIINE_SWIFTPM_MODE"]
let instrumentedSaver = buildMode == "energy"
let toolsMode = buildMode == "tools" || buildMode == "render"

let oceanSources = "OceanDrive/Assets/Sources"
let oceanRuntime = "OceanDrive/Assets/Runtime"

let engineTarget: Target = .target(
    name: "AsciineEngine",
    path: "Sources/Asciine",
    exclude: [
        "ASCII/ASCII.metal", "Rendering/Shaders", "Rendering/PathTracing/Shaders",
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

let cliSupportTarget: Target = .target(
    name: "AsciineCLI",
    dependencies: ["AsciineEngine"],
    path: "Tools/cli")

let diagnosticsTarget: Target = .target(
    name: "AsciineDiagnostics",
    path: "Tools/diagnostics")

let renderToolSupportTarget: Target = .target(
    name: "AsciineRenderToolSupport",
    dependencies: ["AsciineEngine"],
    path: "Tests/AsciineMetalTests/RenderToolSupport")

let devHostUITarget: Target = .target(
    name: "AsciineHostUI",
    dependencies: ["AsciineEngine"],
    path: "Tools/host",
    exclude: ["main.swift", "FPSTrial.swift"])

let benchmarkTarget: Target = .executableTarget(
    name: "AsciineBenchmark",
    dependencies: ["AsciineEngine", "AsciineCLI"],
    path: "Tools/benchmark",
    swiftSettings: instrumentedSaver ? [.define("ASCIINE_ENERGY_BENCHMARK")] : [])

let toolExcludes = [
    "asciine", "benchmark", "blender", "cli", "config", "diagnostics", "dmg", "host",
    "lifecycle-check", "make", "performance", "testing", "raytrace/benchmark.sh",
]

let toolTargets: [Target] = [
    cliSupportTarget,
    diagnosticsTarget,
    renderToolSupportTarget,
    devHostUITarget,
    .executableTarget(
        name: "AsciineRender",
        dependencies: ["AsciineEngine", "AsciineDiagnostics", "AsciineRenderToolSupport"],
        path: "Tools",
        exclude: toolExcludes,
        sources: ["render", "raytrace"]),
    .executableTarget(
        name: "AsciineConfig",
        dependencies: ["AsciineEngine", "AsciineCLI"],
        path: "Tools/config"),
    .executableTarget(
        name: "AsciineLifecycleCheck",
        dependencies: ["AsciineEngine", "AsciineHostUI"],
        path: "Tools/lifecycle-check"),
    .executableTarget(
        name: "AsciineDMG",
        path: "Tools/dmg",
        exclude: ["layout.applescript"]),
]

let testTargets: [Target] = [
    cliSupportTarget,
    diagnosticsTarget,
    renderToolSupportTarget,
    benchmarkTarget,
    .systemLibrary(name: "AsciineShaderConstants", path: "Tests/AsciineShaderConstants"),
    .testTarget(
        name: "AsciineEngineTests", dependencies: ["AsciineEngine", "AsciineShaderConstants"]),
    .testTarget(
        name: "AsciineBenchmarkTests", dependencies: ["AsciineBenchmark", "AsciineCLI", "AsciineEngine"]),
    .testTarget(name: "AsciineCLITests", dependencies: ["AsciineDiagnostics"]),
    .testTarget(
        name: "AsciineMetalTests",
        dependencies: ["AsciineEngine", "AsciineRenderToolSupport"],
        path: "Tests/AsciineMetalTests",
        exclude: ["RenderToolSupport", "Rendering/GGXProbe.metal"],
        sources: ["Rendering"]),
    .testTarget(name: "AsciineHostTests", dependencies: ["AsciineEngine"]),
]

var products: [Product] = [
    .library(name: "AsciineEngine", type: buildMode == nil ? nil : .static, targets: ["AsciineEngine"])
]
if toolsMode {
    products += [
        .executable(name: "asciine-render", targets: ["AsciineRender"]),
        .executable(name: "asciine-config", targets: ["AsciineConfig"]),
        .executable(name: "asciine-lifecycle-check", targets: ["AsciineLifecycleCheck"]),
        .executable(name: "dmg-background", targets: ["AsciineDMG"]),
    ]
}
if instrumentedSaver {
    products += [.executable(name: "asciine-benchmark", targets: ["AsciineBenchmark"])]
}

var targets: [Target] = [engineTarget]
if buildMode == nil {
    targets += testTargets
} else if toolsMode {
    targets += toolTargets
} else if instrumentedSaver {
    targets += [cliSupportTarget, benchmarkTarget]
}

let package = Package(
    name: "AsciineTests",
    platforms: [.macOS(buildMode == nil ? .v14 : .v13)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5])
