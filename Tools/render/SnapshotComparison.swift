import Foundation

enum SnapshotStage: String, CaseIterable, Codable {
    case coverage, owners, depth, lighting, material, glyphs, cellColor, glow, composite

    var channels: Int {
        switch self {
        case .coverage, .depth, .lighting, .glyphs: return 1
        case .owners, .material, .cellColor: return 3
        case .glow, .composite: return 4
        }
    }

    var isFloat: Bool { self == .depth || self == .lighting || self == .material }
    var bytesPerSample: Int { channels * (isFloat ? 4 : 1) }
    var tolerance: Double {
        switch self {
        case .coverage, .owners, .glyphs: return 0
        case .depth, .lighting, .material: return 0.0001
        case .cellColor, .glow, .composite: return 1
        }
    }

    func dimensions(_ input: SnapshotFrame.Input) -> (Int, Int) {
        self == .composite ? (input.width, input.height) : (input.cols, input.rows)
    }
}

private struct StageResult: Encodable {
    let stage: SnapshotStage
    let samples, changes, overTolerance: Int
    let maxDelta, meanDelta, tolerance: Double
    let alphaTolerance: Int?
    let differenceImage: String
    let passed: Bool
}

private struct FrameResult: Encodable {
    let input: SnapshotFrame.Input
    let referenceImage, candidateImage: String
    let cameraMatches: Bool
    let stages: [StageResult]
    let passed: Bool
}

private struct SnapshotReport: Encodable {
    let passed: Bool
    let referenceRevision, candidateRevision: String
    let referenceSystem, candidateSystem, referenceDevice, candidateDevice: String
    let referenceBuildProvenance, candidateBuildProvenance: [SnapshotArtifactProvenance]
    let frames: [FrameResult]
}

private func compareStage(
    _ stage: SnapshotStage, _ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer,
    width: Int, height: Int, name: String, report: URL
) throws -> StageResult {
    let samples = width * height
    let limit = stage.tolerance
    var diff = [UInt8](repeating: 0, count: samples * 4)
    var changes = 0, outliers = 0
    var maximum = 0.0, sum = 0.0
    for sample in 0..<samples {
        let offset = sample * stage.bytesPerSample
        var largest = 0.0
        for channel in 0..<stage.channels {
            let delta: Double
            if stage.isFloat {
                let index = offset + channel * 4
                let x = a.loadUnaligned(fromByteOffset: index, as: Float.self)
                let y = b.loadUnaligned(fromByteOffset: index, as: Float.self)
                guard x.isFinite, y.isFinite else { throw snapshotError("Non-finite \(stage.rawValue) in \(name).") }
                delta = abs(Double(x) - Double(y))
            } else {
                delta = Double(abs(Int(a[offset + channel]) - Int(b[offset + channel])))
            }
            sum += delta
            largest = max(largest, delta)
            if stage == .composite, channel < 3 {
                diff[sample * 4 + channel] = UInt8(min(255, delta * 8))
            }
        }
        let alphaChanged = stage.channels == 4 && a[offset + 3] != b[offset + 3]
        if largest > 0 { changes += 1 }
        if largest > limit || alphaChanged { outliers += 1 }
        maximum = max(maximum, largest)
        if stage != .composite || alphaChanged {
            let intensity = limit == 0 ? (largest > 0 ? 255.0 : 0) : min(255, largest * 32 / limit)
            let gray = intensity > 0 ? UInt8(max(1, intensity)) : 0
            for channel in 0..<3 { diff[sample * 4 + channel] = alphaChanged ? 255 : gray }
        }
    }
    let path = "\(name)-\(stage.rawValue)-diff.png"
    try writeOffscreenPNG(diff, width: width, height: height, to: report.appendingPathComponent(path))
    return StageResult(
        stage: stage, samples: samples, changes: changes, overTolerance: outliers,
        maxDelta: maximum, meanDelta: sum / Double(samples * stage.channels), tolerance: limit,
        alphaTolerance: stage.channels == 4 ? 0 : nil, differenceImage: path, passed: outliers == 0)
}

