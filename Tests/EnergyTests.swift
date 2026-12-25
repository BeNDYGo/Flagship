// swiftc Flagship/Flagship/{BatteryStatus,EnergySession}.swift Tests/EnergyTests.swift -o /tmp/flagship-energy-tests
import Foundation

@main
struct EnergyTests {
    static func main() throws {
        let old = EnergyCounters(nanojoules: 0, wakeups: 5000)
        let next = EnergyCounters(nanojoules: 0, wakeups: 5010)
        precondition(next.joules(since: nil, cpuSeconds: 42) == 0)
        precondition(abs(next.joules(since: old, cpuSeconds: 2) - 30.01) < 1e-9)
        precondition(next.joules(since: next, cpuSeconds: 0) == 0)
        precondition(old.joules(since: next, cpuSeconds: 0) == 0)
        let first = EnergyCounters(nanojoules: 1_000_000_000, wakeups: 0)
        let second = EnergyCounters(nanojoules: 3_000_000_000, wakeups: 100)
        precondition(second.joules(since: first, cpuSeconds: 2) == 2)
        precondition(first.joules(since: second, cpuSeconds: 2) == 0)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("energy-state.json")
        func read() throws -> EnergySession {
            try JSONDecoder().decode(EnergySession.self, from: Data(contentsOf: url))
        }
        for bad in ["{", #"{"buckets":[],"lastExternal":true}"#] {
            try Data(bad.utf8).write(to: url)
            let store = EnergyStore(url: url)
            store.load()
            store.save()
            let repaired = try read()
            precondition(!repaired.active && repaired.joulesByApp.isEmpty)
        }

        let store = EnergyStore(url: url)
        store.observe(level: 90, external: false, now: 100)
        store.add(1, for: "app")
        store.add(2, for: "app")
        store.add(1, for: "other")
        store.observe(level: 86, external: false, now: 100000)
        precondition(store.session.startedAt == 100)
        precondition(store.session.drain(forShare: 0.75) == 3)
        let before = try read()
        precondition(before.joulesByApp.isEmpty)
        store.save(force: false, uptime: ProcessInfo.processInfo.systemUptime + 301)
        let resumed = EnergyStore(url: url)
        resumed.load()
        precondition(resumed.session.joulesByApp["app"] == 3)
        resumed.observe(level: 86, external: true, now: 100001)
        resumed.add(500, for: "ac")
        let reset = try read()
        precondition(!reset.active && reset.joulesByApp.isEmpty && resumed.session.joulesByApp.isEmpty)
        resumed.observe(level: 95, external: false, now: 100002)
        precondition(resumed.session.startedAt == 100002 && resumed.session.batteryDrainPercent == 0)
        resumed.add(5, for: "new")
        resumed.save()
        let flushed = try read()
        precondition(flushed.joulesByApp == ["new": 5])

        resumed.observe(level: 90, external: false, now: 100100)
        try resumed.reset(batteryLevel: 90, now: 100200)
        let restarted = try read()
        precondition(restarted.startedAt == 100200 && restarted.batteryRefLevel == 90)
        precondition(restarted.batteryDrainPercent == 0 && restarted.joulesByApp.isEmpty)
        resumed.observe(level: 89, external: false, now: 100220)
        precondition(resumed.session.batteryDrainPercent == 1)
        try resumed.reset(batteryLevel: nil, now: 100230)
        let pluggedIn = try read()
        precondition(!pluggedIn.active && pluggedIn.batteryDrainPercent == 0)

        func message(_ percent: Int, _ charging: Bool, _ minutes: Int?) -> String {
            BatteryStatus(percent: percent, isLowBattery: false, onACPower: true,
                          isCharging: charging, estimatedMinutes: minutes).adapterMessage.title
        }
        precondition(message(50, true, 84) == "1h 24m")
        precondition(message(50, true, -1) == "Charging")
        precondition(message(100, false, nil) == "100%")
        precondition(message(80, false, nil) == "80%")
        print("Energy checks passed")
    }
}
