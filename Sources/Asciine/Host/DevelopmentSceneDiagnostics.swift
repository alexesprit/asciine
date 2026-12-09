import Foundation

private struct ClockDiagnosticOverrides {
    let clock: SceneClock?
    let speed: Float
    let frozen: Bool

    init(_ fields: [String: Any] = [:]) {
        clock = (fields["timeOfDay"] as? String).flatMap(SceneClock.init(argument:))
        let requested = (fields["clockSpeed"] as? NSNumber)?.floatValue ?? 1
        speed = requested.isFinite && requested > 0 ? clampf(requested, 0.05, 16) : 1
        frozen = (fields["freezeCivilTime"] as? NSNumber)?.boolValue ?? false
    }
}

/// Session requests outlive the active scene. Scene adapters own their interpretation and application.
struct DevelopmentSceneDiagnostics {
    private var aquarium = ReefRenderParameters()
    private var ocean: OceanDriveDiagnosticOverrides?
    private var clock = ClockDiagnosticOverrides()

    func options(_ base: SceneOptions, for choice: SceneChoice) -> SceneOptions {
        var base = base
        if let override = clock.clock { base.clock = override }
        return oceanOverrides(for: choice)?.options(overriding: base) ?? base
    }

    private func oceanOverrides(for choice: SceneChoice) -> OceanDriveDiagnosticOverrides? {
        choice == .oceanDrive ? ocean : nil
    }

    func configure(_ scene: RenderScene?, options: SceneOptions, choice: SceneChoice) {
        let options = self.options(options, for: choice)
        if let street = scene as? OceanDriveScene {
            street.configureEnvironment(options)
        } else {
            (scene as? IndependentScene)?.configure(options)
        }
        apply(to: scene, choice: choice)
    }

    func apply(to scene: RenderScene?, choice: SceneChoice) {
        applyClock(to: scene)
        (scene as? ReefScene)?.configureDiagnostics(aquarium)
        (scene as? OceanDriveScene)?.applyDevelopmentDiagnostics(oceanOverrides(for: choice))
    }

    private func applyClock(to scene: RenderScene?) {
        (scene as? DevelopmentClockScene)?.configureClock(frozen: clock.frozen, speed: clock.speed)
    }

    mutating func updateClock(
        _ payload: NSDictionary?, scene: RenderScene?, savedClock: SceneClock, choice: SceneChoice
    ) {
        let wasFrozen = clock.frozen
        clock = ClockDiagnosticOverrides(payload as? [String: Any] ?? [:])
        (scene as? DevelopmentClockScene)?.selectDiagnosticClock(
            clock.clock ?? savedClock, unfreezing: wasFrozen && !clock.frozen, speed: clock.speed)
        apply(to: scene, choice: choice)
    }

    mutating func updateOcean(_ payload: NSDictionary?, scene: RenderScene?, options: SceneOptions, choice: SceneChoice)
    {
        ocean = OceanDriveDiagnosticOverrides(payload)
        guard let street = scene as? OceanDriveScene else { return }
        street.configureEnvironment(self.options(options, for: choice))
        applyClock(to: street)
        street.applyDevelopmentDiagnostics(oceanOverrides(for: choice))
    }

    mutating func updateAquarium(_ payload: NSDictionary?, scene: RenderScene?, invalidateTrace: () -> Void) {
        aquarium = ReefDiagnosticPayload.decode(payload)
        (scene as? ReefScene)?.applyDevelopmentDiagnostics(aquarium, invalidateTrace: invalidateTrace)
    }

    func aquariumSummary(for scene: RenderScene?, renderedTechnique: String?) -> String? {
        (scene as? ReefScene)?.diagnosticSummary(renderedTechnique: renderedTechnique)
    }

    func oceanSummary(for scene: RenderScene?) -> String? {
        (scene as? OceanDriveScene)?.diagnosticSummary
    }
}
