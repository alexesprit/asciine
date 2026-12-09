import Testing

@testable import AsciineEngine

struct PathTracingSettingsTests {
    @Test func saverDefaultAndSupportedTemporalSamplesStayUnchanged() {
        #expect(PathTracingSettings.saverPreset.sampling.samples == 4)
        #expect(PathTracingSettings.saverPreset.temporal == .bounded)
        for count: UInt32 in [1, 2, 4] {
            var request = PathTracingSettings.saverPreset
            request.sampling.samples = count
            let selection = request.resolvingTemporal()
            #expect(selection.requested == request && selection.effective == request)
            #expect(selection.reason == nil)
        }
    }

    @Test func diagnosticResolutionKeepsRequestedSamplesAndReportsUnsupportedHistory() {
        for count: UInt32 in [8, 16] {
            var request = PathTracingSettings.saverPreset
            request.sampling.samples = count
            let selection = request.resolvingTemporal()
            #expect(selection.requested.temporal == .bounded)
            #expect(selection.effective.temporal == .off)
            #expect(selection.effective.sampling == request.sampling)
            #expect(selection.reason == request.temporalCompatibilityIssue)
            #expect(selection.summary.contains("bounded → off"))
            #expect(selection.summary.contains("\(count) spp"))
            #expect(request.temporal == .bounded)
        }
    }

    @Test func strictValidationAndResolutionShareAllTemporalRestrictions() {
        var progressive = PathTracingSettings.saverPreset
        progressive.accumulate = true
        var preview = PathTracingSettings.saverPreset
        preview.pass = .mirror
        var fresh = PathTracingSettings.saverPreset
        fresh.sampling.samples = 8
        fresh.freshOnly = true
        for request in [progressive, preview, fresh] {
            #expect(request.temporalCompatibilityIssue != nil)
            let selection = request.resolvingTemporal()
            #expect(selection.effective.temporal == .off && !selection.effective.freshOnly)
        }
        var noHistory = PathTracingSettings.saverPreset
        noHistory.temporal = .off
        noHistory.sampling.samples = 16
        #expect(noHistory.temporalCompatibilityIssue == nil)
        #expect(noHistory.resolvingTemporal().effective == noHistory)
    }
}
