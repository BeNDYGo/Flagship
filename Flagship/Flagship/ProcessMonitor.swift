import Cocoa
import Darwin
import Security

public enum ProcessCategory: Int, CaseIterable {
    case cpu = 0
    case memory = 1
    case energy = 2

    public var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "RAM"
        case .energy: return "Energy"
        }
    }
}

public struct ProcessDisplayItem {
    public let pid: pid_t
    public let name: String
    public let icon: NSImage?
    public let helperCount: Int

    /// Fraction for the gauge bar (0.0 ... 1.0)
    public let fraction: Double

    /// Formatted primary value string (e.g. "12.5%", "2.1 GB", "3.4 W")
    public let formattedValue: String

    public let normalizedCpuPercent: Double
    public let memoryBytes: UInt64
    public let energyScore: Double
    public let isWatts: Bool

    /// Energy tab only: battery drain attributed to this item, in % per hour (drives gauge color)
    public var energyRatePerHour: Double = 0.0
}

public struct TopProcessesSnapshot {
    public let cpu: [ProcessDisplayItem]
    public let memory: [ProcessDisplayItem]
    public let energy: [ProcessDisplayItem]

    /// Minutes since the Mac was unplugged; non-nil only when "since unplug" mode drives the energy window.
    public var energySinceUnplugMinutes: Int? = nil

    public static let empty = TopProcessesSnapshot(cpu: [], memory: [], energy: [])
}

final class ProcessMonitor {
    private static let topProcessLimit = 10
    var onUpdate: ((TopProcessesSnapshot) -> Void)?

