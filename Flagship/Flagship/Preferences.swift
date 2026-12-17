import Foundation

enum BatteryDisplayMode: Int, CaseIterable, Identifiable {
    case off = 0
    case percent = 1
    case ringAndPercent = 2

    var id: Int { rawValue }
}

class Preferences {
    static let shared = Preferences()
    
    // Notification name for when settings change
    static let changedNotification = Notification.Name("FlagshipPreferencesChanged")
    
    private let defaults = UserDefaults.standard
    
    static let ipProvidersChangedNotification = Notification.Name("FlagshipIPProvidersChanged")

    var enabledIPProviders: Set<String> {
        get {
            guard let saved = defaults.stringArray(forKey: "enabledIPProviders") else {
                return Set(IPFlagFetcher.providers.map { $0.name })
            }
            return Set(saved)
        }
        set {
            defaults.set(Array(newValue).sorted(), forKey: "enabledIPProviders")
            NotificationCenter.default.post(name: Self.ipProvidersChangedNotification, object: nil)
        }
    }

    // Feature Toggles
    var colorMetrics: Bool {
        get { defaults.bool(forKey: "colorMetrics") }
        set { defaults.set(newValue, forKey: "colorMetrics"); notify() }
    }

    var showSpeed: Bool {
        get { defaults.object(forKey: "showSpeed") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showSpeed"); notify() }
    }

    var showCPU: Bool {
        get { defaults.object(forKey: "showCPU") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showCPU"); notify() }
    }

    var showMemory: Bool {
        get { defaults.object(forKey: "showMemory") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showMemory"); notify() }
    }

    /// Whether to add Swap to RAM usage in the status bar menu bar text.
    var addSwapToMenuBarMemory: Bool {
        get { defaults.object(forKey: "addSwapToMenuBarMemory") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "addSwapToMenuBarMemory"); notify() }
    }

    /// Whether to show Swap usage next to "TOP PROCESSES" on the RAM tab.
    var showSwapInTopProcesses: Bool {
        get { defaults.object(forKey: "showSwapInTopProcesses") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "showSwapInTopProcesses"); notify() }
    }

    /// Number of visible rows in the Top Processes list in the dropdown menu (3...10, default 5).
    var topProcessesVisibleCount: Int {
        get {
            let val = defaults.object(forKey: "topProcessesVisibleCount") as? Int ?? 5
            return max(3, min(10, val))
        }
        set {
            defaults.set(max(3, min(10, newValue)), forKey: "topProcessesVisibleCount")
            notify()
        }
    }

    var showTemperature: Bool {
        get { defaults.object(forKey: "showTemperature") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showTemperature"); notify() }
    }

    /// Rolling time window for CPU temperature smoothing in seconds (1 = Instantaneous, 10, 15 = default, 30).
    var temperatureAveragingWindow: Int {
        get { defaults.object(forKey: "temperatureAveragingWindow") as? Int ?? 15 }
        set { defaults.set(newValue, forKey: "temperatureAveragingWindow"); notify() }
    }

    /// Window for process energy tracking in seconds (1800 = 30m, 3600 = 1h default, 7200 = 2h, 10800 = 3h, 18000 = 5h, 36000 = 10h).
    var energyAveragingWindow: Int {
        get {
            let val = defaults.object(forKey: "energyAveragingWindow") as? Int ?? 3600
            if val < 1800 { return 3600 }
            return val
        }
        set { defaults.set(newValue, forKey: "energyAveragingWindow"); notify() }
    }

    /// When true, the energy list is counted from the moment the Mac was last unplugged (window setting is ignored).
    var energySinceUnplug: Bool {
        get { defaults.object(forKey: "energySinceUnplug") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "energySinceUnplug"); notify() }
    }

    /// Whether to display a burst indicator (↑°C) when instant CPU temperature spikes significantly above rolling average.
    var highlightThermalSpikes: Bool {
        get { defaults.object(forKey: "highlightThermalSpikes") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "highlightThermalSpikes"); notify() }
    }

    /// Whether the CPU / Memory / Temperature / Network tiles in the dropdown are collapsed.
    var liveActivityCollapsed: Bool {
        get { defaults.bool(forKey: "liveActivityCollapsed") }
        set { defaults.set(newValue, forKey: "liveActivityCollapsed") }
    }

    /// How the battery indicator is displayed in the dashboard header.
    var batteryDisplayMode: BatteryDisplayMode {
        get {
            guard let raw = defaults.object(forKey: "batteryDisplayMode") as? Int,
                  let mode = BatteryDisplayMode(rawValue: raw) else {
                return .ringAndPercent
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: "batteryDisplayMode")
            notify()
        }
    }

    /// Whether to show estimated battery time remaining / charge time next to the battery percentage.
    var showBatteryTimeEstimate: Bool {
        get { defaults.object(forKey: "showBatteryTimeEstimate") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showBatteryTimeEstimate"); notify() }
    }

    /// Target battery percentage for charging time estimation (70...100, default 100).
    var batteryChargeTarget: Int {
        get {
            let val = defaults.object(forKey: "batteryChargeTarget") as? Int ?? 100
            return max(70, min(100, val))
        }
        set {
            defaults.set(max(70, min(100, newValue)), forKey: "batteryChargeTarget")
            notify()
        }
    }

    var showFlag: Bool {
        get { defaults.object(forKey: "showFlag") as? Bool ?? true }
        set { 
            defaults.set(newValue, forKey: "showFlag") 
            notify()
        }
    }
    
    var showArrows: Bool {
        get { defaults.object(forKey: "showArrows") as? Bool ?? true }
        set { 
            defaults.set(newValue, forKey: "showArrows")
            notify()
        }
    }
    
    var showIPInsteadOfFlag: Bool {
        get { defaults.bool(forKey: "showIPInsteadOfFlag") } // Defaults to false
        set { 
            defaults.set(newValue, forKey: "showIPInsteadOfFlag")
            notify()
        }
    }

    var showIPInMenu: Bool {
        get { defaults.object(forKey: "showIPInMenu") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "showIPInMenu")
            notify()
        }
    }
    
    // Speed Display Mode: 0 = Both, 1 = Upload Only, 2 = Download Only
    var displayMode: Int {
        get { defaults.object(forKey: "displayMode") as? Int ?? 0 }
        set {
            defaults.set(newValue, forKey: "displayMode")
            notify()
        }
    }
    
    // Lock monitoring to a specific network interface (nil = all interfaces)
    var lockedInterface: String? {
        get { defaults.string(forKey: "lockedInterface") }
        set {
            defaults.set(newValue, forKey: "lockedInterface")
            notify()
        }
    }
    
    // We handle Launch At Login via SMAppService directly in AppDelegate/Settings,
    // but we can store the theoretical state here if needed.
    
    private init() {}
    
    func resetToDefaults() {
        guard let domain = Bundle.main.bundleIdentifier else { return }
        defaults.removePersistentDomain(forName: domain)
        defaults.synchronize()
        notify()
        NotificationCenter.default.post(name: Self.ipProvidersChangedNotification, object: nil)
    }
    
    private func notify() {
        NotificationCenter.default.post(name: Preferences.changedNotification, object: nil)
    }
}
