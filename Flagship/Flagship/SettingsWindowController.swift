import Cocoa
import Combine
import ServiceManagement
import SwiftUI

// MARK: - Observable Store

@MainActor
private final class SettingsStore: ObservableObject {
    @Published var showFlag: Bool { didSet { sync(\.showFlag, showFlag) } }
    @Published var menuBarRefreshSeconds: Int { didSet { sync(\.menuBarRefreshSeconds, menuBarRefreshSeconds) } }
    @Published var showSpeed: Bool { didSet { sync(\.showSpeed, showSpeed) } }
    @Published var showArrows: Bool { didSet { sync(\.showArrows, showArrows) } }
    @Published var showIPInsteadOfFlag: Bool { didSet { sync(\.showIPInsteadOfFlag, showIPInsteadOfFlag) } }
    @Published var showIPInMenu: Bool { didSet { sync(\.showIPInMenu, showIPInMenu) } }
    @Published var showCPU: Bool { didSet { sync(\.showCPU, showCPU) } }
    @Published var showMemory: Bool { didSet { sync(\.showMemory, showMemory) } }
    @Published var addSwapToMenuBarMemory: Bool { didSet { sync(\.addSwapToMenuBarMemory, addSwapToMenuBarMemory) } }
    @Published var showSwapInTopProcesses: Bool { didSet { sync(\.showSwapInTopProcesses, showSwapInTopProcesses) } }
    @Published var topProcessesVisibleCount: Int { didSet { sync(\.topProcessesVisibleCount, topProcessesVisibleCount) } }
    @Published var showTemperature: Bool { didSet { sync(\.showTemperature, showTemperature) } }
    @Published var highlightThermalSpikes: Bool { didSet { sync(\.highlightThermalSpikes, highlightThermalSpikes) } }
    @Published var colorMetrics: Bool { didSet { sync(\.colorMetrics, colorMetrics) } }
    @Published var batteryDisplayMode: BatteryDisplayMode { didSet { sync(\.batteryDisplayMode, batteryDisplayMode) } }
    @Published var showBatteryTimeEstimate: Bool { didSet { sync(\.showBatteryTimeEstimate, showBatteryTimeEstimate) } }
    @Published var lockedInterface: String? { didSet { sync(\.lockedInterface, lockedInterface) } }
    @Published var temperatureAveragingWindow: Int { didSet { sync(\.temperatureAveragingWindow, temperatureAveragingWindow) } }
    @Published var liveProcessSampling: Bool { didSet { sync(\.liveProcessSampling, liveProcessSampling) } }
    @Published var enabledIPProviders: Set<String> { didSet { sync(\.enabledIPProviders, enabledIPProviders) } }

    @Published var launchAtLogin: Bool
    @Published var updateAvailable: Bool
    @Published var checkingVersion = UpdateChecker.shared.checking
    @Published var versionMessage = UpdateChecker.shared.checkMessage
    @Published var interfaces: [(displayName: String, rawName: String?)] = []
    @Published var providerLatencies: [String: String] = [:]
    @Published var isTestingProviders = false

    private var isSyncingFromPrefs = false
    private let providerTester = IPFlagFetcher()
    private var testGeneration = 0

