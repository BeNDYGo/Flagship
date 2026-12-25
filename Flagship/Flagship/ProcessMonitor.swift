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

    /// Formatted primary value string (e.g. "12.5%", "2.1 GB")
    public let formattedValue: String

    public let normalizedCpuPercent: Double
    public let memoryBytes: UInt64

    /// Energy tab only: battery drain attributed to this item, in % per hour (drives gauge color)
    public var energyRatePerHour: Double = 0.0
}

public struct TopProcessesSnapshot {
    public let cpu: [ProcessDisplayItem]
    public let memory: [ProcessDisplayItem]
    public let energy: [ProcessDisplayItem]

    /// Elapsed minutes in the current battery session.
    public var energySinceUnplugMinutes: Int? = nil

    public static let empty = TopProcessesSnapshot(cpu: [], memory: [], energy: [])
}

final class ProcessMonitor {
    private static let topProcessLimit = 10
    var onBackgroundSnapshot: ((TopProcessesSnapshot) -> Void)?
    private var firstLiveUpdateAt: TimeInterval = 0
    private var windowStart: TimeInterval = 0
    private var cpuSeconds = [String: Double]()
    private var lastContributor = [String: RawCandidate]()
    private var previousOrder = [String]()

    private let queue = DispatchQueue(label: "flagship.process-monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let logicalCores: Double = max(1.0, Double(ProcessInfo.processInfo.activeProcessorCount))
    private let totalRamBytes: Double = max(1.0, Double(ProcessInfo.processInfo.physicalMemory))

    private var timebase = mach_timebase_info_data_t()
    private var prevCpuSamples = [pid_t: (totalTicks: UInt64, time: TimeInterval)]()
    private var prevEnergyByPid = [pid_t: EnergyCounters]()
    private let energy = EnergyStore(url: URL.applicationSupportDirectory
        .appending(path: "Flagship/energy-state.json"))
    private var collectingEnergy = false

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
    }

    func resetEnergy(completion: @escaping (Result<Bool, Error>) -> Void) {
        queue.async {
            do {
                let level = BatteryStatus.read().flatMap { battery -> Double? in
                    guard !battery.onACPower else { return nil }
                    return self.rawBatteryLevel() ?? Double(battery.percent)
                }
                try self.energy.reset(batteryLevel: level, now: Date.timeIntervalSinceReferenceDate)
                self.prevEnergyByPid.removeAll()
                self.trackedAppsMeta.removeAll()
                self.collectingEnergy = level != nil
                // Baseline cumulative process counters before the next regular sample.
                if self.collectingEnergy { self.collectProcesses() }
                DispatchQueue.main.async { completion(.success(level != nil)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func flushEnergy() {
        queue.sync { energy.save() }
    }

    func powerChanged() {
        let status = BatteryStatus.read()
        queue.async { [weak self] in
            guard let self else { return }
            let wasCollecting = self.collectingEnergy
            self.refreshPower(status)
            if !wasCollecting && self.collectingEnergy {
                // Establish fresh counter baselines immediately after unplugging.
                self.collectProcesses()
            }
        }
    }

    private func refreshPower(_ status: BatteryStatus? = BatteryStatus.read()) {
        guard let battery = status else {
            collectingEnergy = false
            prevEnergyByPid.removeAll()
            return
        }
        let level = battery.onACPower ? Double(battery.percent) : rawBatteryLevel() ?? Double(battery.percent)
        energy.observe(level: level, external: battery.onACPower, now: Date.timeIntervalSinceReferenceDate)
        collectingEnergy = energy.session.active && !battery.onACPower
        if !collectingEnergy {
            prevEnergyByPid.removeAll()
            trackedAppsMeta.removeAll()
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.windowStart = ProcessInfo.processInfo.systemUptime
            self.energy.load()
            self.refreshPower()
            self.energy.save()
            let initial = self.sampleRawCandidates()
            if !initial.isEmpty {
                // A single reading provides names and RAM, but no CPU delta yet.
                self.cacheSnapshot(self.sampleSnapshot(initial, elapsed: 1))
            }
            self.scheduleBackgroundTimer()
        }
    }

    func menuWillOpen() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.isMenuOpen = true
            self.stopBackgroundTimer()

            self.refreshPower()
            self.windowStart = ProcessInfo.processInfo.systemUptime
            self.firstLiveUpdateAt = self.windowStart + 1
            _ = self.sampleRawCandidates()
            if Preferences.shared.liveProcessSampling { self.startForegroundTimer() }
        }
    }

    func menuDidClose() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.isMenuOpen = false
            self.stopForegroundTimer()
            self.windowStart = ProcessInfo.processInfo.systemUptime
            _ = self.sampleRawCandidates()
            self.scheduleBackgroundTimer()
        }
    }

    func stop() {
        queue.sync {
            isMenuOpen = false
            stopForegroundTimer()
            stopBackgroundTimer()
            energy.save()
        }
    }

    private func startForegroundTimer() {
        stopForegroundTimer()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        let interval = DispatchTimeInterval.milliseconds(100)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            guard let self, self.isMenuOpen else { return }
            self.collectProcesses()
        }
        self.timer = timer
        timer.resume()
    }

