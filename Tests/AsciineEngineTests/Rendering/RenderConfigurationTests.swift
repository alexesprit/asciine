import Testing

@testable import AsciineEngine

struct RenderConfigurationTests {
    @Test func rasterizationKeepsTheSelectedBackend() {
        for backend in RenderBackend.allCases {
            let configuration = RenderConfiguration(backend: backend)
            let selection = configuration.resolve(sceneSupportsPathTracing: false, device: nil)
            #expect(selection.effective == configuration)
            #expect(selection.fallbackReason == nil)
        }
    }

    @Test func unsupportedPathTracingReportsTheReasonAndRetainsTheRequest() {
        let cpu = RenderConfiguration(technique: .pathTracing, backend: .cpu)
        let gpu = RenderConfiguration(technique: .pathTracing, backend: .gpu)
        let cpuSelection = cpu.resolve(sceneSupportsPathTracing: true, device: nil)
        #expect(cpuSelection.requested == cpu)
        #expect(cpuSelection.effective == RenderConfiguration(backend: .cpu))
        #expect(cpuSelection.fallbackReason == .backend)
        let sceneSelection = gpu.resolve(sceneSupportsPathTracing: false, device: nil)
        #expect(sceneSelection.requested == gpu)
        #expect(sceneSelection.effective == RenderConfiguration(backend: .gpu))
        #expect(sceneSelection.fallbackReason == .scene)
        #expect(gpu.resolve(sceneSupportsPathTracing: true, device: nil).fallbackReason == .device)
    }

    @Test func onlySpheresAndOceanDriveDeclarePathTracing() {
        #expect(SceneChoice.allCases.filter(\.supportsPathTracing) == [.spheres, .oceanDrive])
        for choice in SceneChoice.allCases {
            let view = choice.make(cols: 64, rows: 32, cellAspect: 2, seed: 7)
            #expect((view.pathTracing != nil) == choice.supportsPathTracing)
        }
    }
}