    init() {
        let p = Preferences.shared
        self.showFlag = p.showFlag
        self.menuBarRefreshSeconds = p.menuBarRefreshSeconds
        self.showSpeed = p.showSpeed
        self.showArrows = p.showArrows
        self.showIPInsteadOfFlag = p.showIPInsteadOfFlag
        self.showIPInMenu = p.showIPInMenu
        self.showCPU = p.showCPU
        self.showMemory = p.showMemory
        self.addSwapToMenuBarMemory = p.addSwapToMenuBarMemory
        self.showSwapInTopProcesses = p.showSwapInTopProcesses
        self.topProcessesVisibleCount = p.topProcessesVisibleCount
        self.showTemperature = p.showTemperature
        self.highlightThermalSpikes = p.highlightThermalSpikes
        self.colorMetrics = p.colorMetrics
        self.batteryDisplayMode = p.batteryDisplayMode
        self.showBatteryTimeEstimate = p.showBatteryTimeEstimate
        self.lockedInterface = p.lockedInterface
        self.temperatureAveragingWindow = p.temperatureAveragingWindow
        self.liveProcessSampling = p.liveProcessSampling
        self.enabledIPProviders = p.enabledIPProviders
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        self.updateAvailable = UpdateChecker.shared.updateAvailable
        refreshInterfaces()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(preferencesDidChange),
            name: Preferences.changedNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateAvailabilityDidChange),
            name: UpdateChecker.changedNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func sync<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<Preferences, T>, _ value: T) {
        guard !isSyncingFromPrefs else { return }
        if Preferences.shared[keyPath: keyPath] != value {
            Preferences.shared[keyPath: keyPath] = value
        }
    }

    @objc private func preferencesDidChange() {
        isSyncingFromPrefs = true
        defer { isSyncingFromPrefs = false }
        let p = Preferences.shared
        if showFlag != p.showFlag { showFlag = p.showFlag }
        if menuBarRefreshSeconds != p.menuBarRefreshSeconds { menuBarRefreshSeconds = p.menuBarRefreshSeconds }
        if showSpeed != p.showSpeed { showSpeed = p.showSpeed }
        if showArrows != p.showArrows { showArrows = p.showArrows }
        if showIPInsteadOfFlag != p.showIPInsteadOfFlag { showIPInsteadOfFlag = p.showIPInsteadOfFlag }
        if showIPInMenu != p.showIPInMenu { showIPInMenu = p.showIPInMenu }
        if showCPU != p.showCPU { showCPU = p.showCPU }
        if showMemory != p.showMemory { showMemory = p.showMemory }
        if addSwapToMenuBarMemory != p.addSwapToMenuBarMemory { addSwapToMenuBarMemory = p.addSwapToMenuBarMemory }
        if showSwapInTopProcesses != p.showSwapInTopProcesses { showSwapInTopProcesses = p.showSwapInTopProcesses }
        if topProcessesVisibleCount != p.topProcessesVisibleCount { topProcessesVisibleCount = p.topProcessesVisibleCount }
        if showTemperature != p.showTemperature { showTemperature = p.showTemperature }
        if highlightThermalSpikes != p.highlightThermalSpikes { highlightThermalSpikes = p.highlightThermalSpikes }
        if colorMetrics != p.colorMetrics { colorMetrics = p.colorMetrics }
        if batteryDisplayMode != p.batteryDisplayMode { batteryDisplayMode = p.batteryDisplayMode }
        if showBatteryTimeEstimate != p.showBatteryTimeEstimate { showBatteryTimeEstimate = p.showBatteryTimeEstimate }
        if lockedInterface != p.lockedInterface { lockedInterface = p.lockedInterface }
        if temperatureAveragingWindow != p.temperatureAveragingWindow { temperatureAveragingWindow = p.temperatureAveragingWindow }
        if liveProcessSampling != p.liveProcessSampling { liveProcessSampling = p.liveProcessSampling }
        if enabledIPProviders != p.enabledIPProviders { enabledIPProviders = p.enabledIPProviders }
    }

    @objc private func updateAvailabilityDidChange() {
        updateAvailable = UpdateChecker.shared.updateAvailable
        checkingVersion = UpdateChecker.shared.checking
        versionMessage = UpdateChecker.shared.checkMessage
    }

    func refreshInterfaces() {
        var list = NetworkInterfaceReader.activeInterfaces().map { (displayName: $0.0, rawName: $0.1) }
        if let locked = lockedInterface, !list.contains(where: { $0.rawName == locked }) {
            list.append((displayName: "\(locked) (unavailable)", rawName: locked))
        }
        interfaces = list
    }

    func toggleProvider(_ name: String) {
        var next = enabledIPProviders
        if next.contains(name) {
            guard next.count > 1 else { return }
            next.remove(name)
        } else {
            next.insert(name)
        }
        enabledIPProviders = next
    }

    func testProviders() {
        testGeneration += 1
        let generation = testGeneration
        isTestingProviders = true
        for provider in IPFlagFetcher.providers {
            providerLatencies[provider.name] = "Checking…"
        }
        var remaining = IPFlagFetcher.providers.count
        providerTester.testProviders { [weak self] name, result in
            Task { @MainActor in
                guard let self = self, self.testGeneration == generation else { return }
                self.providerLatencies[name] = result
                remaining -= 1
                if remaining <= 0 { self.isTestingProviders = false }
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - Reusable Row Components

private struct IconBadge: View {
    let systemName: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.white.opacity(0.07), lineWidth: 0.5)
                )
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.78))
        }
        .frame(width: 26, height: 26)
    }
}

private struct FormRowLabel: View {
    let icon: String
    let title: String
    let subtitle: String?