    private func stopForegroundTimer() {
        timer?.cancel()
        timer = nil
        cpuSeconds.removeAll(keepingCapacity: true)
        lastContributor.removeAll(keepingCapacity: true)
        previousOrder.removeAll()
    }

    private func scheduleBackgroundTimer() {
        stopBackgroundTimer()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        // Background sample every 15 seconds with 1000ms leeway for battery efficiency
        timer.schedule(deadline: .now() + .seconds(15), repeating: .seconds(15), leeway: .milliseconds(1000))
        timer.setEventHandler { [weak self] in
            guard let self = self, !self.isMenuOpen else { return }
            self.refreshPower()
            if let snapshot = self.finishWindow() {
                self.cacheSnapshot(snapshot)
            }
        }
        self.backgroundTimer = timer
        timer.resume()
    }

    private func stopBackgroundTimer() {
        backgroundTimer?.cancel()
        backgroundTimer = nil
    }

    @discardableResult
    private func collectProcesses() -> [RawCandidate] {
        let candidates = sampleRawCandidates()
        for candidate in candidates where candidate.cpuSeconds > 0 {
            let key = candidate.meta.mainKey
            cpuSeconds[key, default: 0] += candidate.cpuSeconds
            lastContributor[key] = candidate
        }
        return candidates
    }

    private func cacheSnapshot(_ snapshot: TopProcessesSnapshot) {
        DispatchQueue.main.async { [weak self] in
            self?.onBackgroundSnapshot?(snapshot)
        }
    }

    // Called only from SystemMonitor's background queue, never the main thread.
    func snapshotForSystemTick() -> TopProcessesSnapshot? {
        queue.sync {
            guard isMenuOpen else { return nil }
            refreshPower()
            return finishWindow()
        }
    }

    private func finishWindow() -> TopProcessesSnapshot? {
        let end = ProcessInfo.processInfo.systemUptime
        let candidates = collectProcesses()
        let elapsed = end - windowStart
        defer {
            windowStart = end
            cpuSeconds.removeAll(keepingCapacity: true)
            lastContributor.removeAll(keepingCapacity: true)
        }
        // Discard the partial opening interval to align the next one with the graph.
        guard !isMenuOpen || end >= firstLiveUpdateAt,
              elapsed > 0, !candidates.isEmpty else { return nil }
        return sampleSnapshot(candidates, elapsed: elapsed)
    }

    private struct RawCandidate {
        let pid: pid_t
        let meta: ResolvedMeta
        let cpuSeconds: Double
        let memoryBytes: UInt64
    }

    private func sampleRawCandidates() -> [RawCandidate] {
        // Sample all processes, including agents and daemons.
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(MemoryLayout<pid_t>.size * pids.count))
        guard bytes > 0 else { return [] }
        let count = min(Int(bytes) / MemoryLayout<pid_t>.size, pids.count)
        let now = Date.timeIntervalSinceReferenceDate

