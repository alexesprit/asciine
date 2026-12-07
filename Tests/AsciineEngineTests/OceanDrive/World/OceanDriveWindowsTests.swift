import Testing

@testable import AsciineEngine

struct OceanDriveWindowsTests {
    @Test func roomIndicesFitTheRasterVertexAndFramesTrackChanges() {
        var keys: Set<UInt32> = []
        for index in 0..<200 {
            let hotel = OceanDriveWindows.key(index: index, isSkyline: false)
            let skyline = OceanDriveWindows.key(index: index, isSkyline: true)
            #expect(hotel != 0 && (hotel & OceanDriveWindows.skylineFlag) == 0)
            #expect(skyline != 0 && (skyline & OceanDriveWindows.skylineFlag) != 0)
            keys.insert(hotel)
            keys.insert(skyline)
        }
        var windows = OceanDriveWindows(keys: keys, seed: 7)
        #expect(keys.count == 400)
        let dark = windows.sample(time: 0, occupancy: 0)
        let evening = windows.sample(time: 0, occupancy: 1)
        #expect(dark.isLit(windows.index(for: 0)))
        #expect(dark.revision != evening.revision)
        #expect(evening.revision == windows.sample(time: 0.5, occupancy: 1).revision)
        for key in keys {
            let index = windows.index(for: key)
            #expect(Int(Float(index)) == index)
            #expect(!dark.isLit(index))
            #expect(evening.isLit(index) == OceanDriveWindows.isLit(key: key, seed: 7, time: 0, occupancy: 1))
        }
    }

    @Test func previouslyCollidingRoomsHaveIndependentState() {
        let cafe = OceanDriveWindows.key(index: 144)
        let tower = OceanDriveWindows.key(index: 162)
        var windows = OceanDriveWindows(keys: [cafe, tower], seed: 25)
        let a = windows.index(for: cafe), b = windows.index(for: tower)
        #expect(a != b)
        #expect(
            (0...600).contains { second in
                let frame = windows.sample(time: Float(second), occupancy: 1)
                return frame.isLit(a) != frame.isLit(b)
            })
    }

    @Test func zeroKeyRemainsAlwaysLit() {
        #expect(OceanDriveWindows.isLit(key: 0, seed: 7, time: 0, occupancy: 0))
        #expect(OceanDriveWindows.isLit(key: 0, seed: 7, time: 300, occupancy: 0.2))
    }

    @Test func fiveMinuteSimulationTogglesRoomsOffOnAndBackWithoutFlicker() {
        let occupancy = OceanDriveEnvironment(seconds: 0).windowOccupancy
        let keys = (0..<150).map { OceanDriveWindows.key(index: $0, isSkyline: false) }
        var turnedOff = 0
        var turnedOn = 0
        var multiToggle = 0
        var shortestHold = Int.max

        for key in keys {
            let initial = OceanDriveWindows.isLit(key: key, seed: 7, time: 0, occupancy: occupancy)
            var current = initial
            var transitions = 0
            var lastChange: Int?
            var sawOff = false
            var sawOn = false

            for second in 1...300 {
                let lit = OceanDriveWindows.isLit(key: key, seed: 7, time: Float(second), occupancy: occupancy)
                if lit != current {
                    if let previous = lastChange {
                        shortestHold = min(shortestHold, second - previous)
                    }
                    lastChange = second
                    transitions += 1
                    if lit { sawOn = true } else { sawOff = true }
                    current = lit
                }
            }
            if initial && sawOff { turnedOff += 1 }
            if !initial && sawOn { turnedOn += 1 }
            if transitions >= 2 { multiToggle += 1 }
        }

        #expect(turnedOff > 10)
        #expect(turnedOn > 10)
        #expect(multiToggle > 5)
        #expect(shortestHold >= 55)
    }

    @Test func occupancyTracksLateNightQuietAndEveningActivity() {
        let evening = OceanDriveEnvironment(seconds: 22 * 3600).windowOccupancy
        let lateNight = OceanDriveEnvironment(seconds: 3.75 * 3600).windowOccupancy
        let hotelKeys = (0..<300).map { OceanDriveWindows.key(index: $0, isSkyline: false) }
        let skylineKeys = (0..<300).map { OceanDriveWindows.key(index: $0, isSkyline: true) }

        let hotelEveningLit = hotelKeys.filter {
            OceanDriveWindows.isLit(key: $0, seed: 7, time: 0, occupancy: evening)
        }.count
        let hotelLateLit = hotelKeys.filter { OceanDriveWindows.isLit(key: $0, seed: 7, time: 0, occupancy: lateNight) }
            .count
        let skylineEveningLit = skylineKeys.filter {
            OceanDriveWindows.isLit(key: $0, seed: 7, time: 0, occupancy: evening)
        }.count

        #expect(hotelEveningLit > hotelLateLit * 2)
        #expect(hotelEveningLit > skylineEveningLit)
        #expect(hotelLateLit > 0)
    }
}