    init(icon: String, title: String, subtitle: String? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(spacing: 11) {
            IconBadge(systemName: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Visual Battery Mode Preview Cards

private struct BatteryPreviewCardsSection: View {
    @ObservedObject var store: SettingsStore

    private struct Option: Identifiable {
        let mode: BatteryDisplayMode
        let label: String
        var id: Int { mode.rawValue }
    }

    private let options: [Option] = [
        Option(mode: .off, label: "Off"),
        Option(mode: .percent, label: "Percent"),
        Option(mode: .ringAndPercent, label: "Ring & %")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            FormRowLabel(
                icon: "battery.75",
                title: "Battery Indicator",
                subtitle: "Choose how battery status appears in the Live Activity header"
            )

            HStack(spacing: 12) {
                ForEach(options) { option in
                    let isSelected = store.batteryDisplayMode == option.mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            store.batteryDisplayMode = option.mode
                        }
                    } label: {
                        VStack(spacing: 6) {
                            BatteryCardThumbnail(mode: option.mode, isSelected: isSelected)
                            Text(option.label)
                                .font(.caption)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 37)
        }
        .padding(.vertical, 4)
    }
}

private struct BatteryCardThumbnail: View {
    let mode: BatteryDisplayMode
    let isSelected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: NSColor(white: 0.16, alpha: 1.0)))

            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 28, height: 3.5)
                    Spacer()
                    switch mode {
                    case .off:
                        EmptyView()
                    case .percent:
                        Text("88%")
                            .font(.system(size: 8.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color(nsColor: .systemGreen))
                    case .ringAndPercent:
                        HStack(spacing: 3) {
                            ZStack {
                                Circle()
                                    .stroke(Color.white.opacity(0.16), lineWidth: 1.4)
                                Circle()
                                    .trim(from: 0, to: 0.82)
                                    .stroke(Color(nsColor: .systemGreen), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 9.5, height: 9.5)
                            Text("88%")
                                .font(.system(size: 8.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color(nsColor: .systemGreen))
                        }
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 22)

                Rectangle()
                    .fill(Color.white.opacity(0.07))
                    .frame(height: 0.5)

                VStack(spacing: 5) {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.14)).frame(width: 24, height: 3)
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.cyan.opacity(0.55)).frame(width: 34, height: 3)
                        Spacer()
                    }
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.10)).frame(width: 20, height: 3)
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.cyan.opacity(0.35)).frame(width: 22, height: 3)
                        Spacer()
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)

                Spacer()
            }
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: NSColor(white: 0.115, alpha: 1.0)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
                    )
            )
            .padding(6)
        }
        .frame(width: 112, height: 64)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isSelected ? Color.accentColor : Color.white.opacity(0.12),
                    lineWidth: isSelected ? 1.8 : 1.0
                )
        )
    }
}

// MARK: - Native SwiftUI Form Settings View