func compareSnapshots(reference: URL, candidate: URL, report: URL) throws -> Bool {
    let ref = try readSnapshotManifest(reference), cand = try readSnapshotManifest(candidate)
    for manifest in [ref, cand]
    where manifest.frames.contains(where: {
        $0.input.preset == "ocean-drive" && $0.input.trafficEnabled == nil
    }) {
        throw snapshotError(
            "Ocean Drive traffic configuration is unknown in snapshot \(manifest.revision). "
                + "Historical captures remain inspectable but cannot verify fixture compatibility. "
                + "Do not infer traffic or replace an approved reference; see docs/visual-regression.md.")
    }
    // A release reference can still include the two retired fixtures.
    let referenceFrames =
        cand.frames.allSatisfy { $0.input.preset == "blue" }
        ? ref.frames.filter { !["emerald", "twilight"].contains($0.input.preset) }
        : ref.frames
    if referenceFrames.allSatisfy({ $0.input.preset == "blue" && $0.input.timeOfDay == nil }),
        cand.frames.allSatisfy({ $0.input.preset == "blue" && $0.input.timeOfDay != nil })
    {
        throw snapshotError(
            "The Aquarium reference at \(reference.path) uses legacy Classic lighting. "
                + "Supply a reviewed timed reference, or capture a separate proposal for owner review. "
                + "See docs/visual-regression.md.")
    }
    guard referenceFrames.map(\.input) == cand.frames.map(\.input) else {
        throw snapshotError(
            "Snapshot fixture inputs differ between \(reference.path) (\(ref.revision)) "
                + "and \(candidate.path) (\(cand.revision)). "
                + "Compare manifest frame inputs: scene/preset, backend, seed, ticks, viewport, grid, density, clock and traffic. "
                + "Use matching captures; do not replace an approved reference to resolve this error.")
    }
    var results: [FrameResult] = []
    for (before, after) in zip(referenceFrames, cand.frames) {
        let input = before.input
        let size = SnapshotStage.allCases.reduce(0) { total, stage in
            let (width, height) = stage.dimensions(input)
            return total + width * height * stage.bytesPerSample
        }
        let a = try readSnapshotStages(reference, input.name, expected: size)
        let b = try readSnapshotStages(candidate, input.name, expected: size)
        let comparisons = try a.withUnsafeBytes { lhs in
            try b.withUnsafeBytes { rhs in
                var offset = 0
                return try SnapshotStage.allCases.map { stage in
                    let (width, height) = stage.dimensions(input)
                    let count = width * height * stage.bytesPerSample
                    let range = offset..<offset + count
                    offset += count
                    return try compareStage(
                        stage, UnsafeRawBufferPointer(rebasing: lhs[range]),
                        UnsafeRawBufferPointer(rebasing: rhs[range]),
                        width: width, height: height, name: input.name, report: report)
                }
            }
        }
        let cameraMatches = before.camera == after.camera
        results.append(
            FrameResult(
                input: input,
                referenceImage: reference.appendingPathComponent(input.name + ".png").path,
                candidateImage: candidate.appendingPathComponent(input.name + ".png").path,
                cameraMatches: cameraMatches, stages: comparisons,
                passed: cameraMatches && comparisons.allSatisfy(\.passed)))
    }

    let failed = results.filter { !$0.passed }
    let passed = failed.isEmpty
    let summary = SnapshotReport(
        passed: passed, referenceRevision: ref.revision, candidateRevision: cand.revision,
        referenceSystem: ref.system, candidateSystem: cand.system,
        referenceDevice: ref.device, candidateDevice: cand.device,
        referenceBuildProvenance: ref.buildProvenance ?? [], candidateBuildProvenance: cand.buildProvenance ?? [],
        frames: results)
    try writeSnapshotJSON(summary, to: report.appendingPathComponent("report.json"))

    var lines = [
        "# Visual regression", "",
        "\(passed ? "PASS" : "FAIL") · \(results.count - failed.count)/\(results.count) frames passed",
        "",
        "Reference \(ref.revision) (\(ref.device), \(ref.system))",
        "",
        "Candidate \(cand.revision) (\(cand.device), \(cand.system))",
        "",
        "| Stage | Changed samples | Over tolerance | Max delta | Limit | Result |",
        "| --- | ---: | ---: | ---: | ---: | --- |",
    ]
    for stage in SnapshotStage.allCases {
        let metrics = results.flatMap(\.stages).filter { $0.stage == stage }
        let changes = metrics.reduce(0) { $0 + $1.changes }
        let outliers = metrics.reduce(0) { $0 + $1.overTolerance }
        let maximum = metrics.map(\.maxDelta).max()!
        let result = outliers == 0 ? "PASS" : "FAIL"
        lines.append(
            "| \(stage.rawValue) | \(changes) | \(outliers) | \(String(format: "%.6g", maximum)) | \(stage.tolerance) | \(result) |"
        )
    }
    if !failed.isEmpty {
        lines += ["", "## Failing frames", ""]
        for frame in failed {
            var stages = frame.stages.filter { !$0.passed }.map { "[\($0.stage.rawValue)](\($0.differenceImage))" }
            if !frame.cameraMatches { stages.append("camera") }
            lines.append("- \(frame.input.name) · \(stages.joined(separator: ", "))")
        }
    }
    // Differences in build provenance are reported without changing image/stage verdicts.
    for (label, provenance) in [("Reference", ref.buildProvenance), ("Candidate", cand.buildProvenance)] {
        lines += ["", "## \(label) build provenance", ""]
        guard let provenance, !provenance.isEmpty else {
            lines.append("Unavailable: this manifest has no build provenance.")
            continue
        }
        for artifact in provenance {
            lines += [
                "### \(artifact.artifact)", "",
                "Status: \(artifact.status). SHA-256: \(artifact.sha256 ?? "unavailable").", "",
            ]
            if let receipt = artifact.buildReceipt {
                lines += ["````text", receipt.trimmingCharacters(in: .newlines), "````", ""]
            }
        }
    }
    try (lines.joined(separator: "\n") + "\n").write(
        to: report.appendingPathComponent("report.md"),
        atomically: true, encoding: .utf8)
    print(lines[2] + " · " + report.path)
    return passed
}
