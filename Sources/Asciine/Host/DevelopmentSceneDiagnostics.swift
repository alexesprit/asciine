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
    private(set) var flyCamera = FlyCamera()
    private var sceneChoice: SceneChoice?
    private(set) var spheresMaterials = SpheresMaterialEdits()
    private(set) var spheresLighting = SpheresLightingEdits()

    mutating func selectScene(_ choice: SceneChoice) {
        guard sceneChoice != choice else { return }
        flyCamera.reset()
        spheresMaterials = SpheresMaterialEdits()
        spheresLighting = SpheresLightingEdits()
        sceneChoice = choice
    }

    mutating func updateCamera(_ payload: NSDictionary?, scene: RenderScene?) {
        let fields = payload as? [String: Any] ?? [:]
        if fields["action"] as? String == "release" {
            flyCamera.clearInput()
            return
        }
        if fields["action"] as? String == "reset" {
            flyCamera.reset()
            (scene as? DevelopmentCameraScene)?.developmentCameraPose = nil
            return
        }
        guard let scene = scene as? DevelopmentCameraScene else { return }
        switch fields["action"] as? String {
        case "start": flyCamera.start(from: scene.cam)
        case "input":
            guard flyCamera.pose != nil else { return }
            func number(_ key: String) -> Float {
                let value = (fields[key] as? NSNumber)?.floatValue ?? 0
                return value.isFinite ? clampf(value, -1, 1) : 0
            }
            flyCamera.movement = V3(number("right"), number("vertical"), number("forward"))
            flyCamera.fast = (fields["fast"] as? NSNumber)?.boolValue ?? false
        case "look":
            let dx = (fields["dx"] as? NSNumber)?.floatValue ?? 0
            let dy = (fields["dy"] as? NSNumber)?.floatValue ?? 0
            flyCamera.look(dx: dx, dy: dy)
        default: return
        }
        scene.developmentCameraPose = flyCamera.pose
    }

    mutating func advanceCamera(elapsed: Double, scene: RenderScene?) {
        flyCamera.advance(elapsed: elapsed)
        (scene as? DevelopmentCameraScene)?.developmentCameraPose = flyCamera.pose
    }

    mutating func releaseCameraInput() { flyCamera.clearInput() }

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
