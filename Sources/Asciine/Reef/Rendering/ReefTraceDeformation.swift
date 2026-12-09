import Metal
import simd

/// The existing tracer refits one contiguous mesh. Reef puts all deforming
/// surfaces in it, with stable primitive ranges and world-space positions.
/// The pose closure and its writable buffer belong to a single tracer.
struct ReefTraceDeformation {
    let mesh: TraceMesh
    let deformation: TraceDeformation

    init(
        world: ReefWorld, device: MTLDevice, library: MTLLibrary, sunlit: Bool, material: (TraceMaterial) -> UInt32
    ) throws {
        let fish = ReefTraceFish(sunlit: sunlit, material: material)
        var tubes = ReefTraceMesh()
        var tubeRecipes: [SIMD4<Float>] = []
        var shapes: [SIMD4<Float>] = []
        func tube(
            start: SIMD4<Float>, end: SIMD4<Float>, rings: Int, sides: Int, tag: UInt32, materials: [UInt32]
        ) {
            tubeRecipes += tubes.tube(
                shape: shapes.count / 2, rings: rings, sides: sides, tag: tag, materials: materials)
            shapes += [start, end]
        }

        let palette = world.palette
        let armBands = (0..<8).map { i in
            material(TraceMaterial(pigment: lerp(palette.anemone * 0.67, palette.anemoneTip, pow(Float(i) / 7, 2.8))))
        }
        for i in world.anemone.arms.indices {
            let rings = Anemone.nodes + 1
            let bands = (0..<rings).map { armBands[min(7, $0 * 8 / Anemone.nodes)] }
            tube(
                start: SIMD4(Float(i * Anemone.nodes), 0, 0, 0), end: .zero, rings: rings, sides: Anemone.sides,
                tag: (UInt32(100 + i) << 8) | 2, materials: bands)
        }
        for (i, coral) in world.corals.enumerated() {
            let branch = material(TraceMaterial(pigment: coral.tint * 0.81))
            let tip = material(TraceMaterial(pigment: lerp(coral.tint, palette.coralTip, 0.55)))
            let tag = (UInt32(i + 20) << 8) | 2
            for segment in coral.segs {
                tube(
                    start: SIMD4(segment.a, 1), end: SIMD4(segment.b, coral.ph), rings: 2, sides: 6,
                    tag: tag, materials: [branch, branch])
            }
            for point in coral.tips {
                tube(
                    start: SIMD4(point, 2), end: SIMD4(0, 0, 0, coral.ph), rings: 2, sides: 6,
                    tag: tag, materials: [tip, tip])
            }
        }

        precondition(fish.recipes.count == fish.mesh.vertices.count && tubeRecipes.count == tubes.vertices.count)
        mesh = TraceMesh(
            vertices: fish.mesh.vertices + tubes.vertices,
            indices: fish.mesh.indices + tubes.indices.map { $0 + UInt32(fish.mesh.vertices.count) },
            faces: fish.mesh.faces + tubes.faces)

        // Fish counts, five frame vectors, node offset, recipes in mesh order,
        // two vectors per tube, then anemone nodes. Offsets count float4s.
        let shapesOffset = 7 + mesh.vertices.count
        let nodesOffset = shapesOffset + shapes.count
        let header = SIMD4(Float(fish.recipes.count), Float(fish.dorsalRays), Float(fish.analRays), Float(shapesOffset))
        let frame = Array(repeating: SIMD4<Float>.zero, count: 5)
        let constants = [header] + frame + [SIMD4(Float(nodesOffset), 0, 0, 0)] + fish.recipes + tubeRecipes + shapes
        precondition(constants.count == nodesOffset)
        let vectorCount = nodesOffset + world.anemone.arms.count * Anemone.nodes
        guard
            let parameters = device.makeBuffer(
                length: vectorCount * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        else { throw PathTracingError("Could not allocate Reef deformation inputs.") }
        parameters.label = "Reef trace pose and surface recipes"
        let data = parameters.contents().bindMemory(to: SIMD4<Float>.self, capacity: vectorCount)
        constants.withUnsafeBufferPointer { data.initialize(from: $0.baseAddress!, count: $0.count) }

        var uploaded: SIMD4<Float>?
        deformation = TraceDeformation(
            mesh: 0,
            pose: {
                let fish = world.fish
                // A tick updates the nodes and coral. Live scatter can move the
                // fish before the next tick.
                let key = SIMD4(world.time, fish.pos.x, fish.pos.y, fish.pos.z)
                guard key != uploaded else { return key }
                // The renderer has finished the preceding draw before this upload.
                data[1] = SIMD4(fish.pos, fish.effort)
                data[2] = SIMD4(fish.F, fish.phase)
                data[3] = SIMD4(fish.U, fish.bend)
                data[4] = SIMD4(fish.S, fish.pect)
                data[5] = SIMD4(fish.vel, world.time)
                var node = data.advanced(by: nodesOffset)
                for arm in world.anemone.arms {
                    for k in arm.pos.indices {
                        node.pointee = SIMD4(arm.pos[k], arm.profile[k].x)
                        node += 1
                    }
                }
                uploaded = key
                return key
            },
            pipeline: try library.computePipeline("reef_trace_deform"), parameters: parameters, tracksGlyphMotion: true)
    }
}
