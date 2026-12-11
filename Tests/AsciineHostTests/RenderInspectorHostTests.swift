import AppKit
import IOSurface
import Testing

@testable import AsciineEngine

extension NativeHostTests {
    @Test func inspectorPublishesWithTheFrameAndPreservesSessionSelection() throws {
        let original = Settings.environment
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            _ = try? Settings.configure(original)
            try? FileManager.default.removeItem(at: directory)
        }
        let file = directory.appendingPathComponent("settings.plist")
        try Settings.configure(.custom(file))
        try #require(AsciineView.configureHostLifecycle(.standalone))
        Settings.apply(["scene": "spheres", "backend": "cpu", "technique": "rasterization", "frameLimit": 30])
        let rect = NSRect(x: 0, y: 0, width: 344, height: 201)
        let view = try #require(AsciineView(frame: rect, isPreview: false))
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { view.stopAnimation(); window.close() }
        view.startAnimation()
        view.applyDevelopmentPlayback(["paused": true])

        func state() throws -> NSDictionary { try #require(view.renderInspectionDiagnostics()) }
        func reason(for id: String) throws -> String? {
            let views = try #require(try state()["views"] as? [[String: String]])
            return try #require(views.first { $0["id"] == id })["reason"]
        }
        func surfaceID() throws -> IOSurfaceID {
            let surface = try #require(view.subviews.first?.layer?.contents as? IOSurface)
            return IOSurfaceGetID(unsafeBitCast(surface, to: IOSurfaceRef.self))
        }
        func draw(_ title: String) throws {
            let before = view.framesDrawn
            view.animateOneFrame()
            try #require(view.framesDrawn == before + 1)
            let frame = try state()
            #expect(frame["effectiveTitle"] as? String == title)
            #expect(frame["pending"] as? Bool == false)
            #expect(frame["capabilitiesReady"] as? Bool == true)
        }

        #expect(try state()["requested"] as? String == "ascii")
        try draw("ASCII")
        let before = view.framesDrawn
        let stored = try Data(contentsOf: file)
        view.applyRenderInspection(["view": "forwardDepth", "depthLimit": 42])
        #expect(view.framesDrawn == before)
        #expect(try state()["effectiveTitle"] as? String == "ASCII")
        #expect(try state()["pending"] as? Bool == true)
        #expect(try state()["capabilitiesReady"] as? Bool == true)
        try draw("ASCII")
        #expect((try state()["failure"] as? String)?.contains("requires a Metal") == true)
        #expect((try reason(for: "forwardDepth"))?.contains("requires a Metal") == true)
        let asciiSurface = try surfaceID()
        let cpuFrames = view.framesDrawn

        view.applyDevelopmentPlayback(["paused": true, "renderTechnique": "raster"])
        #expect(view.framesDrawn == cpuFrames)
        #expect(try state()["requested"] as? String == "forwardDepth")
        #expect(try state()["effectiveTitle"] as? String == "ASCII")
        #expect(try state()["pending"] as? Bool == true)
        #expect(try state()["capabilitiesReady"] as? Bool == false)
        #expect(try state()["failure"] as? String == "")
        #expect(try reason(for: "forwardDepth") == nil)
        #expect(try surfaceID() == asciiSurface)
        try draw("Forward Depth")
        #expect(try reason(for: "forwardDepth") == nil)
        #expect(try surfaceID() != asciiSurface)
        #expect((try state()["explanation"] as? String)?.contains("42") == true)

        let depthSurface = try surfaceID()
        let depthLegend = try #require(try state()["explanation"] as? String)
        let metalFrames = view.framesDrawn
        let originalSize = view.frame.size
        view.setFrameSize(NSSize(width: 4, height: 4))
        view.applyRenderInspection(["depthLimit": 60])
        #expect(try state()["pending"] as? Bool == true)
        #expect(try state()["explanation"] as? String == depthLegend)
        view.animateOneFrame()
        #expect(view.framesDrawn == metalFrames)
        #expect(try state()["effectiveTitle"] as? String == "Forward Depth")
        #expect(try state()["pending"] as? Bool == false)
        #expect(try state()["capabilitiesReady"] as? Bool == false)
        #expect(try state()["failure"] as? String == "The viewport is too small to render.")
        #expect(try state()["depthLimit"] as? Float == 60)
        #expect(try state()["explanation"] as? String == depthLegend)
        #expect(try surfaceID() == depthSurface)
        view.setFrameSize(originalSize)
        #expect(try state()["pending"] as? Bool == true)
        #expect(try state()["failure"] as? String == "")
        try draw("Forward Depth")
        #expect((try state()["explanation"] as? String)?.contains("60") == true)

        view.applyDevelopmentPlayback(["paused": true, "renderTechnique": "path-tracing"])
        try draw("Forward Depth")
        let tracer = try #require(view.renderer?.pathTracer)
        view.applyRenderInspection(["view": "preSpatialRadiance", "exposureEV": -1.5])
        try draw("Pre-spatial Surface Radiance")
        #expect(view.renderer?.pathTracer === tracer)
        #expect(try state()["exposureEV"] as? Float == -1.5)

        view.applyDevelopmentPlayback(["paused": true, "renderTechnique": "path-tracing", "pathTracingSamples": 8])
        #expect(try state()["pending"] as? Bool == true)
        #expect(try state()["capabilitiesReady"] as? Bool == false)
        try draw("Pre-spatial Surface Radiance")
        #expect(view.renderer?.pathTracer !== tracer)
        #expect((try state()["explanation"] as? String)?.contains("8 spp · Temporal accumulation off") == true)
        window.setContentSize(NSSize(width: 367, height: 245))
        try draw("Pre-spatial Surface Radiance")
        view.restartSimulation()
        #expect(try state()["pending"] as? Bool == true)
        try draw("Pre-spatial Surface Radiance")
        #expect(try Data(contentsOf: file) == stored)

        Settings.apply(["scene": "aquarium", "timeOfDay": "12:00", "cellScale": 0.75])
        view.reloadOptions()
        try draw("Pre-spatial Surface Radiance")
        view.applyDevelopmentPlayback(["paused": true, "renderTechnique": "raster"])
        try draw("ASCII")
        #expect(try state()["requested"] as? String == "preSpatialRadiance")
        view.applyDevelopmentPlayback(["paused": false, "renderTechnique": "path-tracing"])
        try draw("Pre-spatial Surface Radiance")
        view.applyRenderInspection(["view": "ascii"])
        try draw("ASCII")
        #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
    }

    @Test func inspectorControlsAreExcludedFromPreviewsAndVirtualLayout() throws {
        try #require(AsciineView.configureHostLifecycle(.standalone))
        let rect = NSRect(x: 0, y: 0, width: 300, height: 200)
        let preview = try #require(AsciineView(frame: rect, isPreview: true))
        let options = try #require(AsciineView(optionsPreviewFrame: rect))
        let virtual = try #require(AsciineView(frame: rect, isPreview: false))
        virtual.configureVirtualLayout("Tests/layouts/laptop.json", displayID: "test")
        for view in [preview, options, virtual] {
            view.applyRenderInspection(["view": "packedRGB"])
            #expect(view.renderInspectionDiagnostics() == nil)
        }
    }
}