    private let queue = DispatchQueue(label: "flagship.process-monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var warmUpTimer: DispatchSourceTimer?
    private let ownPid = getpid()
    private let logicalCores: Double = max(1.0, Double(ProcessInfo.processInfo.activeProcessorCount))
    private let totalRamBytes: Double = max(1.0, Double(ProcessInfo.processInfo.physicalMemory))

    private var timebase = mach_timebase_info_data_t()
    private var prevCpuSamples = [pid_t: (totalTicks: UInt64, time: TimeInterval)]()
    private var prevEnergyByPid = [pid_t: UInt64]()

    private struct MinuteBucket: Codable {
        var minuteIndex: Int64
        var joulesByApp: [String: Double]
        var batteryDrainPercent: Double = 0.0
    }
    private var energyBuckets: [MinuteBucket] = []

    private struct TrackedAppMeta {
        let name: String
        let appPath: String?
        let primaryPid: pid_t
    }
    private var trackedAppsMeta = [String: TrackedAppMeta]()

    private var isMenuOpen = false
    private var backgroundTimer: DispatchSourceTimer?

    private struct ResolvedMeta {
        let mainKey: String
        let displayName: String
        let appPath: String?

        static let system = ResolvedMeta(mainKey: "system:macos", displayName: "macOS System", appPath: "system:macos")
        static let simulator = ResolvedMeta(mainKey: "runtime:coresimulator", displayName: "Simulator", appPath: "runtime:coresimulator")
        static let unattributed = ResolvedMeta(mainKey: "legacy:unattributed", displayName: "Unattributed", appPath: nil)
    }
    private var iconCache = [String: NSImage]()
    private var associatedApps = [String: Set<String>]()
    private var associationRefreshTime: TimeInterval = 0

    // Private libSystem API: load dynamically so older/future macOS versions can
    // keep using bundle/path grouping if the symbol is unavailable.
    private static let systemResponsiblePID: ((pid_t) -> pid_t)? = {
        let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let symbol = dlsym(defaultHandle, "responsibility_get_pid_responsible_for_pid") else { return nil }
        typealias ResponsiblePIDFunction = @convention(c) (pid_t) -> pid_t
        let function = unsafeBitCast(symbol, to: ResponsiblePIDFunction.self)
        return { function($0) }
    }()
    private let responsiblePID: ((pid_t) -> pid_t)?

    init(responsiblePID: ((pid_t) -> pid_t)? = ProcessMonitor.systemResponsiblePID) {
        self.responsiblePID = responsiblePID
        mach_timebase_info(&timebase)
        loadPersistedState()
    }

    // MARK: - Persistence (energy buckets + unplug session)

    private struct PersistedState: Codable {
        var buckets: [MinuteBucket]
        var sessionStartMinute: Int64?
        var lastExternal: Bool?
        var batteryRefLevel: Double?
    }

    private var sessionStartMinute: Int64?
    private var lastExternal: Bool?
    private var lastSavedMinute: Int64 = 0

    private lazy var stateURL: URL? = {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = dir.appendingPathComponent("Flagship", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("energy-state.json")
    }()

    private func loadPersistedState() {
        guard let url = stateURL,
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        energyBuckets = state.buckets
        sessionStartMinute = state.sessionStartMinute
        lastExternal = state.lastExternal
        batteryRefLevel = state.batteryRefLevel
    }

    private func savePersistedState() {
        guard let url = stateURL else { return }
        let state = PersistedState(buckets: energyBuckets, sessionStartMinute: sessionStartMinute,
                                   lastExternal: lastExternal, batteryRefLevel: batteryRefLevel)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self = self else { return }
            _ = self.sampleRawCandidates()
            self.scheduleBackgroundTimer()
        }
    }

    func menuWillOpen() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.isMenuOpen = true
            self.stopBackgroundTimer()

            // 1. Immediately emit current snapshot from accumulated background history
            self.publishSample()

            // 2. Fast warm-up at 350ms to establish fresh CPU rate
            self.warmUpTimer?.cancel()
            let warmUp = DispatchSource.makeTimerSource(queue: self.queue)
            warmUp.schedule(deadline: .now() + .milliseconds(350))
            warmUp.setEventHandler { [weak self] in
                guard let self = self, self.isMenuOpen else { return }
                self.publishSample()
                self.warmUpTimer = nil
            }
            self.warmUpTimer = warmUp
            warmUp.resume()

            // 3. Repeating 1.0s foreground timer in sync with UI
            self.startForegroundTimer()
        }
    }

    func menuDidClose() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.isMenuOpen = false
            self.stopForegroundTimer()
            self.warmUpTimer?.cancel()
            self.warmUpTimer = nil
            self.scheduleBackgroundTimer()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.isMenuOpen = false
            self.stopForegroundTimer()
            self.stopBackgroundTimer()
            self.warmUpTimer?.cancel()
            self.warmUpTimer = nil
            self.prevCpuSamples.removeAll(keepingCapacity: true)
            self.prevEnergyByPid.removeAll(keepingCapacity: true)
            self.savePersistedState()
        }
    }

    private func startForegroundTimer() {
        stopForegroundTimer()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            self?.publishSample()
        }
        self.timer = timer
        timer.resume()
    }

    private func stopForegroundTimer() {
        timer?.cancel()
        timer = nil
    }

    private func scheduleBackgroundTimer() {
        stopBackgroundTimer()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        // Background sample every 15 seconds with 1000ms leeway for battery efficiency
        timer.schedule(deadline: .now() + .seconds(15), repeating: .seconds(15), leeway: .milliseconds(1000))
        timer.setEventHandler { [weak self] in
            guard let self = self, !self.isMenuOpen else { return }
            _ = self.sampleRawCandidates()
        }
        self.backgroundTimer = timer
        timer.resume()
    }

    private func stopBackgroundTimer() {
        backgroundTimer?.cancel()
        backgroundTimer = nil
    }

    private func publishSample() {
        let snapshot = sampleSnapshot()
        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?(snapshot)
        }
    }

    private struct RawCandidate {
        let pid: pid_t
        let meta: ResolvedMeta
        let normalizedCpuPercent: Double
        let memoryBytes: UInt64
        let powerWatts: Double
        let energyScore: Double
        let hasEnergyNj: Bool
    }

    private func sampleRawCandidates() -> [RawCandidate] {
        // Sample all processes, including agents and daemons.
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(MemoryLayout<pid_t>.size * pids.count))
        guard bytes > 0 else { return [] }
        let count = min(Int(bytes) / MemoryLayout<pid_t>.size, pids.count)
        let now = Date.timeIntervalSinceReferenceDate

        updateBatteryDrain(now: now)
        refreshAssociatedApps(now: now)
        let processApps = runningAppPaths()
        let coalitionApps = appsByCoalition(processApps)

        var candidates: [RawCandidate] = []
        candidates.reserveCapacity(count)
        var activePids = Set<pid_t>()
        activePids.reserveCapacity(count)

        for i in 0..<count {
            let pid = pids[i]
            if pid <= 0 || pid == ownPid { continue }
            activePids.insert(pid)

            var taskInfo = proc_taskallinfo()
            let size = Int32(MemoryLayout<proc_taskallinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskInfo, size) > 0 else {
                // Some processes expose energy without task information.
                var ru = rusage_info_v6()
                let res = proc_pid_rusage(pid, RUSAGE_INFO_V6, withUnsafeMutablePointer(to: &ru) {
                    UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self)
                })
                if res == 0 && ru.ri_energy_nj > 0 {
                    if let prev = prevEnergyByPid[pid], ru.ri_energy_nj >= prev {
                        let meta = resolveMeta(for: pid, appPaths: processApps, coalitionApps: coalitionApps)
                        let key = meta.mainKey
                        trackedAppsMeta[key] = TrackedAppMeta(name: meta.displayName, appPath: meta.appPath, primaryPid: pid)
                        addEnergy(Double(ru.ri_energy_nj - prev) / 1_000_000_000.0, key: key, now: now)
                    }
                    prevEnergyByPid[pid] = ru.ri_energy_nj
                }
                continue
            }

            let totalTicks = taskInfo.ptinfo.pti_total_user + taskInfo.ptinfo.pti_total_system

            // 1. CPU calculation: only accept deltas under 2.5s to avoid stale burst artifacts
            var rawCpuPercent = 0.0
            if let prev = prevCpuSamples[pid] {
                let wallNs = (now - prev.time) * 1_000_000_000.0
                if wallNs > 0 && wallNs < 2_500_000_000.0 && totalTicks >= prev.totalTicks {
                    let deltaTicks = totalTicks - prev.totalTicks
                    let deltaNs = Double(deltaTicks) * Double(timebase.numer) / Double(max(1, timebase.denom))
                    rawCpuPercent = (deltaNs / wallNs) * 100.0
                }
            }
            prevCpuSamples[pid] = (totalTicks, now)

            let normalizedCpuPercent = min(100.0, max(0.0, rawCpuPercent / logicalCores))

            // 2. Memory: Physical footprint via rusage_info_v6
            var rusage = rusage_info_v6()
            let rusageRes = proc_pid_rusage(pid, RUSAGE_INFO_V6, withUnsafeMutablePointer(to: &rusage) {
                UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self)
            })

            let memoryBytes: UInt64
            if rusageRes == 0 && rusage.ri_phys_footprint > 0 {
                memoryBytes = rusage.ri_phys_footprint
            } else {
                memoryBytes = taskInfo.ptinfo.pti_resident_size
            }

            // 3. Energy: Track per-app deltas in time buckets
            var hasEnergyNj = false
            var deltaJoules = 0.0

            let meta = resolveMeta(for: pid, parent: pid_t(taskInfo.pbsd.pbi_ppid),
                                   appPaths: processApps, coalitionApps: coalitionApps)
            trackedAppsMeta[meta.mainKey] = TrackedAppMeta(name: meta.displayName, appPath: meta.appPath, primaryPid: pid)

            if rusageRes == 0 && rusage.ri_energy_nj > 0 {
                hasEnergyNj = true
                let currentEnergy = rusage.ri_energy_nj
                if let prev = prevEnergyByPid[pid] {
                    if currentEnergy >= prev {
                        deltaJoules = Double(currentEnergy - prev) / 1_000_000_000.0
                    }
                }
                prevEnergyByPid[pid] = currentEnergy
            } else {
                // Intel fallback: estimate proportional energy from CPU ticks and wakeups
                let wakeups = Double(rusage.ri_pkg_idle_wkups + rusage.ri_interrupt_wkups)
                if let prev = prevCpuSamples[pid], totalTicks >= prev.totalTicks {
                    let deltaTicks = totalTicks - prev.totalTicks
                    let deltaNs = Double(deltaTicks) * Double(timebase.numer) / Double(max(1, timebase.denom))
                    deltaJoules = (deltaNs / 1_000_000_000.0) * 15.0 + (wakeups * 0.001)
                }
            }

            if deltaJoules > 0.0 {
                addEnergy(deltaJoules, key: meta.mainKey, now: now)
            }

            candidates.append(RawCandidate(
                pid: pid,
                meta: meta,
                normalizedCpuPercent: normalizedCpuPercent,
                memoryBytes: memoryBytes,
                powerWatts: 0.0,
                energyScore: deltaJoules,
                hasEnergyNj: hasEnergyNj
            ))
        }

        prevCpuSamples = prevCpuSamples.filter { activePids.contains($0.key) }
        prevEnergyByPid = prevEnergyByPid.filter { activePids.contains($0.key) }

        let minuteIndex = Int64(now / 60.0)
        let cutoffMinute = minuteIndex - 1440 // 24 hours retention
        energyBuckets.removeAll { $0.minuteIndex < cutoffMinute }

        if minuteIndex != lastSavedMinute {
            lastSavedMinute = minuteIndex
            savePersistedState()
        }

        return candidates
    }

    private func currentBucket(now: TimeInterval) -> Int {
        let minuteIndex = Int64(now / 60.0)
        if let lastIdx = energyBuckets.indices.last, energyBuckets[lastIdx].minuteIndex == minuteIndex {
            return lastIdx
        }
        energyBuckets.append(MinuteBucket(minuteIndex: minuteIndex, joulesByApp: [:]))
        return energyBuckets.count - 1
    }

    private func addEnergy(_ joules: Double, key: String, now: TimeInterval) {
        guard joules > 0 else { return }
        let idx = currentBucket(now: now)
        energyBuckets[idx].joulesByApp[key, default: 0.0] += joules
    }

    private var batteryRefLevel: Double?

    /// Battery level in percent (fractional, from raw capacity) and whether external power is connected.
    private func readBatteryLevel() -> (level: Double, external: Bool)? {
        let entry = IOServiceGetMatchingService(mach_port_t(0), IOServiceMatching("AppleSmartBattery"))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        let external = (dict["ExternalConnected"] as? Bool) ?? false
        if let cur = dict["AppleRawCurrentCapacity"] as? Double,
           let max = dict["AppleRawMaxCapacity"] as? Double, max > 0 {
            return (cur / max * 100.0, external)
        }
        if let cur = dict["CurrentCapacity"] as? Double { return (cur, external) }
        return nil
    }

    /// Accumulates real battery discharge (in %) into the current minute bucket.
    private func updateBatteryDrain(now: TimeInterval) {
        guard let (level, external) = readBatteryLevel() else { return }
        let nowMinute = Int64(now / 60.0)
        if let was = lastExternal {
            if was && !external { sessionStartMinute = nowMinute }
        } else if !external && sessionStartMinute == nil {
            sessionStartMinute = nowMinute
        }
        lastExternal = external
        guard let ref = batteryRefLevel else { batteryRefLevel = level; return }
        if external {
            batteryRefLevel = level
        } else if ref - level >= 0.2 {
            let idx = currentBucket(now: now)
            energyBuckets[idx].batteryDrainPercent += ref - level
            batteryRefLevel = level
        } else if level > ref + 0.2 {
            batteryRefLevel = level
        }
    }

    private func sampleSnapshot() -> TopProcessesSnapshot {
        let candidates = sampleRawCandidates()
        guard !candidates.isEmpty else { return .empty }

        struct AggregatedProcess {
            var primaryPid: pid_t
            var name: String
            var appPath: String?
            var helperCount: Int
            var maxCandidateCpu: Double
            var normalizedCpuPercent: Double
            var memoryBytes: UInt64
            var powerWatts: Double
            var energyScore: Double
            var hasEnergyNj: Bool
        }

        var aggregated: [String: AggregatedProcess] = [:]
        aggregated.reserveCapacity(candidates.count)

        for candidate in candidates {
            let meta = candidate.meta
            if var existing = aggregated[meta.mainKey] {
                existing.helperCount += 1
                if candidate.normalizedCpuPercent > existing.maxCandidateCpu {
                    existing.maxCandidateCpu = candidate.normalizedCpuPercent
                    existing.primaryPid = candidate.pid
                }
                existing.normalizedCpuPercent += candidate.normalizedCpuPercent
                existing.memoryBytes += candidate.memoryBytes
                existing.powerWatts += candidate.powerWatts
                existing.energyScore += candidate.energyScore
                aggregated[meta.mainKey] = existing
            } else {
                aggregated[meta.mainKey] = AggregatedProcess(
                    primaryPid: candidate.pid,
                    name: meta.displayName,
                    appPath: meta.appPath,
                    helperCount: 1,
                    maxCandidateCpu: candidate.normalizedCpuPercent,
                    normalizedCpuPercent: candidate.normalizedCpuPercent,
                    memoryBytes: candidate.memoryBytes,
                    powerWatts: candidate.powerWatts,
                    energyScore: candidate.energyScore,
                    hasEnergyNj: candidate.hasEnergyNj
                )
            }
        }

        let allAggregated = Array(aggregated.values)

        // Top 10 CPU
        let topCpu = allAggregated
            .sorted { $0.normalizedCpuPercent > $1.normalizedCpuPercent }
            .prefix(Self.topProcessLimit)
            .map { item -> ProcessDisplayItem in
                let fraction = min(1.0, max(0.01, item.normalizedCpuPercent / 100.0))
                let text = String(format: "%.1f%%", item.normalizedCpuPercent)
                let name: String
                if item.appPath == "system:macos" || item.name == "macOS System" {
                    name = "macOS System"
                } else if item.helperCount > 1 {
                    name = "\(item.name) (\(item.helperCount))"
                } else {
                    name = item.name
                }
                let icon = self.cachedIcon(for: item.appPath)
                return ProcessDisplayItem(
                    pid: item.primaryPid,
                    name: name,
                    icon: icon,
                    helperCount: item.helperCount,
                    fraction: fraction,
                    formattedValue: text,
                    normalizedCpuPercent: item.normalizedCpuPercent,
                    memoryBytes: item.memoryBytes,
                    energyScore: item.energyScore,
                    isWatts: item.hasEnergyNj
                )
            }

        // Top 10 RAM
        let topRam = allAggregated
            .sorted { $0.memoryBytes > $1.memoryBytes }
            .prefix(Self.topProcessLimit)
            .map { item -> ProcessDisplayItem in
                let fraction = min(1.0, max(0.01, Double(item.memoryBytes) / self.totalRamBytes))
                let text: String
                let gb = Double(item.memoryBytes) / 1_073_741_824.0
                if gb >= 1.0 {
                    text = String(format: "%.1f GB", gb)
                } else {
                    let mb = Double(item.memoryBytes) / 1_048_576.0
                    text = String(format: "%.0f MB", max(1.0, mb))
                }
                let name: String
                if item.appPath == "system:macos" || item.name == "macOS System" {
                    name = "macOS System"
                } else if item.helperCount > 1 {
                    name = "\(item.name) (\(item.helperCount))"
                } else {
                    name = item.name
                }
                let icon = self.cachedIcon(for: item.appPath)
                return ProcessDisplayItem(
                    pid: item.primaryPid,
                    name: name,
                    icon: icon,
                    helperCount: item.helperCount,
                    fraction: fraction,
                    formattedValue: text,
                    normalizedCpuPercent: item.normalizedCpuPercent,
                    memoryBytes: item.memoryBytes,
                    energyScore: item.energyScore,
                    isWatts: item.hasEnergyNj
                )
            }

        // Top 10 Energy: accumulated share (% of total energy) over the selected window (30m ... 10h)
        let windowSeconds = Preferences.shared.energyAveragingWindow
        let windowMinutes = max(1, Int64(ceil(Double(windowSeconds) / 60.0)))
        let currentMinute = Int64(Date.timeIntervalSinceReferenceDate / 60.0)
        let sinceUnplug = Preferences.shared.energySinceUnplug
        let startMinute: Int64
        if sinceUnplug, let session = sessionStartMinute {
            startMinute = session
        } else {
            startMinute = currentMinute - windowMinutes
        }
        let effectiveWindowMinutes = max(1, currentMinute - startMinute)

        var appJoulesMap: [String: Double] = [:]
        var totalWindowJoules: Double = 0.0
        var windowDrainPercent: Double = 0.0
        var firstMinuteInWindow: Int64 = currentMinute

        for bucket in energyBuckets where bucket.minuteIndex >= startMinute {
            firstMinuteInWindow = min(firstMinuteInWindow, bucket.minuteIndex)
            windowDrainPercent += bucket.batteryDrainPercent
            for (appKey, joules) in bucket.joulesByApp {
                let displayKey = historicalGroup(for: appKey)?.mainKey ?? appKey
                appJoulesMap[displayKey, default: 0.0] += joules
                totalWindowJoules += joules
            }
        }

        let sortedEnergyApps = appJoulesMap.sorted { $0.value > $1.value }
        let topEnergy: [ProcessDisplayItem]

        let batteryJoulesPerPercent = self.batteryJoulesPerPercent
        if !sortedEnergyApps.isEmpty && totalWindowJoules > 0.0001 {
            // Measured per-process energy covers only a fraction of real consumption (CPU side),
            // so scale it to the actual battery discharge observed in the window.
            // Without observed discharge (e.g. on AC) fall back to the raw joule estimate.
            // Effective observed duration (the app may have run for less than the window), at least 5 min
            let observedHours = Double(max(5, min(effectiveWindowMinutes, currentMinute - firstMinuteInWindow + 1))) / 60.0
            let scale = windowDrainPercent > 0 ? windowDrainPercent / totalWindowJoules : 1.0 / batteryJoulesPerPercent
            topEnergy = sortedEnergyApps.prefix(Self.topProcessLimit).map { (appKey, joules) in
                let batteryPoints = joules * scale
                // Gauge = share of total battery drain in the window (not relative to the leader)
                let fraction = min(1.0, max(0.02, joules / max(0.0001, totalWindowJoules)))
                let text: String
                if batteryPoints >= 10.0 {
                    text = String(format: "%.0f%%", batteryPoints)
                } else if batteryPoints >= 0.1 {
                    text = String(format: "%.1f%%", batteryPoints)
                } else {
                    text = "< 0.1%"
                }

                let isSystem = (appKey == "system:macos")
                let liveItem = aggregated[appKey]
                let meta = self.trackedAppsMeta[appKey]

                let baseName: String
                if isSystem {
                    baseName = "macOS System"
                } else {
                    let fallbackName = appKey.hasPrefix("/") ? URL(fileURLWithPath: appKey).deletingPathExtension().lastPathComponent : appKey
                    let groupName = historicalGroup(for: appKey)?.displayName
                    let rawName = liveItem?.name ?? meta?.name ?? groupName ?? (appKey.starts(with: "pid:") ? "Process" : fallbackName)
                    let helperCount = liveItem?.helperCount ?? 1
                    baseName = helperCount > 1 ? "\(rawName) (\(helperCount))" : rawName
                }

                let savedAppPath = appKey.hasPrefix("/") && findRootAppBundle(in: appKey) == appKey ? appKey : nil
                let appPath = liveItem?.appPath ?? meta?.appPath ?? historicalGroup(for: appKey)?.appPath ?? savedAppPath
                let icon = self.cachedIcon(for: appPath)
                let pid = liveItem?.primaryPid ?? meta?.primaryPid ?? 0
                let helperCount = isSystem ? 1 : (liveItem?.helperCount ?? 1)

                return ProcessDisplayItem(
                    pid: pid,
                    name: baseName,
                    icon: icon,
                    helperCount: helperCount,
                    fraction: fraction,
                    formattedValue: text,
                    normalizedCpuPercent: liveItem?.normalizedCpuPercent ?? 0.0,
                    memoryBytes: liveItem?.memoryBytes ?? 0,
                    energyScore: joules,
                    isWatts: false,
                    energyRatePerHour: batteryPoints / observedHours
                )
            }
        } else {
            // Warm-up / initial launch: show active apps with 0% until deltas accumulate
            topEnergy = allAggregated
                .sorted { $0.normalizedCpuPercent > $1.normalizedCpuPercent }
                .prefix(Self.topProcessLimit)
                .map { item in
                    let name = (item.appPath == "system:macos" || item.name == "macOS System") ? "macOS System" : item.name
                    return ProcessDisplayItem(
                        pid: item.primaryPid,
                        name: name,
                        icon: self.cachedIcon(for: item.appPath),
                        helperCount: item.helperCount,
                        fraction: 0.02,
                        formattedValue: "0%",
                        normalizedCpuPercent: item.normalizedCpuPercent,
                        memoryBytes: item.memoryBytes,
                        energyScore: 0.0,
                        isWatts: false
                    )
                }
        }

        var result = TopProcessesSnapshot(
            cpu: Array(topCpu),
            memory: Array(topRam),
            energy: Array(topEnergy)
        )
        if sinceUnplug, sessionStartMinute != nil {
            result.energySinceUnplugMinutes = Int(effectiveWindowMinutes)
        }
        return result
    }

    private func executablePath(for pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private func appMeta(at path: String) -> ResolvedMeta {
        ResolvedMeta(mainKey: path, displayName: appName(at: path), appPath: path)
    }

    private func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private struct ResourceCoalitions {
        private static let infoFlavor: Int32 = 20 // PROC_PIDCOALITIONINFO
        let resource: UInt64
        let jetsam: UInt64

        init?(pid: pid_t) {
            // XNU's PROC_PIDCOALITIONINFO contains two IDs and three reserved UInt64s.
            var info = [UInt64](repeating: 0, count: 5)
            let size = Int32(info.count * MemoryLayout<UInt64>.stride)
            guard proc_pidinfo(pid, Self.infoFlavor, 0, &info, size) == size else { return nil }
            resource = info[0]
            jetsam = info[1]
        }
    }

    private func runningAppPaths() -> [pid_t: String] {
        var result = [pid_t: String]()
        for app in NSWorkspace.shared.runningApplications {
            guard let path = app.bundleURL?.path,
                  let bundle = applicationBundle(in: path) else { continue }
            result[app.processIdentifier] = bundle
        }
        return result
    }

    private func appsByCoalition(_ appPaths: [pid_t: String]) -> [UInt64: Set<String>] {
        var result = [UInt64: Set<String>]()
        for (pid, path) in appPaths {
            guard let groups = ResourceCoalitions(pid: pid) else { continue }
            for id in [groups.resource, groups.jetsam] where id > 1 {
                result[id, default: []].insert(path)
            }
        }
        return result
    }

    private func resolveMeta(for pid: pid_t, parent: pid_t? = nil, appPaths: [pid_t: String],
                             coalitionApps: [UInt64: Set<String>]) -> ResolvedMeta {
        let path = executablePath(for: pid)
        if let path = path, isSimulatorPath(path) { return .simulator }
        if let app = path.flatMap(applicationBundle(in:)) ?? appPaths[pid] {
            return appMeta(at: app)
        }
        if let path = path, let owners = associatedApps[URL(fileURLWithPath: path).resolvingSymlinksInPath().path] {
            if owners.count == 1, let app = owners.first {
                return appMeta(at: app)
            }
            return standaloneMeta(for: pid, path: path)
        }

        // A coalition can link an extension to its application even when the
        // extension's responsible PID is itself and launchd is its parent.
        if let groups = ResourceCoalitions(pid: pid) {
            for id in [groups.resource, groups.jetsam] {
                guard let apps = coalitionApps[id] else { continue }
                if apps.count == 1, let app = apps.first { return appMeta(at: app) }
                return standaloneMeta(for: pid, path: path)
            }
        }

        // XPC services are often children of launchd. Follow both the responsible
        // process and the parent chain, but never cross the host launchd boundary.
        var pending = [pid]
        var visited = Set<pid_t>()
        var index = 0
        while index < pending.count && index < 64 {
            let current = pending[index]
            index += 1
            guard current > 1, visited.insert(current).inserted else { continue }
            if current != pid {
                let ownerPath = executablePath(for: current)
                if let path = ownerPath, isSimulatorPath(path) { return .simulator }
                if let app = ownerPath.flatMap(applicationBundle(in:)) ?? appPaths[current] {
                    return appMeta(at: app)
                }
            }
            if let owner = responsiblePID?(current), owner > 1, owner != current {
                pending.append(owner)
            }
            let parent = (current == pid ? parent : nil) ?? parentPID(of: current)
            if let parent = parent, parent > 1, parent != current {
                pending.append(parent)
            }
        }

        return standaloneMeta(for: pid, path: path)
    }

    private func standaloneMeta(for pid: pid_t, path: String?) -> ResolvedMeta {
        if let path = path {
            if isSystemServicePath(path) { return .system }
            return ResolvedMeta(mainKey: path, displayName: URL(fileURLWithPath: path).lastPathComponent, appPath: nil)
        }
        return ResolvedMeta(mainKey: "pid:\(pid)", displayName: "PID \(pid)", appPath: nil)
    }

    private func isSimulatorPath(_ path: String) -> Bool {
        path.contains(".simruntime/Contents/Resources/RuntimeRoot/")
            || path.contains("/Library/Developer/CoreSimulator/Devices/")
            || path.contains("/Library/Developer/XCTestDevices/")
            || path.hasPrefix("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/")
            || path.contains("/Contents/Developer/Library/PrivateFrameworks/CoreSimulator.framework/")
    }

    private func isSystemServicePath(_ path: String) -> Bool {
        path.hasPrefix("/System/Library/")
            || (path.hasPrefix("/System/Volumes/Preboot/Cryptexes/OS/") && path.contains("/System/Library/"))
            || path.hasPrefix("/usr/libexec/")
            || path.hasPrefix("/usr/sbin/")
            || path.hasPrefix("/Library/Apple/")
    }

    private func historicalGroup(for key: String) -> ResolvedMeta? {
        if key == ResolvedMeta.simulator.mainKey || isSimulatorPath(key) { return .simulator }
        if key == ResolvedMeta.system.mainKey || isSystemServicePath(key) { return .system }
        if key == ResolvedMeta.unattributed.mainKey || key == "/private/var/run/com.app" { return .unattributed }
        return nil
    }

    private func applicationBundle(in path: String) -> String? {
        guard !isSystemServicePath(path), !isSimulatorPath(path) else { return nil }
        return findRootAppBundle(in: path)
    }

    // Legacy launchd jobs can declare the app they belong to. A matching team
    // signature is required, as in the system Login Items association.
    private func refreshAssociatedApps(now: TimeInterval) {
        guard now - associationRefreshTime >= 60 else { return }
        associationRefreshTime = now
        let directories = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchDaemons")
        ]
        var result = [String: Set<String>]()
        var ambiguousExecutables = Set<String>()
        for directory in directories {
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: file),
                      let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                      let identifiers = plist["AssociatedBundleIdentifiers"] as? [String],
                      let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first,
                      program.hasPrefix("/") else { continue }
                let executable = URL(fileURLWithPath: program).resolvingSymlinksInPath()
                if identifiers.count != 1 {
                    ambiguousExecutables.insert(executable.path)
                    continue
                }
                guard let executableTeam = signingTeam(at: executable) else { continue }
                for identifier in identifiers {
                    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
                          signingTeam(at: app) == executableTeam else { continue }
                    result[executable.path, default: []].insert(app.standardizedFileURL.path)
                }
            }
        }
        for executable in ambiguousExecutables {
            result[executable] = []
        }
        associatedApps = result
    }

    private func signingTeam(at url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code = code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any] else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private lazy var batteryJoulesPerPercent: Double = {
        detectBatteryJoulesPerPercent()
    }()

    private func detectBatteryJoulesPerPercent() -> Double {
        let entry = IOServiceGetMatchingService(mach_port_t(0), IOServiceMatching("AppleSmartBattery"))
        guard entry != 0 else { return 1878.0 }
        defer { IOObjectRelease(entry) }

        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = props?.takeRetainedValue() as? [String: Any] else {
            return 1878.0
        }

        let voltage = (dict["Voltage"] as? Double) ?? 11500.0
        let batteryData = dict["BatteryData"] as? [String: Any]
        let rawMaxCap = (batteryData?["AppleRawMaxCapacity"] as? Double) ?? (dict["AppleRawMaxCapacity"] as? Double) ?? 4500.0

        let totalJoules = (rawMaxCap * voltage / 1_000_000.0) * 3600.0
        if totalJoules > 30_000 {
            return totalJoules / 100.0
        }
        return 1878.0
    }

    private func findRootAppBundle(in path: String) -> String? {
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        var app: String?
        for component in URL(fileURLWithPath: path).pathComponents.dropFirst() {
            let parent = current
            current.appendPathComponent(component)
            let name = component.lowercased()
            // A running app may have been renamed by its updater (e.g. Foo.app.old).
            guard name.hasSuffix(".app") || name.contains(".app."),
                  let bundle = Bundle(url: current),
                  bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL" else { continue }
            if app == nil || parent.lastPathComponent == "Applications" {
                app = current.path
            }
        }
        return app
    }

    private func appName(at path: String) -> String {
        let bundle = Bundle(path: path)
        return bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private func cachedIcon(for appPath: String?) -> NSImage? {
        guard let appPath = appPath else {
            return defaultCliIcon()
        }
        if appPath == ResolvedMeta.simulator.appPath {
            return NSImage(systemSymbolName: "iphone", accessibilityDescription: "Simulator")
        }
        if appPath == "system:macos" {
            if let icon = iconCache["system:macos"] {
                return icon
            }
            if #available(macOS 11.0, *) {
                if let apple = NSImage(systemSymbolName: "apple.logo", accessibilityDescription: "macOS System") {
                    iconCache["system:macos"] = apple
                    return apple
                }
            }
            let icon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
            iconCache["system:macos"] = icon
            return icon
        }
        if let icon = iconCache[appPath] {
            return icon
        }
        let icon = NSWorkspace.shared.icon(forFile: appPath)
        if iconCache.count < 100 {
            iconCache[appPath] = icon
        }
        return icon
    }

    private func defaultCliIcon() -> NSImage? {
        if #available(macOS 11.0, *) {
            return NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        }
        return nil
    }
}
