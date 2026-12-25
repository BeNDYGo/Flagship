import Foundation

/// Cumulative counters for one process. A missing reading starts a new baseline.
struct EnergyCounters {
    let nanojoules: UInt64
    let wakeups: UInt64?

    func joules(since previous: Self?, cpuSeconds: Double) -> Double {
        guard let previous else { return 0 }
        if nanojoules > 0 {
            guard previous.nanojoules > 0, nanojoules >= previous.nanojoules else { return 0 }
            return Double(nanojoules - previous.nanojoules) / 1e9
        }
        // Relative weights for machines without the kernel energy counter.
        var estimate = cpuSeconds * 15
        if let wakeups, let old = previous.wakeups, wakeups >= old {
            estimate += Double(wakeups - old) * 0.001
        }
        return estimate
    }
}

struct EnergySession: Codable {
    private(set) var startedAt: TimeInterval?
    private(set) var batteryRefLevel: Double?
    private(set) var batteryDrainPercent = 0.0
    private(set) var joulesByApp: [String: Double] = [:]

    var active: Bool { startedAt != nil }

    func drain(forShare share: Double) -> Double {
        batteryDrainPercent * share
    }

    mutating func observe(level: Double, external: Bool, now: TimeInterval) {
        if external {
            self = EnergySession()
        } else if let reference = batteryRefLevel {
            if reference - level >= 0.2 {
                batteryDrainPercent += reference - level
                batteryRefLevel = level
            } else if level > reference + 0.2 {
                batteryRefLevel = level
            }
        } else {
            startedAt = now
            batteryRefLevel = level
        }
    }

    mutating func add(_ joules: Double, for key: String) {
        guard active, joules > 0 else { return }
        joulesByApp[key, default: 0] += joules
    }
}

/// Owned exclusively by the process monitor queue.
final class EnergyStore {
    private let url: URL
    private(set) var session = EnergySession()
    private var dirty = false
    private var lastAttempt = ProcessInfo.processInfo.systemUptime
    private var needsRead = true

    init(url: URL) {
        self.url = url
    }

    func load() {
        guard needsRead else { return }
        do {
            let data = try Data(contentsOf: url)
            let saved = try JSONDecoder().decode(EnergySession.self, from: data)
            guard saved.active == (saved.batteryRefLevel != nil),
                  (0...100).contains(saved.batteryRefLevel ?? 0),
                  (saved.startedAt ?? 0) >= 0,
                  saved.active || (saved.joulesByApp.isEmpty && saved.batteryDrainPercent == 0),
                  saved.batteryDrainPercent >= 0,
                  saved.joulesByApp.values.allSatisfy({ $0 >= 0 }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            session = saved
        } catch CocoaError.fileReadNoSuchFile {
            // No prior session.
        } catch is DecodingError, CocoaError.fileReadCorruptFile {
            // The old minute-bucket format and malformed files start fresh.
            dirty = true
        } catch {
            NSLog("Flagship: cannot read energy state: %@", error.localizedDescription)
            return
        }
        needsRead = false
    }

    func observe(level: Double, external: Bool, now: TimeInterval) {
        load()
        guard !needsRead else { return }
        let wasActive = session.active
        let reference = session.batteryRefLevel
        session.observe(level: level, external: external, now: now)
        if reference != session.batteryRefLevel { dirty = true }
        save(force: wasActive != session.active)
    }

    func add(_ joules: Double, for key: String) {
        guard session.active, joules > 0 else { return }
        session.add(joules, for: key)
        dirty = true
    }

    func reset(batteryLevel: Double?, now: TimeInterval) throws {
        var fresh = EnergySession()
        if let batteryLevel {
            fresh.observe(level: batteryLevel, external: false, now: now)
        }
        try write(fresh)
        session = fresh
        needsRead = false
        dirty = false
        lastAttempt = ProcessInfo.processInfo.systemUptime
    }

    private func write(_ state: EnergySession) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }

    func save(force: Bool = true, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard dirty, !needsRead, force || uptime - lastAttempt >= 300 else { return }
        lastAttempt = uptime
        do {
            try write(session)
            dirty = false
        } catch {
            NSLog("Flagship: cannot save energy state: %@", error.localizedDescription)
        }
    }
}