private struct FlagshipSettingsFormView: View {
    @ObservedObject var store: SettingsStore
    let onResetDefaults: () -> Void
    let onResetEnergy: () -> Void
    private let hasBattery = BatteryStatus.read() != nil
    @State private var confirmingEnergyReset = false
    let onOpenReleases: () -> Void

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var body: some View {
        Form {
            // ── APP HEADER CARD ──
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("Flagship")
                                .font(.system(size: 16, weight: .semibold))
                            Text("v\(appVersion)")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                        }

                        Link(destination: URL(string: "https://github.com/BeNDYGo")!) {
                            Text("Developed by BeNDYGo")
                                .font(.caption)
                                .foregroundStyle(Color(nsColor: .systemBlue))
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 8) {
                            if store.updateAvailable {
                                Button {
                                    onOpenReleases()
                                } label: {
                                    HStack(spacing: 4.5) {
                                        Image(systemName: "arrow.down")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("Update App")
                                            .font(.system(size: 12, weight: .medium))
                                    }
                                    .foregroundStyle(Color(nsColor: NSColor.systemBlue.blended(withFraction: 0.25, of: .white) ?? .systemBlue))
                                    .padding(.horizontal, 12)
                                    .frame(height: 26)
                                    .background(
                                        Capsule()
                                            .fill(Color(nsColor: .systemBlue).opacity(0.08))
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(Color(nsColor: .systemBlue).opacity(0.55), lineWidth: 1)
                                    )
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                UpdateChecker.shared.check(manual: true)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.clockwise")
                                    if !store.updateAvailable {
                                        Text(store.checkingVersion ? "Checking…" : "Check for Updates")
                                    }
                                }
                                .font(.system(size: 12, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Check for Updates")
                            .help("Check for Updates")
                            .disabled(store.checkingVersion)
                        }
                        if let message = store.versionMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: 238, alignment: .trailing)
                }
                .padding(.vertical, 2)
            }

            // ── MENU BAR ──
                Section("Menu Bar") {
                    Picker(selection: $store.menuBarRefreshSeconds) {
                        Text("1 Second").tag(1)
                        Text("3 Seconds (Default)").tag(3)
                        Text("5 Seconds").tag(5)
                    } label: {
                        FormRowLabel(
                            icon: "timer",
                            title: "Refresh Interval",
                            subtitle: "Update CPU, memory, temperature and network speed"
                        )
                    }

                    Toggle(isOn: $store.showFlag) {
                        FormRowLabel(
                            icon: "flag",
                            title: "Show Country Flag",
                            subtitle: "Display your current IP country flag in the menu bar"
                        )
                    }

                    Toggle(isOn: $store.showIPInsteadOfFlag) {
                        FormRowLabel(
                            icon: "network",
                            title: "Show IP Instead of Flag",
                            subtitle: "Replace the flag icon with your external IP address"
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: $store.showSpeed) {
                            FormRowLabel(
                                icon: "arrow.up.arrow.down",
                                title: "Show Network Speed",
                                subtitle: "Live download and upload throughput in the menu bar"
                            )
                        }

                        Toggle("Show Direction Arrows (↓ / ↑)", isOn: $store.showArrows)
                            .padding(.leading, 37)
                            .disabled(!store.showSpeed)
                    }

                    Toggle(isOn: $store.showCPU) {
                        FormRowLabel(
                            icon: "cpu",
                            title: "Show CPU Usage",
                            subtitle: "Display current total CPU load percentage"
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: $store.showMemory) {
                            FormRowLabel(
                                icon: "memorychip",
                                title: "Show Memory Usage",
                                subtitle: "Display active RAM consumption in gigabytes"
                            )
                        }

                        Toggle("Add Swap to Menu Bar Memory", isOn: $store.addSwapToMenuBarMemory)
                            .padding(.leading, 37)
                            .disabled(!store.showMemory)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: $store.showTemperature) {
                            FormRowLabel(
                                icon: "thermometer.medium",
                                title: "Show CPU Temperature",
                                subtitle: "Display smoothed processor thermal reading"
                            )
                        }

                        Toggle("Highlight Thermal Bursts", isOn: $store.highlightThermalSpikes)
                            .padding(.leading, 37)
                            .disabled(!store.showTemperature)
                    }

                    Toggle(isOn: $store.colorMetrics) {
                        FormRowLabel(
                            icon: "paintpalette",
                            title: "Color System Metrics",
                            subtitle: "Tint CPU, RAM, and temperature values based on load"
                        )
                    }
                }

                // ── BATTERY & LIVE ACTIVITY ──
                Section("Battery & Live Activity") {
                    VStack(alignment: .leading, spacing: 8) {
                    BatteryPreviewCardsSection(store: store)

                    Toggle("Show Battery Time Estimate", isOn: $store.showBatteryTimeEstimate)
                        .padding(.leading, 37)
                        .disabled(store.batteryDisplayMode == .off)
                    }

                    if hasBattery {
                        HStack {
                            FormRowLabel(
                                icon: "arrow.counterclockwise",
                                title: "Reset Energy",
                                subtitle: "Clear app battery usage and restart the Energy timer"
                            )
                            Spacer()
                            Button("Reset…", role: .destructive) {
                                confirmingEnergyReset = true
                            }
                            .alert("Reset Energy?", isPresented: $confirmingEnergyReset) {
                                Button("Reset", role: .destructive, action: onResetEnergy)
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("This clears the current Energy table and elapsed time. Tracking restarts on battery power. Your settings stay unchanged.")
                            }
                        }
                    }

                    Picker(selection: $store.temperatureAveragingWindow) {
                        Text("15s (Default)").tag(15)
                        Text("10s Average").tag(10)
                        Text("30s Average").tag(30)
                        Text("Instant (1s)").tag(1)
                    } label: {
                        FormRowLabel(
                            icon: "thermometer.sun",
                            title: "CPU Temp Smoothing",
                            subtitle: "Rolling average window for temperature readings"
                        )
                    }
                }

