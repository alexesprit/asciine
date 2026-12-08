import Foundation

package struct TemporalMeasurement: Equatable {
    package var covered = 0
    package var squaredError = 0.0
    package var signedError = 0.0
    package var stableTags = 0
    package var stableGlyphs = 0
    package var extraGlyphFlips = 0
    package var residualStepSquared = 0.0
    package var changedLighting = 0
    package var signedLag = 0.0
    package var tagChanges = 0
    package var tagChangeSquared = 0.0
    package var regionCells = 0
    package var regionSquared = 0.0

    package init(
        covered: Int = 0,
        squaredError: Double = 0,
        signedError: Double = 0,
        stableTags: Int = 0,
        stableGlyphs: Int = 0,
        extraGlyphFlips: Int = 0,
        residualStepSquared: Double = 0,
        changedLighting: Int = 0,
        signedLag: Double = 0,
        tagChanges: Int = 0,
        tagChangeSquared: Double = 0,
        regionCells: Int = 0,
        regionSquared: Double = 0
    ) {
        self.covered = covered
        self.squaredError = squaredError
        self.signedError = signedError
        self.stableTags = stableTags
        self.stableGlyphs = stableGlyphs
        self.extraGlyphFlips = extraGlyphFlips
        self.residualStepSquared = residualStepSquared
        self.changedLighting = changedLighting
        self.signedLag = signedLag
        self.tagChanges = tagChanges
        self.tagChangeSquared = tagChangeSquared
        self.regionCells = regionCells
        self.regionSquared = regionSquared
    }

    package mutating func add(_ other: TemporalMeasurement) {
        covered += other.covered
        squaredError += other.squaredError
        signedError += other.signedError
        stableTags += other.stableTags
        stableGlyphs += other.stableGlyphs
        extraGlyphFlips += other.extraGlyphFlips
        residualStepSquared += other.residualStepSquared
        changedLighting += other.changedLighting
        signedLag += other.signedLag
        tagChanges += other.tagChanges
        tagChangeSquared += other.tagChangeSquared
        regionCells += other.regionCells
        regionSquared += other.regionSquared
    }
}

package func measureTemporal(
    current: TemporalFrame,
    reference: TemporalFrame,
    previous: TemporalFrame? = nil,
    priorReference: TemporalFrame? = nil,
    region: ((Int, UInt32) -> Bool)? = nil
) throws -> TemporalMeasurement {
    guard current.tags == reference.tags else {
        throw DiagnosticError("Candidate and reference primary coverage differ")
    }
    var result = TemporalMeasurement()
    for (index, tag) in current.tags.enumerated() {
        if tag == 0 {
            continue
        }
        let error = current.luminance[index] - reference.luminance[index]
        let squared = error * error
        result.covered += 1
        result.squaredError += squared
        result.signedError += error
        if let region, region(index, tag) {
            result.regionCells += 1
            result.regionSquared += squared
        }
        guard let previous, let priorReference else {
            continue
        }
        if priorReference.tags[index] != tag {
            result.tagChanges += 1
            result.tagChangeSquared += squared
            continue
        }
        result.stableTags += 1
        let delta = current.luminance[index] - previous.luminance[index]
        let refDelta = reference.luminance[index] - priorReference.luminance[index]
        let residual = delta - refDelta
        result.residualStepSquared += residual * residual
        if abs(refDelta) > max(0.035, 0.12 * max(reference.luminance[index], priorReference.luminance[index])) {
            result.changedLighting += 1
            result.signedLag -= refDelta > 0 ? error : -error
        }
        if reference.glyphs[index] == priorReference.glyphs[index] {
            result.stableGlyphs += 1
            if current.glyphs[index] != previous.glyphs[index] {
                result.extraGlyphFlips += 1
            }
        }
    }
    return result
}
