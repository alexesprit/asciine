import Metal
import QuartzCore
import simd

final class TraceAcceleration {
    private struct Geometry {
        // Mirrors Geometry in PathTrace.metal. Offsets count vertices, indices,
        // faces and material entries in the shader tables.
        // periphery:ignore - Read by the trace and resolve kernels.
        let offsets: SIMD4<UInt32>
        // periphery:ignore - Read by the trace and resolve kernels.
        let normal: simd_float3x3
        // periphery:ignore - Read by the trace and resolve kernels.
        let identity: SIMD4<UInt32>
        let emissionGains: SIMD2<Float>
        // Transforms directional-emission tangents in Metal.
        let linear: simd_float3x3
    }

    private struct Deformer {
        let mesh: Int
        let count, offset: Int
        let pipeline: MTLComputePipelineState
        let rest, parameters: MTLBuffer
        let pose: () -> SIMD4<Float>

        func encode(
            _ value: SIMD4<Float>, into vertices: MTLBuffer, command: MTLCommandBuffer, timings: GPUStageTimings?
        ) throws {
            let encoder =
                timings?.atStageBoundary == true
                ? timings?.makeEncoder(command, stage: .geometry, start: true, end: true)
                : command.makeComputeCommandEncoder()
            guard let encoder else { throw PathTracingError("Could not encode dynamic vertex preparation.") }
            encoder.label = "Deform trace vertices"
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(rest, offset: 0, index: 0)
            encoder.setBuffer(vertices, offset: offset, index: 1)
            encoder.setBuffer(parameters, offset: 0, index: 2)
            var value = value
            encoder.setBytes(&value, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
            timings?.sampleCompute(encoder, stage: .geometry, end: false)
            encoder.dispatchThreads(
                MTLSize(width: count, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
            timings?.sampleCompute(encoder, stage: .geometry, end: true)
            encoder.endEncoding()
        }
    }

    private let descriptors: [MTLPrimitiveAccelerationStructureDescriptor]
    private let deformer: Deformer?
    private let previousVertices: MTLBuffer?
    var temporalVertexBase: UInt32 {
        guard previousVertices != nil, let deformer else { return .max }
        return offsets[deformer.mesh].x
    }
    private var lastPose: SIMD4<Float>?
    private(set) var deformRefits = 0
    private let vertices, indices, geometry: MTLBuffer
    private var materials: MTLBuffer
    private struct EditableMaterials {
        let slots: Set<Int>
        let authored: [TraceMaterial]
        let authoredPacked: [TraceMaterialUniforms]
        var current: [TraceMaterialUniforms]
    }

    private var editableMaterials: EditableMaterials?
    private var faces: MTLBuffer
    private(set) var areaLights: TraceAreaLights
    private let areaSampling: PathTracingSettings.AreaSampling
    private let validateAngular: (([TraceInstance], UnsafeBufferPointer<TraceFace>) throws -> Void)?
    private let emitterInstances: [Int: TraceInstance]
    private let primitives: [MTLAccelerationStructure]
    private let instances: MTLInstanceAccelerationStructureDescriptor
    private let transforms: MTLBuffer
    private let scratch: MTLBuffer
    let structure: MTLAccelerationStructure
    let buildGPU, buildWall: Double
    private let fixedBytes: Int
    var persistentBytes: Int { fixedBytes + faces.length + areaLights.buffer.length }
    let buildScratchBytes: Int
    let triangleCount: Int
    var instanceCount: Int { current.count }
    let capacity: Int
    private(set) var rebuilds = 0, refits = 0
    private let materialCount: Int
    private var meshMaterialLimits: [UInt32]
    private var needsInstanceTag: [Bool]
    private let offsets: [SIMD3<UInt32>]
    private var current: [TraceInstance]

    init(
        device: MTLDevice, queue: MTLCommandQueue, scene: TraceScene,
        areaSampling: PathTracingSettings.AreaSampling = .stratified,
        keepPreviousVertices: Bool = false
    ) throws {
        let start = CACurrentMediaTime()
        precondition(MemoryLayout<TraceVertex>.stride == 32 && MemoryLayout<TraceFace>.stride == 12)
        precondition(
            MemoryLayout<TraceMaterialUniforms>.stride == 80
                && MemoryLayout<TraceMaterialUniforms>.alignment == 16
                && MemoryLayout<TraceMaterialUniforms>.offset(of: \.mode) == 24
                && MemoryLayout<TraceMaterialUniforms>.offset(of: \.thinTransmission) == 26
                && MemoryLayout<TraceMaterialUniforms>.offset(of: \.indexOfRefraction) == 28
                && MemoryLayout<TraceMaterialUniforms>.offset(of: \.emissionTangent) == 32
                && MemoryLayout<TraceMaterialUniforms>.offset(of: \.emissionLobe) == 48
                && MemoryLayout<TraceMaterialUniforms>.offset(of: \.ggx) == 64)
        precondition(MemoryLayout<Geometry>.stride == 144)
        precondition(MemoryLayout<Geometry>.offset(of: \.emissionGains) == 80)
        precondition(MemoryLayout<TraceAreaLight>.stride == 80)
        precondition(MemoryLayout<Geometry>.offset(of: \.linear) == 96)
        let initial = scene.instances()
        let capacity = scene.instanceCapacity ?? initial.count
        let materialCount = scene.materials.count
        let meshMaterialLimits = scene.meshes.map { $0.faces.map(\.material).max() ?? 0 }
        let needsInstanceTag = scene.meshes.map { $0.faces.contains { $0.tag >> 8 == 0 } }
        guard (1...255).contains(capacity), (1...65535).contains(materialCount),
            !scene.meshes.isEmpty, scene.meshes.allSatisfy(Self.validMesh),
            scene.materials.allSatisfy({ $0.emission.map { (1...4).contains($0.channel) } ?? true }),
            Self.valid(
                initial, capacity: capacity, materialCount: materialCount,
                limits: meshMaterialLimits, needsTag: needsInstanceTag)
        else { throw PathTracingError("Invalid path tracing geometry, instances or materials.") }
        try scene.materials.forEach(Self.validateGGX)
        if let source = scene.materialEdits {
            guard scene.pigments == nil,
                source.editableSlots.allSatisfy({
                    scene.materials.indices.contains($0) && Self.isEditable(scene.materials[$0])
                })
            else { throw PathTracingError("Editable slots require opaque reflective materials and one update source.") }
        }
        self.capacity = capacity
        self.materialCount = materialCount
        self.meshMaterialLimits = meshMaterialLimits
        self.needsInstanceTag = needsInstanceTag
        // Pack mesh data and the shader's face, material and area-light tables.
        func upload<T>(_ values: [T]) throws -> MTLBuffer { try Self.upload(values, device: device) }
        let vertices = try upload(scene.meshes.flatMap(\.vertices))
        let indices = try upload(scene.meshes.flatMap(\.indices))
        self.vertices = vertices
        self.indices = indices
        var emitterInstances: [Int: TraceInstance] = [:]
        for instance in initial where scene.meshes[instance.mesh].samplesEmission {
            guard instance.mesh != scene.deformation?.mesh, instance.linear.determinant > 0,
                emitterInstances.updateValue(instance, forKey: instance.mesh) == nil
            else { throw PathTracingError("Area emitters require a single static instance per registered mesh.") }
        }
        guard emitterInstances.count == scene.meshes.filter(\.samplesEmission).count
        else { throw PathTracingError("Missing static area emitter instance.") }
        self.emitterInstances = emitterInstances
        self.areaSampling = areaSampling
        let validation: (([TraceInstance], UnsafeBufferPointer<TraceFace>) throws -> Void)? =
            scene.materials.contains(where: { $0.emission?.angular != nil })
            ? { instances, faces in
                try TraceAngularEmission.validate(
                    instances, meshes: scene.meshes, materials: scene.materials, faces: faces,
                    deformingMesh: scene.deformation?.mesh)
            } : nil
        validateAngular = validation
        var faceRecords = scene.meshes.flatMap(\.faces)
        try faceRecords.withUnsafeBufferPointer { try validation?(initial, $0) }
        areaLights = try TraceAreaLights(
            device: device, meshes: scene.meshes, materials: scene.materials, registered: emitterInstances,
            sampling: areaSampling, faces: &faceRecords)
        faces = try upload(faceRecords)
        let packed = scene.materials.map(TraceMaterialUniforms.init)
        materials = try upload(packed)
        editableMaterials = scene.materialEdits.map {
            EditableMaterials(
                slots: $0.editableSlots, authored: scene.materials, authoredPacked: packed, current: packed)
        }
        var cursor = SIMD3<UInt32>.zero
        let offsets = scene.meshes.map { mesh in
            defer {
                cursor &+= SIMD3(UInt32(mesh.vertices.count), UInt32(mesh.indices.count), UInt32(mesh.faces.count))
            }
            return cursor
        }
        self.offsets = offsets
        triangleCount = Int(cursor.z)
        // Metal builds a primitive acceleration structure for each mesh.
        let descriptors = scene.meshes.enumerated().map { index, mesh in
            let offset = offsets[index]
            let triangle = MTLAccelerationStructureTriangleGeometryDescriptor()
            triangle.vertexBuffer = vertices
            triangle.vertexBufferOffset = Int(offset.x) * MemoryLayout<TraceVertex>.stride
            triangle.vertexStride = MemoryLayout<TraceVertex>.stride
            triangle.indexBuffer = indices
            triangle.indexBufferOffset = Int(offset.y) * MemoryLayout<UInt32>.stride
            triangle.indexType = .uint32
            triangle.triangleCount = mesh.faces.count
            triangle.opaque = true
            let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
            if index == scene.deformation?.mesh { descriptor.usage = .refit }
            descriptor.geometryDescriptors = [triangle]
            return descriptor
        }
        self.descriptors = descriptors
        if let motion = scene.deformation {
            guard scene.meshes.indices.contains(motion.mesh) else {
                throw PathTracingError("Invalid dynamic mesh index.")
            }
            let mesh = scene.meshes[motion.mesh]
            deformer = Deformer(
                mesh: motion.mesh, count: mesh.vertices.count,
                offset: Int(offsets[motion.mesh].x) * MemoryLayout<TraceVertex>.stride,
                pipeline: motion.pipeline, rest: try upload(mesh.vertices), parameters: motion.parameters,
                pose: motion.pose)
        } else {
            deformer = nil
        }
        if keepPreviousVertices, let deformer {
            guard let snapshot = device.makeBuffer(length: deformer.rest.length, options: .storageModePrivate)
            else { throw PathTracingError("Could not allocate previous deforming vertices.") }
            snapshot.label = "Previous rendered deforming vertices"
            previousVertices = snapshot
        } else {
            previousVertices = nil
        }
        let sizes = descriptors.map { device.accelerationStructureSizes(descriptor: $0) }
        let primitives = try sizes.map { size in
            guard let structure = device.makeAccelerationStructure(size: size.accelerationStructureSize)
            else { throw PathTracingError("Could not allocate a mesh acceleration structure.") }
            return structure
        }
        self.primitives = primitives

        let instances = MTLInstanceAccelerationStructureDescriptor()
        instances.instancedAccelerationStructures = primitives
        instances.usage = .refit
        instances.instanceCount = initial.count
        let transformBytes = capacity * MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride
        guard let transforms = device.makeBuffer(length: transformBytes, options: .storageModeShared),
            let geometry = device.makeBuffer(
                length: capacity * MemoryLayout<Geometry>.stride, options: .storageModeShared)
        else { throw PathTracingError("Could not allocate instance data.") }
        self.geometry = geometry
        instances.instanceDescriptorBuffer = transforms
        let topSizes = (1...capacity).map { count in
            instances.instanceCount = count
            return device.accelerationStructureSizes(descriptor: instances)
        }
        instances.instanceCount = initial.count
        let topBytes = topSizes.map(\.accelerationStructureSize).max() ?? 0
        let topBuildScratch = topSizes.map(\.buildScratchBufferSize).max() ?? 0
        let topRefitScratch = topSizes.map(\.refitScratchBufferSize).max() ?? 0
        let updatesMayRebuild = scene.instanceCapacity != nil
        guard let structure = device.makeAccelerationStructure(size: topBytes),
            let scratch = device.makeBuffer(
                length: max(
                    1, topRefitScratch, sizes.map(\.refitScratchBufferSize).max() ?? 0,
                    updatesMayRebuild ? topBuildScratch : 0), options: .storageModePrivate),
            let command = queue.makeCommandBuffer()
        else { throw PathTracingError("Could not initialize the instance acceleration structure.") }
        let buildBytes = max(sizes.map(\.buildScratchBufferSize).max() ?? 0, topBuildScratch, 1)
        guard let temporary = device.makeBuffer(length: buildBytes, options: .storageModePrivate)
        else { throw PathTracingError("Could not allocate acceleration structure build scratch.") }

        self.instances = instances
        self.transforms = transforms
        self.structure = structure
        self.scratch = scratch
        fixedBytes =
            primitives.reduce(structure.size, { $0 + $1.size })
            + [scratch, transforms, geometry, vertices, indices, materials].reduce(0) {
                $0 + $1.length
            }
            + (deformer.map { $0.rest.length + $0.parameters.length } ?? 0)
            + (previousVertices?.length ?? 0)
        buildScratchBytes = buildBytes
        Self.write(initial, offsets: offsets, transforms: transforms, geometry: geometry)
        if let deformer {
            let pose = deformer.pose()
            try deformer.encode(pose, into: vertices, command: command, timings: nil)
            lastPose = pose
        }
        guard let encoder = command.makeAccelerationStructureCommandEncoder() else {
            throw PathTracingError("Could not encode acceleration structure construction.")
        }
        // Build primitives first, then the top-level structure that instances them.
        for (index, primitive) in primitives.enumerated() {
            encoder.build(
                accelerationStructure: primitive, descriptor: descriptors[index], scratchBuffer: temporary,
                scratchBufferOffset: 0)
        }
        encoder.build(
            accelerationStructure: structure, descriptor: instances, scratchBuffer: temporary, scratchBufferOffset: 0)
        encoder.endEncoding()
        command.commit()
        try waitForRaytrace(command)
        buildGPU = command.gpuEndTime - command.gpuStartTime
        buildWall = CACurrentMediaTime() - start
        current = initial
    }

    // Low byte is material; temporal history stores two 16-bit render owners.
    private static let maximumTag: UInt32 = 0x00ff_ffff

    private static func validMesh(_ mesh: TraceMesh) -> Bool {
        !mesh.faces.isEmpty && mesh.indices.count == mesh.faces.count * 3
            && mesh.faces.allSatisfy { $0.tag <= maximumTag }
            && mesh.indices.allSatisfy { $0 < mesh.vertices.count }
            && mesh.vertices.allSatisfy { finite($0.position) && finite($0.normal) }
    }

    private static func finite(_ v: V3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }

    private static func upload<T>(_ values: [T], device: MTLDevice) throws -> MTLBuffer {
        guard
            let buffer = values.withUnsafeBytes({ bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            })
        else { throw PathTracingError("Could not allocate scene data.") }
        return buffer
    }

    private static func validateGGX(_ material: TraceMaterial) throws {
        guard let (roughness, f0) = material.reflection.ggxParameters else { return }
        guard (0...1).contains(roughness), Self.finite(f0),
            min(f0.x, f0.y, f0.z) >= 0, max(f0.x, f0.y, f0.z) <= 1,
            (0...1).contains(material.pigment.x), (0...1).contains(material.pigment.y),
            (0...1).contains(material.pigment.z)
        else { throw PathTracingError("GGX roughness, F0 and pigment must be finite and in [0, 1].") }
        guard material.emission == nil, material.thinTransmission == 0
        else { throw PathTracingError("GGX materials cannot emit or use thin transmission.") }
    }

    private static func isEditable(_ material: TraceMaterial) -> Bool {
        guard material.emission == nil, material.thinTransmission == 0 else { return false }
        switch material.reflection {
        case .mirror, .ggx, .diffuseGGX: return true
        case .dielectric, .variableGloss: return false
        }
    }

    /// Validates and packs a complete candidate before swapping the table retained by Metal commands.
    /// Returns whether any shader-visible fields changed.
    func updateMaterials(_ snapshot: TraceMaterialSnapshot, device: MTLDevice) throws -> Bool {
        guard var table = editableMaterials else { throw PathTracingError("Material edits are unavailable.") }
        var candidate = table.authoredPacked
        for (slot, edit) in snapshot.overrides {
            guard table.slots.contains(slot),
                (0...1).contains(edit.pigment.x), (0...1).contains(edit.pigment.y), (0...1).contains(edit.pigment.z)
            else { throw PathTracingError("Invalid editable material slot or pigment.") }
            let authored = table.authored[slot]
            let material = TraceMaterial(
                pigment: edit.pigment, reflection: edit.reflection, twoSided: authored.twoSided, glyph: authored.glyph)
            guard Self.isEditable(material) else { throw PathTracingError("Unsupported editable reflection model.") }
            if case .mirror(let probability) = edit.reflection, !(0...1).contains(probability) {
                throw PathTracingError("Reflection probability must be finite and in [0, 1].")
            }
            try Self.validateGGX(material)
            candidate[slot] = TraceMaterialUniforms(material)
        }
        guard table.current != candidate else { return false }
        materials = try Self.upload(candidate, device: device)
        table.current = candidate
        editableMaterials = table
        return true
    }

    func updatePigments(_ pigments: [V3], scene: TraceScene, device: MTLDevice) throws {
        guard pigments.count == materialCount else { throw PathTracingError("Invalid trace pigment count.") }
        let updated = try zip(scene.materials, pigments).map { material, pigment in
            guard Self.finite(pigment), min(pigment.x, pigment.y, pigment.z) >= 0,
                max(pigment.x, pigment.y, pigment.z) <= 1
            else { throw PathTracingError("Invalid trace reflectance.") }
            if pigment == material.pigment { return material }
            guard material.emission == nil, case .mirror(0) = material.reflection else {
                throw PathTracingError("Live pigments require non-emissive diffuse materials.")
            }
            return TraceMaterial(
                pigment: pigment, reflection: material.reflection, twoSided: material.twoSided,
                glyph: material.glyph, thinTransmission: material.thinTransmission)
        }
        // Replacement leaves buffers retained by in-flight commands intact.
        materials = try Self.upload(updated.map(TraceMaterialUniforms.init), device: device)
    }

    func updateAppearance(
        _ appearance: TraceAppearance, instances next: [TraceInstance], scene: TraceScene, device: MTLDevice
    ) throws {
        guard appearance.faces.count == triangleCount,
            appearance.faces.allSatisfy({ $0.tag <= Self.maximumTag })
        else { throw PathTracingError("Invalid path tracing appearance update.") }
        var limits: [UInt32] = []
        var needsTag: [Bool] = []
        for i in offsets.indices {
            let start = Int(offsets[i].z)
            let end = i + 1 < offsets.count ? Int(offsets[i + 1].z) : triangleCount
            let range = appearance.faces[start..<end]
            limits.append(range.lazy.map(\.material).max() ?? 0)
            needsTag.append(range.contains { $0.tag >> 8 == 0 })
        }
        guard limits.allSatisfy({ $0 < materialCount }),
            Self.valid(next, capacity: capacity, materialCount: materialCount, limits: limits, needsTag: needsTag)
        else { throw PathTracingError("Invalid path tracing appearance materials.") }
        // Older commands retain the buffers they encoded. Publish the replacement pair together.
        var faceRecords = appearance.faces
        try faceRecords.withUnsafeBufferPointer { try validateAngular?(next, $0) }
        let nextLights = try TraceAreaLights(
            device: device, meshes: scene.meshes, materials: scene.materials, registered: emitterInstances,
            sampling: areaSampling, faces: &faceRecords)
        let nextFaces = try Self.upload(faceRecords, device: device)
        faces = nextFaces
        areaLights = nextLights
        meshMaterialLimits = limits
        needsInstanceTag = needsTag
    }

    private static func valid(
        _ instances: [TraceInstance], capacity: Int, materialCount: Int, limits: [UInt32], needsTag: [Bool]
    ) -> Bool {
        guard (1...capacity).contains(instances.count), Set(instances.map(\.id)).count == instances.count else {
            return false
        }
        return instances.allSatisfy { instance in
            limits.indices.contains(instance.mesh) && instance.tag <= maximumTag
                && (!needsTag[instance.mesh] || instance.tag >> 8 != 0)
                && UInt64(limits[instance.mesh]) + UInt64(instance.materialBase) < materialCount
                && finite(instance.translation) && instance.linear.determinant.isFinite
                && abs(instance.linear.determinant) > 0
                && instance.emissionGains.x.isFinite && instance.emissionGains.y.isFinite
        }
    }

    private static func write(
        _ instances: [TraceInstance], offsets: [SIMD3<UInt32>], transforms: MTLBuffer, geometry: MTLBuffer
    ) {
        let data = transforms.contents().assumingMemoryBound(to: MTLAccelerationStructureInstanceDescriptor.self)
        let tables = geometry.contents().assumingMemoryBound(to: Geometry.self)
        func packed(_ v: V3) -> MTLPackedFloat3 { MTLPackedFloat3Make(v.x, v.y, v.z) }
        for (index, instance) in instances.enumerated() {
            var descriptor = MTLAccelerationStructureInstanceDescriptor()
            let (x, y, z) = instance.linear.columns
            descriptor.transformationMatrix = MTLPackedFloat4x3(
                columns: (packed(x), packed(y), packed(z), packed(instance.translation)))
            descriptor.options = .opaque
            descriptor.mask = 0xff
            descriptor.accelerationStructureIndex = UInt32(instance.mesh)
            data[index] = descriptor
            let offset = offsets[instance.mesh]
            tables[index] = Geometry(
                offsets: SIMD4(offset.x, offset.y, offset.z, instance.materialBase),
                normal: instance.normal,
                identity: SIMD4(
                    instance.tag, UInt32(truncatingIfNeeded: instance.id),
                    UInt32(instance.id >> 32), 0),
                emissionGains: instance.emissionGains, linear: instance.linear)
        }
    }

    @discardableResult
    func update(
        _ next: [TraceInstance], command: MTLCommandBuffer, timings: GPUStageTimings? = nil
    ) throws -> Bool {
        let pose = deformer?.pose()
        let deformed = pose != lastPose
        guard current != next || deformed else { return false }
        guard
            Self.valid(
                next, capacity: capacity, materialCount: materialCount, limits: meshMaterialLimits,
                needsTag: needsInstanceTag)
        else { throw PathTracingError("Invalid path tracing instance update.") }
        let sameMembership = next.count == current.count && zip(next, current).allSatisfy { $0.sameMember(as: $1) }
        if let validateAngular {
            func sameFrame(_ a: TraceInstance, _ b: TraceInstance) -> Bool {
                a.sameMember(as: b) && a.linear == b.linear && a.normal == b.normal && a.materialBase == b.materialBase
            }
            let changedFrames =
                sameMembership
                ? zip(next, current).filter { !sameFrame($0, $1) }.map { $0.0 }
                : next.filter { instance in !current.contains { sameFrame($0, instance) } }
            if !changedFrames.isEmpty {
                try validateAngular(
                    changedFrames,
                    UnsafeBufferPointer(
                        start: faces.contents().assumingMemoryBound(to: TraceFace.self), count: triangleCount))
            }
        }
        if !emitterInstances.isEmpty {
            let registered = next.filter { emitterInstances[$0.mesh] != nil }
            guard registered.count == emitterInstances.count,
                registered.allSatisfy({ emitterInstances[$0.mesh] == $0 })
            else { throw PathTracingError("Registered area emitter instances must remain static.") }
        }
        let moved =
            !sameMembership
            || zip(next, current).contains {
                $0.translation != $1.translation || $0.linear != $1.linear
            }
        Self.write(next, offsets: offsets, transforms: transforms, geometry: geometry)
        // Deformation changes vertex data before either acceleration structure can be refitted.
        if let deformer, let pose, deformed {
            try deformer.encode(pose, into: vertices, command: command, timings: timings)
        }
        if moved || deformed {
            guard let encoder = command.makeAccelerationStructureCommandEncoder()
            else { throw PathTracingError("Could not encode the instance update.") }
            if deformed, let mesh = deformer?.mesh {
                encoder.refit(
                    sourceAccelerationStructure: primitives[mesh], descriptor: descriptors[mesh],
                    destinationAccelerationStructure: nil, scratchBuffer: scratch, scratchBufferOffset: 0)
                deformRefits += 1
            }
            // A top-level refit updates placement or bounds with stable membership.
            if sameMembership {
                encoder.refit(
                    sourceAccelerationStructure: structure, descriptor: instances,
                    destinationAccelerationStructure: nil,
                    scratchBuffer: scratch, scratchBufferOffset: 0)
                refits += 1
            } else {
                instances.instanceCount = next.count
                encoder.build(
                    accelerationStructure: structure, descriptor: instances, scratchBuffer: scratch,
                    scratchBufferOffset: 0)
                rebuilds += 1
            }
            encoder.endEncoding()
        }
        current = next
        lastPose = pose
        return true
    }

    func bind(_ encoder: MTLComputeCommandEncoder) {
        // path_trace_v3 uses buffer 0 for the instance structure and 1…5 for its shader tables.
        encoder.setAccelerationStructure(structure, bufferIndex: 0)
        for primitive in primitives { encoder.useResource(primitive, usage: .read) }
        for (index, buffer) in [vertices, indices, faces, geometry, materials].enumerated() {
            encoder.setBuffer(buffer, offset: 0, index: index + 1)
        }
    }

    func bindLights(_ encoder: MTLComputeCommandEncoder) {
        // path_trace_v3 searches the area-light CDF in this table.
        encoder.setBuffer(areaLights.buffer, offset: 0, index: 10)
    }

    func bindGeometry(_ encoder: MTLComputeCommandEncoder, index: Int) {
        encoder.setBuffer(geometry, offset: 0, index: index)
    }

    func bindMaterials(_ encoder: MTLComputeCommandEncoder, index: Int) {
        encoder.setBuffer(materials, offset: 0, index: index)
    }

    func bindDeformationHistory(_ encoder: MTLComputeCommandEncoder, index: Int) {
        encoder.setBuffer(previousVertices, offset: 0, index: index)
        encoder.setBuffer(vertices, offset: 0, index: index + 1)
        encoder.setBuffer(indices, offset: 0, index: index + 2)
    }

    func snapshotDeformation(_ command: MTLCommandBuffer) throws {
        guard let previousVertices, let deformer else { return }
        guard let blit = command.makeBlitCommandEncoder()
        else { throw PathTracingError("Could not encode the previous deforming vertices copy.") }
        blit.label = "Save rendered deforming vertices"
        blit.copy(
            from: vertices, sourceOffset: deformer.offset, to: previousVertices, destinationOffset: 0,
            size: previousVertices.length)
        blit.endEncoding()
    }
}