                // ── TOP PROCESSES ──
                Section("Top Processes") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            FormRowLabel(
                                icon: "list.number",
                                title: "Visible Processes",
                                subtitle: "Number of process rows shown in the menu (3–10)"
                            )
                            Spacer()
                            HStack(spacing: 6) {
                                Text("\(store.topProcessesVisibleCount)")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Stepper("", value: $store.topProcessesVisibleCount, in: 3...10)
                                    .labelsHidden()
                            }
                        }

                        Toggle(isOn: $store.liveProcessSampling) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Live Activity")
                                Text("Sample every 100 ms to catch short-lived processes. Uses more CPU and Energy.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.leading, 37)
                    }

                    Toggle(isOn: $store.showSwapInTopProcesses) {
                        FormRowLabel(
                            icon: "internaldrive",
                            title: "Show Swap in RAM Processes",
                            subtitle: "Show Swap usage next to TOP PROCESSES on the RAM tab"
                        )
                    }
                }

                // ── NETWORK & IP ──
                Section("Network & IP") {
                    Picker(selection: $store.lockedInterface) {
                        ForEach(store.interfaces, id: \.displayName) { iface in
                            Text(iface.displayName).tag(iface.rawName)
                        }
                    } label: {
                        FormRowLabel(
                            icon: "cable.connector",
                            title: "Lock Interface",
                            subtitle: "Pin network speed tracking to a specific interface"
                        )
                    }
                    .onAppear { store.refreshInterfaces() }

                    Toggle(isOn: $store.showIPInMenu) {
                        FormRowLabel(
                            icon: "globe",
                            title: "Show IP in Menu",
                            subtitle: "Display your public IP address inside the dropdown menu"
                        )
                    }
                }

                // ── COUNTRY LOOKUP SERVICES ──
                Section {
                    ForEach(IPFlagFetcher.providers, id: \.name) { provider in
                        let isEnabled = store.enabledIPProviders.contains(provider.name)
                        let isLastActive = isEnabled && store.enabledIPProviders.count <= 1
                        Toggle(isOn: Binding(
                            get: { store.enabledIPProviders.contains(provider.name) },
                            set: { _ in store.toggleProvider(provider.name) }
                        )) {
                            FormRowLabel(
                                icon: "server.rack",
                                title: provider.name,
                                subtitle: store.providerLatencies[provider.name]
                            )
                        }
                        .disabled(isLastActive)
                    }
                    .onAppear {
                        if store.providerLatencies.isEmpty { store.testProviders() }
                    }
                } header: {
                    HStack {
                        Text("Country Lookup Services")
                        Spacer()
                        Button {
                            store.testProviders()
                        } label: {
                            Label(
                                store.isTestingProviders ? "Checking…" : "Check Latency",
                                systemImage: "arrow.clockwise"
                            )
                            .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .disabled(store.isTestingProviders)
                    }
                }

                // ── GENERAL ──
                Section {
                    Toggle(isOn: Binding(
                        get: { store.launchAtLogin },
                        set: { store.setLaunchAtLogin($0) }
                    )) {
                        FormRowLabel(
                            icon: "power",
                            title: "Launch at Login",
                            subtitle: "Automatically start Flagship when you sign in to macOS"
                        )
                    }

                    HStack {
                        FormRowLabel(
                            icon: "arrow.counterclockwise",
                            title: "Reset to Defaults",
                            subtitle: "Restore all appearance and monitoring preferences"
                        )
                        Spacer()
                        Button("Reset…", role: .destructive) {
                            onResetDefaults()
                        }
                    }
                } header: {
                    Text("General")
                }
            }
            .formStyle(.grouped)
            .preferredColorScheme(.dark)
    }
}

// MARK: - Settings Window Controller

class SettingsWindowController: NSWindowController {
    private let store = SettingsStore()

    convenience init(onResetEnergy: @escaping () -> Void) {
        let screenVisible = NSScreen.main?.visibleFrame.height ?? 900
        let windowHeight = min(680 * 1.2, screenVisible - 80)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        window.minSize = NSSize(width: 480, height: 420)
        window.maxSize = NSSize(width: 780, height: 1200)
        window.title = "Flagship Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.isMovableByWindowBackground = true
        window.center()
        window.level = .normal
        window.appearance = NSAppearance(named: .darkAqua)

        self.init(window: window)

        let rootView = FlagshipSettingsFormView(
            store: store,
            onResetDefaults: { [weak self] in self?.resetDefaults() },
            onResetEnergy: onResetEnergy,
            onOpenReleases: { NSWorkspace.shared.open(UpdateChecker.releasesURL) }
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        // NSHostingController overrides the initial size with the SwiftUI fitting size; enforce ours.
        window.setContentSize(NSSize(width: 480, height: windowHeight))
        window.center()
    }

    @objc func resetDefaults() {
        let alert = NSAlert()
        alert.messageText = "Reset Settings"
        alert.informativeText = "Reset all settings to defaults?"
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning

        if alert.runModal() == .alertFirstButtonReturn {
            Preferences.shared.resetToDefaults()
            self.window?.close()
        }
    }
}