        refreshAssociatedApps(now: now)
        let processApps = runningAppPaths()
        let coalitionApps = appsByCoalition(processApps)

        var candidates: [RawCandidate] = []
        candidates.reserveCapacity(count)
        var activePids = Set<pid_t>()
        activePids.reserveCapacity(count)

        for i in 0..<count {
            let pid = pids[i]
            if pid <= 0 { continue }
            activePids.insert(pid)

            var rusage = rusage_info_v6()
            let hasUsage = withUnsafeMutablePointer(to: &rusage) {
                let ptr = UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self)
                // V0 is the common prefix and includes footprint and wakeups.
                return proc_pid_rusage(pid, RUSAGE_INFO_V6, ptr) == 0 ||
                    (errno == EINVAL && proc_pid_rusage(pid, RUSAGE_INFO_V0, ptr) == 0)
            }
            var taskInfo = proc_taskallinfo()
            let size = Int32(MemoryLayout<proc_taskallinfo>.size)
            let hasTask = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskInfo, size) == size
            guard hasTask || (collectingEnergy && hasUsage) else { continue }

            let totalTicks = hasTask
                ? taskInfo.ptinfo.pti_total_user + taskInfo.ptinfo.pti_total_system
                : rusage.ri_user_time + rusage.ri_system_time

            // Sum CPU time, not instantaneous rates, so uneven samples have the right weight.
            var seconds = 0.0
            if let prev = prevCpuSamples[pid], totalTicks >= prev.totalTicks,
               now - prev.time < 30 {
                seconds = Double(totalTicks - prev.totalTicks) * Double(timebase.numer)
                    / Double(timebase.denom) / 1_000_000_000
            }
            prevCpuSamples[pid] = (totalTicks, now)

            let memoryBytes: UInt64
            if hasUsage && rusage.ri_phys_footprint > 0 {
                memoryBytes = rusage.ri_phys_footprint
            } else {
                memoryBytes = taskInfo.ptinfo.pti_resident_size
            }

            let meta = resolveMeta(for: pid, parent: pid_t(taskInfo.pbsd.pbi_ppid),
                                   appPaths: processApps, coalitionApps: coalitionApps)
            if collectingEnergy {
                let counters = EnergyCounters(nanojoules: hasUsage ? rusage.ri_energy_nj : 0,
                    wakeups: hasUsage ? rusage.ri_pkg_idle_wkups &+ rusage.ri_interrupt_wkups : nil)
                let previous = prevEnergyByPid.updateValue(counters, forKey: pid)
                let joules = counters.joules(since: previous, cpuSeconds: seconds)
                if joules > 0 {
                    trackedAppsMeta[meta.mainKey] = TrackedAppMeta(name: meta.displayName, appPath: meta.appPath, primaryPid: pid)
                    energy.add(joules, for: meta.mainKey)
                }
            }
            guard hasTask else { continue }

            candidates.append(RawCandidate(
                pid: pid,
                meta: meta,
                cpuSeconds: seconds,
                memoryBytes: memoryBytes
            ))
        }

        prevCpuSamples = prevCpuSamples.filter { activePids.contains($0.key) }
        prevEnergyByPid = prevEnergyByPid.filter { activePids.contains($0.key) }

        return candidates
    }

    private func rawBatteryLevel() -> Double? {
        let entry = IOServiceGetMatchingService(mach_port_t(0), IOServiceMatching("AppleSmartBattery"))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        guard let current = dict["AppleRawCurrentCapacity"] as? Double,
              let maximum = dict["AppleRawMaxCapacity"] as? Double,
              maximum > 0, (0...maximum).contains(current) else { return nil }
        return current / maximum * 100
    }

    static func cpuOrder(_ tenths: [String: Int], previous: [String]) -> [String] {
        // Only break ties with the previous rank when the displayed percentages match.
        let ranks = Dictionary(uniqueKeysWithValues: previous.enumerated().map { ($1, $0) })
        return tenths.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            let left = ranks[lhs.key] ?? Int.max
            let right = ranks[rhs.key] ?? Int.max
            return left == right ? lhs.key < rhs.key : left < right
        }.prefix(topProcessLimit).map { $0.key }
    }

    private func sampleSnapshot(_ candidates: [RawCandidate], elapsed: TimeInterval) -> TopProcessesSnapshot {
        guard !candidates.isEmpty else { return .empty }

        struct AggregatedProcess {
            var primaryPid: pid_t
            var name: String
            var appPath: String?
            var helperCount: Int
            var maxCandidateSeconds: Double
            var normalizedCpuPercent: Double
            var memoryBytes: UInt64
        }

        var aggregated: [String: AggregatedProcess] = [:]
        aggregated.reserveCapacity(candidates.count)

        for candidate in candidates {
            let meta = candidate.meta
            if var existing = aggregated[meta.mainKey] {
                existing.helperCount += 1
                if candidate.cpuSeconds > existing.maxCandidateSeconds {
                    existing.maxCandidateSeconds = candidate.cpuSeconds
                    existing.primaryPid = candidate.pid
                }
                existing.memoryBytes += candidate.memoryBytes
                aggregated[meta.mainKey] = existing
            } else {
                aggregated[meta.mainKey] = AggregatedProcess(
                    primaryPid: candidate.pid,
                    name: meta.displayName,
                    appPath: meta.appPath,
                    helperCount: 1,
                    maxCandidateSeconds: candidate.cpuSeconds,
                    normalizedCpuPercent: (cpuSeconds[meta.mainKey] ?? 0) * 100 / (elapsed * logicalCores),
                    memoryBytes: candidate.memoryBytes
                )
            }
        }

        let allAggregated = Array(aggregated.values)

        // Retain exited groups for this CPU interval only. RAM remains a live snapshot.
        var cpuGroups = aggregated
        for (key, candidate) in lastContributor where cpuGroups[key] == nil {
            cpuGroups[key] = AggregatedProcess(
                primaryPid: candidate.pid, name: candidate.meta.displayName, appPath: candidate.meta.appPath,
                helperCount: 1, maxCandidateSeconds: candidate.cpuSeconds,
                normalizedCpuPercent: (cpuSeconds[key] ?? 0) * 100 / (elapsed * logicalCores),
                memoryBytes: 0)
        }
        let tenths = cpuGroups.mapValues { Int(($0.normalizedCpuPercent * 10).rounded()) }
        previousOrder = Self.cpuOrder(tenths, previous: previousOrder)
        let topCpu = previousOrder.compactMap { key -> ProcessDisplayItem? in
            guard let item = cpuGroups[key], let value = tenths[key] else { return nil }
            let fraction = min(1.0, max(0.01, item.normalizedCpuPercent / 100.0))
            let text = "\(value / 10).\(value % 10)%"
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
                memoryBytes: item.memoryBytes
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
                    memoryBytes: item.memoryBytes
                )
            }

        let session = energy.session
        guard collectingEnergy, let start = session.startedAt else {
            return TopProcessesSnapshot(cpu: topCpu, memory: topRam, energy: [])
        }
        let minutes = max(0, (Date.timeIntervalSinceReferenceDate - start) / 60)
        let observedHours = max(5, minutes) / 60
        let totalWindowJoules = session.joulesByApp.values.reduce(0, +)
        let sortedEnergyApps = session.joulesByApp.sorted { $0.value > $1.value }
        let topEnergy: [ProcessDisplayItem]
        if totalWindowJoules > 0 {
            topEnergy = sortedEnergyApps.prefix(Self.topProcessLimit).map { (appKey, joules) in
                let share = joules / totalWindowJoules
                let batteryPoints = session.drain(forShare: share)
                let fraction = min(1.0, max(0.02, share))
                let text: String
                if batteryPoints == 0 {
                    text = "0%"
                } else if batteryPoints >= 10.0 {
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
                        memoryBytes: item.memoryBytes
                    )
                }
        }

        return TopProcessesSnapshot(cpu: topCpu, memory: topRam, energy: topEnergy,
                                    energySinceUnplugMinutes: Int(minutes))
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
