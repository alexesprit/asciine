import Metal
import simd

struct ReefTraceOptions {
    var showsTransportBackdrop = true
    var absorption: V3?
    var exposure: Float?
    var scattering: Float?
    var keySide: Float?
    var fill: Float = 1
    var pigments: ReefTracePigments?
}

extension ReefScene: PathTracingScene {
    var pathTracing: PathTracingScene? { self }

    func makeTraceInput(device: MTLDevice) throws -> TraceScene {
        try makeTraceInput(device: device, pass: .transport)
    }

    func makeTraceInput(
        device: MTLDevice, pass: PathTracingSettings.Pass, options: ReefTraceOptions = ReefTraceOptions()
    ) throws -> TraceScene {
        let sunlit = pass == .transport
        let waterOptics = !sunlit || diagnostics.waterOptics
        let library = try ShaderLibrary.load(program.libraryName, device: device)
        var materials: [TraceMaterial] = []
        func material(_ value: TraceMaterial) -> UInt32 {
            defer { materials.append(value) }
            return UInt32(materials.count)
        }

        let motion = try ReefTraceDeformation(
            world: world, device: device, library: library, sunlit: sunlit, material: material)
        let sand = makeTraceSand(material: material)
        let lower = ReefTraceClam.shell(upper: false, material: material)
        let upper = ReefTraceClam.shell(upper: true, material: material)
        let mantle = ReefTraceClam.mantle(material: material)
        let snow = material(TraceMaterial(pigment: rgb(107, 162, 237) * 0.62, glyph: .fixed(ch("."))))
        let bubble = material(
            TraceMaterial(pigment: V3(repeating: 1), reflection: .dielectric(1), glyph: .fixed(ch("o"))))
        let particle = Self.traceParticle()
        let sphere = SphereMesh.sphere
        let bubbleMesh = TraceMesh(
            vertices: sphere.vertices.map { TraceVertex(position: $0.position, normal: $0.normal) },
            indices: sphere.indices, faces: Array(repeating: TraceFace(), count: sphere.indices.count / 3))
        let initialSnowCount = min(world.snow.count, 96)
        let shellFill = world.clam.hinge + V3(-0.15, 0.20, 1.45)

        let backdrop = TraceOverlay(
            pipeline: try library.computePipeline("reef_trace_backdrop"),
            active: { !sunlit || (waterOptics && options.showsTransportBackdrop && self.diagnostics.scattering != 0) },
            bind: { encoder in
                var time = SIMD2(self.cam.cy, self.world.time)
                var light = self.world.palette.light * self.environment.rasterGain
                encoder.setBytes(&time, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
                encoder.setBytes(&light, length: MemoryLayout<V3>.stride, index: 1)
            }, compositesOverVolume: false)
        var revision = environmentRevision
        let base = world.anemone.base
        let baseMaterial = material(TraceMaterial(pigment: world.palette.anemone * 0.67))
        let rockMaterial = material(TraceMaterial(pigment: world.palette.crevice * 0.50))
        let rocks = world.anemone.crevice
        let rockTag = UInt32(AnemoneCrevice.owner) << 8 | 2
        let baseMesh = TraceMesh(
            vertices: (base.vertices + rocks).map { TraceVertex(position: $0.position, normal: $0.normal) },
            indices: base.indices + rocks.indices.map { UInt32(base.vertices.count + $0) },
            faces: Array(repeating: TraceFace(tag: 0x6302, material: baseMaterial), count: base.indices.count / 3)
                + Array(repeating: TraceFace(tag: rockTag, material: rockMaterial), count: rocks.count / 3))
        let originalMeshes = [motion.mesh, sand, lower, upper, mantle, particle, bubbleMesh, baseMesh]
        var sandAlternates: [UInt32: UInt32] = [:]
        if sunlit {
            for slot in Set(sand.faces.map(\.material)).sorted() {
                var alternate = materials[Int(slot)]
                alternate.glyph = .ramp
                sandAlternates[slot] = material(alternate)
            }
        }
        func sandFaces(_ enabled: Bool) -> [TraceFace] {
            sand.faces.map { original in
                var face = original
                if enabled { face.material = sandAlternates[face.material] ?? face.material }
                return face
            }
        }
        var meshes = originalMeshes
        meshes[1] = TraceMesh(
            vertices: sand.vertices, indices: sand.indices, faces: sandFaces(sunlit && diagnostics.sandRamp))
        let baseMaterials = options.pigments?.apply(to: materials, meshes: originalMeshes) ?? materials
        func calibratedMaterials() -> [TraceMaterial] {
            let values = self.diagnostics
            let pigments = ReefTracePigments(
                anemone: values.anemone, anemoneBody: values.anemoneBody, anemoneTip: values.anemoneTip,
                sandScale: values.sand, sandWarmth: values.sandWarmth, fishChroma: values.fishChroma)
            var result = pigments.apply(to: baseMaterials, meshes: originalMeshes)
            for (original, alternate) in sandAlternates {
                var material = result[Int(original)]
                material.glyph = .ramp
                result[Int(alternate)] = material
            }
            return result
        }
        let exposure = options.exposure ?? diagnostics.exposure
        let scattering = options.scattering ?? diagnostics.scattering
        return TraceScene(
            meshes: meshes, materials: sunlit ? calibratedMaterials() : materials,
            instanceCapacity: 6 + initialSnowCount + 48, deformation: motion.deformation, overlay: backdrop,
            compositeStyle: {
                sunlit
                    ? ReefSunlit.style(
                        environment: self.environment, water: self.waterBackdrop, diagnostics: self.diagnostics)
                    : self.style
            },
            resolveExposure: sunlit ? 1.25 * exposure : 1,
            outputTransform: sunlit ? { .boundedPeak } : nil,
            needsHistoryReset: {
                let current = self.environmentRevision
                defer { revision = current }
                return current != revision
            },
            appearance: sunlit
                ? TraceAppearanceSource(
                    initialRevision: appearanceRevision,
                    updateSince: { previous in
                        guard previous != self.appearanceRevision else { return nil }
                        let faces = originalMeshes.enumerated().flatMap { index, mesh in
                            index == 1 ? sandFaces(self.diagnostics.sandRamp) : mesh.faces
                        }
                        return TraceAppearance(revision: self.appearanceRevision, faces: faces)
                    }) : nil,
            pigments: sunlit
                ? TracePigmentSource(
                    initialRevision: pigmentRevision,
                    updateSince: { previous in
                        guard previous != self.pigmentRevision else { return nil }
                        return TracePigments(
                            revision: self.pigmentRevision, pigments: calibratedMaterials().map(\.pigment))
                    }) : nil,
            medium: waterOptics
                ? TraceMedium(
                    absorption: options.absorption ?? ReefSunlit.absorption,
                    boundaryY: world.waterSurfaceY, distantLightDistance: 8,
                    refractiveIndex: 1.333, scattering: ReefSunlit.scattering * scattering)
                : nil,
            surfaceWaves: waterOptics ? { self.traceWaves() } : nil,
            instances: {
                self.traceInstances(snowCount: initialSnowCount, snowMaterial: snow, bubbleMaterial: bubble)
            },
            lighting: {
                let environment = self.environment
                let light =
                    sunlit
                    ? ReefSunlit.light(for: environment, diagnostics: self.diagnostics)
                    : (direction: environment.direction, low: .zero, high: .zero, key: environment.traceKey)
                let side = options.keySide ?? self.diagnostics.keySide
                return TraceLighting(
                    direction: side == 1 ? light.direction : norm(light.direction + V3(side - 1, 0, 0)),
                    skyLow: light.low, skyHigh: light.high, directional: light.key,
                    spotLights: [
                        // A low fill keeps the underside of the open shell legible.
                        TraceSpotLight(
                            positionAndRange: SIMD4(shellFill, 4),
                            directionAndOuterCos: SIMD4(norm(V3(0.12, -0.04, -1)), 0.80),
                            intensityAndInnerCos: SIMD4(
                                V3(0.72, 0.79, 0.94) * environment.fillGain * options.fill, 0.95))
                    ], toneCompression: sunlit ? 0.16 : 0.12)
            })
    }

    private func traceWaves() -> TraceSurfaceWaves {
        let t = world.time
        let amplitude = 0.85 * diagnostics.waves
        return TraceSurfaceWaves(
            first: SIMD4(4.8, 1.3, 0.019 * amplitude, (-2.2 * t).truncatingRemainder(dividingBy: TAU)),
            second: SIMD4(-2.1, 6.2, 0.012 * amplitude, (1.65 * t).truncatingRemainder(dividingBy: TAU)),
            third: SIMD4(2.0, -3.1, 0.010 * amplitude, (-0.9 * t).truncatingRemainder(dividingBy: TAU)))
    }

    private func traceInstances(snowCount: Int, snowMaterial: UInt32, bubbleMaterial: UInt32) -> [TraceInstance] {
        let clam = world.clam
        let upper = simd_float3x3(simd_quatf(angle: -ReefClamShape.upperAngle(clam), axis: V3(1, 0, 0)))
        let mantle = clam.hinge + V3(0, -0.07 * (1 - ReefClamShape.mantleReveal(clam)), 0)
        var instances = [
            TraceInstance(
                mesh: 0, tag: 0, materialBase: 0, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 0),
            TraceInstance(
                mesh: 1, tag: 0, materialBase: 0, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 1),
            TraceInstance(
                mesh: 2, tag: 0x402, materialBase: 0, translation: clam.hinge,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 2),
            TraceInstance(
                mesh: 3, tag: 0x502, materialBase: 0, translation: clam.hinge,
                linear: upper, normal: upper, id: 3),
            TraceInstance(
                mesh: 4, tag: 0x602, materialBase: 0, translation: mantle,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 4),
        ]
        instances.append(
            TraceInstance(
                mesh: 7, tag: 0, materialBase: 0, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 5))
        instances.reserveCapacity(6 + snowCount + min(world.bubbles.count, 48))

        func particle(_ position: V3, radius: Float, mesh: Int, material: UInt32, tag: UInt32, id: UInt64)
            -> TraceInstance
        {
            TraceInstance(
                mesh: mesh, tag: tag, materialBase: material, translation: position,
                linear: matrix_identity_float3x3 * radius, normal: matrix_identity_float3x3, id: id)
        }
        // Sample evenly across the simulation's particle array at very wide viewports.
        for i in 0..<snowCount {
            let index = i * world.snow.count / snowCount
            let flake = world.snow[index]
            let radius = 0.012 + 0.006 * sin(world.time * flake.sp + flake.ph)
            instances.append(
                particle(flake.p, radius: radius, mesh: 5, material: snowMaterial, tag: 0x702, id: UInt64(i) + 6))
        }
        for bubble in world.bubbles.lazy.filter({ $0.delay <= 0 }).prefix(48) {
            instances.append(
                particle(
                    bubble.p, radius: 0.011 + min(bubble.size, 1) * 0.022, mesh: 6, material: bubbleMaterial,
                    tag: 0x802, id: bubble.id + 6 + UInt64(snowCount)))
        }
        return instances
    }

    private func makeTraceSand(material: (TraceMaterial) -> UInt32) -> TraceMesh {
        var geometry = ReefTraceMesh()
        let palette = world.palette
        let sand = (0..<5).map { i in
            material(TraceMaterial(pigment: palette.sand * (0.13 + Float(i) * 0.035), glyph: .fixed(ch("."))))
        }
        let ground = UInt32(geometry.vertices.count)
        let across = 64, depth = 30
        for z in 0...depth {
            for x in 0...across {
                _ = geometry.add(V3(Float(x - 32) * 0.5, 0, Float(z - 22) * 0.5), V3(0, 1, 0))
            }
        }
        var rng = RNG(7)
        for z in 0..<depth {
            for x in 0..<across {
                let a = ground + UInt32(z * (across + 1) + x)
                let b = a + UInt32(across + 1)
                let slot = sand[rng.int(sand.count)]
                geometry.triangle(a, b, b + 1, slot, tag: 0x902)
                geometry.triangle(a, b + 1, a + 1, slot, tag: 0x902)
            }
        }
        return geometry.mesh
    }

    private static func traceParticle() -> TraceMesh {
        var mesh = ReefTraceMesh()
        for p in [V3(0, 1, 0), V3(0, -1, 0), V3(1, 0, 0), V3(0, 0, 1), V3(-1, 0, 0), V3(0, 0, -1)] {
            _ = mesh.add(p, p)
        }
        for i: UInt32 in 0..<4 {
            let a = i + 2, b = (i + 1) % 4 + 2
            mesh.triangle(0, b, a, 0)
            mesh.triangle(1, a, b, 0)
        }
        return mesh.mesh
    }
}
