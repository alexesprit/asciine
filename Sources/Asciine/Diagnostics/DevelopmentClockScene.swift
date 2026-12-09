protocol DevelopmentClockScene: AnyObject {
    var civilClock: SceneClock.Progress { get }
    func configureClock(frozen: Bool, speed: Float)
    func selectDiagnosticClock(_ clock: SceneClock, unfreezing: Bool, speed: Float)
}
