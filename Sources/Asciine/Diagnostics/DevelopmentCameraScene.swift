import Foundation
import simd

/// Scenes retain their authored camera and apply only this session's extrinsic override.
protocol DevelopmentCameraScene: RenderScene {
    var developmentCameraPose: CameraPose? { get set }
}

struct CameraPose: Equatable {
    var position, forward, up: V3

    init(position: V3, forward: V3, up: V3) {
        self.position = position
        self.forward = forward
        self.up = up
    }

    init(_ camera: Camera) {
        self.init(position: camera.pos, forward: camera.fwd, up: camera.up)
    }

    func applying(to camera: Camera) -> Camera {
        var camera = camera
        camera.pos = position
        if camera.fwd == forward && camera.up == up { return camera }
        camera.fwd = forward
        camera.up = up
        camera.right = norm(simd_cross(forward, up))
        return camera
    }

    func instruction(scene: SceneChoice) -> String {
        func vector(_ value: V3) -> String {
            let numbers = [value.x, value.y, value.z].map {
                String(format: "%.9g", locale: Locale(identifier: "en_US_POSIX"), Double($0))
            }
            return "SIMD3<Float>(\(numbers.joined(separator: ", ")))"
        }
        return """
            Update the authored default camera for scene `\(scene.rawValue)` to this absolute world-space pose.
            Preserve the scene's lens and viewport behavior. These are final values, independent of the starting pose.
            position: \(vector(position))
            forward: \(vector(forward))
            up: \(vector(up))
            """
    }
}

struct FlyCamera {
    private(set) var pose: CameraPose?
    var movement = V3.zero
    var fast = false

    mutating func start(from camera: Camera) {
        if pose == nil { pose = CameraPose(camera) }
        clearInput()
    }

    mutating func clearInput() {
        movement = .zero
        fast = false
    }

    mutating func reset() { self = FlyCamera() }

    mutating func look(dx: Float, dy: Float) {
        guard var pose, dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
        let yaw = atan2(pose.forward.x, -pose.forward.z) + dx * 0.003
        let pitch = clampf(asin(clampf(pose.forward.y, -1, 1)) - dy * 0.003, -.pi / 2 + 0.01, .pi / 2 - 0.01)
        pose.forward = V3(sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
        let right = V3(cos(yaw), 0, sin(yaw))
        pose.up = norm(simd_cross(right, pose.forward))
        self.pose = pose
    }

    mutating func advance(elapsed: Double) {
        guard var pose, elapsed.isFinite, movement != .zero else { return }
        let right = norm(simd_cross(pose.forward, pose.up))
        let direction = right * movement.x + V3(0, movement.y, 0) + pose.forward * movement.z
        pose.position += direction / max(simd_length(direction), 1) * Float(min(max(elapsed, 0), 0.1)) * (fast ? 8 : 2)
        self.pose = pose
    }
}
