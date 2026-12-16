import Cocoa
import Combine
import ServiceManagement
import SwiftUI

// MARK: - Settings Tab

private enum SettingsTab: String, CaseIterable, Identifiable {
    case menuBar = "Menu Bar"
    case liveActivity = "Live Activity"
    case topProcesses = "Top Processes"
    case network = "Network & IP"
    case general = "General"
    case about = "About"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .menuBar: return "menubar.rectangle"
        case .liveActivity: return "waveform.path.ecg"
        case .topProcesses: return "list.bullet.rectangle"
        case .network: return "globe"
        case .general: return "gearshape"
        case .about: return "info.circle"
        }
    }
}

// MARK: - Observable Store

@MainActor
private final class SettingsStore: ObservableObject {
    @Published var showFlag: Bool { didSet { sync(\.showFlag, showFlag) } }
    @Published var showSpeed: Bool { didSet { sync(\.showSpeed, showSpeed) } }
    @Published var showArrows: Bool { didSet { sync(\.showArrows, showArrows) } }
    @Published var showIPInsteadOfFlag: Bool { didSet { sync(\.showIPInsteadOfFlag, showIPInsteadOfFlag) } }
    @Published var showIPInMenu: Bool { didSet { sync(\.showIPInMenu, showIPInMenu) } }
    @Published var showCPU: Bool { didSet { sync(\.showCPU, showCPU) } }
    @Published var showMemory: Bool { didSet { sync(\.showMemory, showMemory) } }
    @Published var addSwapToMenuBarMemory: Bool { didSet { sync(\.addSwapToMenuBarMemory, addSwapToMenuBarMemory) } }
    @Published var showSwapInTopProcesses: Bool { didSet { sync(\.showSwapInTopProcesses, showSwapInTopProcesses) } }
    @Published var showTemperature: Bool { didSet { sync(\.showTemperature, showTemperature) } }
    @Published var highlightThermalSpikes: Bool { didSet { sync(\.highlightThermalSpikes, highlightThermalSpikes) } }
    @Published var colorMetrics: Bool { didSet { sync(\.colorMetrics, colorMetrics) } }
    @Published var batteryDisplayMode: BatteryDisplayMode { didSet { sync(\.batteryDisplayMode, batteryDisplayMode) } }
    @Published var showBatteryTimeEstimate: Bool { didSet { sync(\.showBatteryTimeEstimate, showBatteryTimeEstimate) } }
    @Published var batteryChargeTarget: Int { didSet { sync(\.batteryChargeTarget, batteryChargeTarget) } }
    @Published var lockedInterface: String? { didSet { sync(\.lockedInterface, lockedInterface) } }
    @Published var temperatureAveragingWindow: Int { didSet { sync(\.temperatureAveragingWindow, temperatureAveragingWindow) } }
    @Published var energyAveragingWindow: Int { didSet { sync(\.energyAveragingWindow, energyAveragingWindow) } }
    @Published var energySinceUnplug: Bool { didSet { sync(\.energySinceUnplug, energySinceUnplug) } }
    @Published var enabledIPProviders: Set<String> { didSet { sync(\.enabledIPProviders, enabledIPProviders) } }

    @Published var selectedTab: SettingsTab = .liveActivity
    @Published var searchText: String = ""
    @Published var launchAtLogin: Bool
    @Published var updateAvailable: Bool
    @Published var interfaces: [(displayName: String, rawName: String?)] = []
    @Published var providerLatencies: [String: String] = [:]
    @Published var isTestingProviders = false

    private var isSyncingFromPrefs = false
    private let providerTester = IPFlagFetcher()
    private var testGeneration = 0

    init() {
        let p = Preferences.shared
        self.showFlag = p.showFlag
        self.showSpeed = p.showSpeed
        self.showArrows = p.showArrows
        self.showIPInsteadOfFlag = p.showIPInsteadOfFlag
        self.showIPInMenu = p.showIPInMenu
        self.showCPU = p.showCPU
        self.showMemory = p.showMemory
        self.addSwapToMenuBarMemory = p.addSwapToMenuBarMemory
        self.showSwapInTopProcesses = p.showSwapInTopProcesses
        self.showTemperature = p.showTemperature
        self.highlightThermalSpikes = p.highlightThermalSpikes
        self.colorMetrics = p.colorMetrics
        self.batteryDisplayMode = p.batteryDisplayMode
        self.showBatteryTimeEstimate = p.showBatteryTimeEstimate
        self.batteryChargeTarget = p.batteryChargeTarget
        self.lockedInterface = p.lockedInterface
        self.temperatureAveragingWindow = p.temperatureAveragingWindow
        self.energyAveragingWindow = p.energyAveragingWindow
        self.energySinceUnplug = p.energySinceUnplug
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
        if showSpeed != p.showSpeed { showSpeed = p.showSpeed }
        if showArrows != p.showArrows { showArrows = p.showArrows }
        if showIPInsteadOfFlag != p.showIPInsteadOfFlag { showIPInsteadOfFlag = p.showIPInsteadOfFlag }
        if showIPInMenu != p.showIPInMenu { showIPInMenu = p.showIPInMenu }
        if showCPU != p.showCPU { showCPU = p.showCPU }
        if showMemory != p.showMemory { showMemory = p.showMemory }
        if addSwapToMenuBarMemory != p.addSwapToMenuBarMemory { addSwapToMenuBarMemory = p.addSwapToMenuBarMemory }
        if showSwapInTopProcesses != p.showSwapInTopProcesses { showSwapInTopProcesses = p.showSwapInTopProcesses }
        if showTemperature != p.showTemperature { showTemperature = p.showTemperature }
        if highlightThermalSpikes != p.highlightThermalSpikes { highlightThermalSpikes = p.highlightThermalSpikes }
        if colorMetrics != p.colorMetrics { colorMetrics = p.colorMetrics }
        if batteryDisplayMode != p.batteryDisplayMode { batteryDisplayMode = p.batteryDisplayMode }
        if showBatteryTimeEstimate != p.showBatteryTimeEstimate { showBatteryTimeEstimate = p.showBatteryTimeEstimate }
        if batteryChargeTarget != p.batteryChargeTarget { batteryChargeTarget = p.batteryChargeTarget }
        if lockedInterface != p.lockedInterface { lockedInterface = p.lockedInterface }
        if temperatureAveragingWindow != p.temperatureAveragingWindow { temperatureAveragingWindow = p.temperatureAveragingWindow }
        if energyAveragingWindow != p.energyAveragingWindow { energyAveragingWindow = p.energyAveragingWindow }
        if energySinceUnplug != p.energySinceUnplug { energySinceUnplug = p.energySinceUnplug }
        if enabledIPProviders != p.enabledIPProviders { enabledIPProviders = p.enabledIPProviders }
    }

    @objc private func updateAvailabilityDidChange() {
        updateAvailable = UpdateChecker.shared.updateAvailable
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

// MARK: - Design Tokens & Reusable Components

private enum Theme {
    static let canvasBg = Color(nsColor: NSColor(white: 0.095, alpha: 1.0))
    static let sidebarBg = Color(nsColor: NSColor(white: 0.12, alpha: 1.0))
    static let cardBg = Color(nsColor: NSColor(white: 0.125, alpha: 1.0))
    static let cardBorder = Color.white.opacity(0.075)
    static let divider = Color.white.opacity(0.065)
    static let textPrimary = Color.white.opacity(0.92)
    static let textSecondary = Color.white.opacity(0.46)
    static let textMuted = Color.white.opacity(0.35)
    static let iconBadgeBg = Color.white.opacity(0.055)
    static let activePillBg = Color.white.opacity(0.085)
}

/// Sleek pill switch styled like the Search browser settings toggles.
private struct SleekToggle: View {
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        Button {
            guard !disabled else { return }
            withAnimation(.easeInOut(duration: 0.16)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Color(nsColor: .systemBlue) : Color.white.opacity(0.09))
                    .overlay(
                        Capsule()
                            .stroke(isOn ? Color.clear : Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .frame(width: 34, height: 19)

                Circle()
                    .fill(isOn ? Color.white : Color.white.opacity(0.65))
                    .frame(width: 13, height: 13)
                    .padding(3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(disabled ? 0.35 : 1.0)
        .allowsHitTesting(!disabled)
    }
}

private struct IconBadge: View {
    let systemName: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Theme.iconBadgeBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
                )
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.75))
        }
        .frame(width: 26, height: 26)
    }
}

private struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
    }
}

private struct CardDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.divider)
            .frame(height: 1)
    }
}

private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
    }
}

private struct ToggleRow: View {
    let icon: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemName: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(disabled ? Theme.textSecondary : Theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            SleekToggle(isOn: $isOn, disabled: disabled)
        }
        .padding(.vertical, 11)
    }
}

private struct SubToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(disabled ? Theme.textMuted : Theme.textPrimary.opacity(0.85))
            Spacer(minLength: 12)
            SleekToggle(isOn: $isOn, disabled: disabled)
        }
        .padding(.leading, 38)
        .padding(.top, 2)
        .padding(.bottom, 11)
    }
}

// MARK: - Visual Battery Mode Preview Cards (Search-Browser Style)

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
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                IconBadge(systemName: "battery.75")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Battery Indicator")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Choose how battery status appears in the Live Activity header")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            HStack(spacing: 12) {
                ForEach(options) { option in
                    let isSelected = store.batteryDisplayMode == option.mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            store.batteryDisplayMode = option.mode
                        }
                    } label: {
                        VStack(spacing: 7) {
                            BatteryCardThumbnail(mode: option.mode, isSelected: isSelected)
                            Text(option.label)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 38)
        }
        .padding(.top, 10)
        .padding(.bottom, 10)
    }
}

private struct BatteryCardThumbnail: View {
    let mode: BatteryDisplayMode
    let isSelected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: NSColor(white: 0.16, alpha: 1.0)))

            // Miniature popover window inside the card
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

                // Subtle miniature process bars underneath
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
                    isSelected ? Color.white.opacity(0.85) : Color.white.opacity(0.10),
                    lineWidth: isSelected ? 1.5 : 1.0
                )
        )
    }
}

// MARK: - Root Settings View

private struct FlagshipSettingsRootView: View {
    @ObservedObject var store: SettingsStore
    let onResetDefaults: () -> Void
    let onOpenReleases: () -> Void

    private var trimmedSearch: String {
        store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Theme.divider)
                .frame(width: 1)
            detailPane
        }
        .background(Theme.canvasBg)
        .preferredColorScheme(.dark)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 14)
                .padding(.top, 36)
                .padding(.bottom, 10)

            // Search box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textMuted)
                TextField("Find a setting", text: $store.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                if !store.searchText.isEmpty {
                    Button {
                        store.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                    )
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 14)

            // Interface & popover sections
            VStack(spacing: 2) {
                ForEach([SettingsTab.menuBar, .liveActivity, .topProcesses]) { tab in
                    sidebarRow(tab)
                }
            }
            .padding(.horizontal, 8)

            Rectangle()
                .fill(Theme.divider)
                .frame(height: 1)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            // Services & app behavior
            VStack(spacing: 2) {
                ForEach([SettingsTab.network, .general]) { tab in
                    sidebarRow(tab)
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            if store.updateAvailable {
                Button {
                    onOpenReleases()
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 9, weight: .semibold))
                        Text("Update App")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Color(nsColor: NSColor.systemBlue.blended(withFraction: 0.25, of: .white) ?? .systemBlue))
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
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
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }

            Rectangle()
                .fill(Theme.divider)
                .frame(height: 1)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            VStack(spacing: 2) {
                sidebarRow(.about)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .frame(width: 196)
        .background(Theme.sidebarBg)
    }

    private func sidebarRow(_ tab: SettingsTab) -> some View {
        let isActive = trimmedSearch.isEmpty && store.selectedTab == tab
        return Button {
            store.searchText = ""
            store.selectedTab = tab
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
                    .frame(width: 16)
                Text(tab.rawValue)
                    .font(.system(size: 12.5, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? Theme.textPrimary : Theme.textPrimary.opacity(0.75))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? Theme.activePillBg : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Detail Pane

    private var detailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !trimmedSearch.isEmpty {
                    searchResultsView
                } else {
                    switch store.selectedTab {
                    case .menuBar: menuBarPage
                    case .liveActivity: liveActivityPage
                    case .topProcesses: topProcessesPage
                    case .network: networkPage
                    case .general: generalPage
                    case .about: aboutPage
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 32)
            .padding(.bottom, 28)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func pageTitle(_ tab: SettingsTab) -> some View {
        HStack(spacing: 9) {
            Image(systemName: tab.icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text(tab.rawValue)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.bottom, 4)
    }

    // MARK: - Menu Bar Page

    private var menuBarPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageTitle(.menuBar)

            SectionHeader(title: "Network & IP")
            SettingsCard {
                ToggleRow(
                    icon: "flag",
                    title: "Show Country Flag",
                    subtitle: "Display your current IP country flag in the menu bar",
                    isOn: $store.showFlag
                )
                CardDivider()
                ToggleRow(
                    icon: "network",
                    title: "Show IP Instead of Flag",
                    subtitle: "Replace the flag icon with your external IP address",
                    isOn: $store.showIPInsteadOfFlag
                )
                CardDivider()
                ToggleRow(
                    icon: "arrow.up.arrow.down",
                    title: "Show Network Speed",
                    subtitle: "Live download and upload throughput in the menu bar",
                    isOn: $store.showSpeed
                )
                SubToggleRow(
                    title: "Show direction arrows (↓ / ↑)",
                    isOn: $store.showArrows,
                    disabled: !store.showSpeed
                )
            }

            SectionHeader(title: "System Metrics")
            SettingsCard {
                ToggleRow(
                    icon: "cpu",
                    title: "Show CPU Usage",
                    subtitle: "Display current total CPU load percentage",
                    isOn: $store.showCPU
                )
                CardDivider()
                ToggleRow(
                    icon: "memorychip",
                    title: "Show Memory Usage",
                    subtitle: "Display active RAM consumption in gigabytes",
                    isOn: $store.showMemory
                )
                SubToggleRow(
                    title: "Add Swap to Menu Bar Memory",
                    isOn: $store.addSwapToMenuBarMemory,
                    disabled: !store.showMemory
                )
                CardDivider()
                ToggleRow(
                    icon: "thermometer.medium",
                    title: "Show CPU Temperature",
                    subtitle: "Display smoothed processor thermal reading",
                    isOn: $store.showTemperature
                )
                SubToggleRow(
                    title: "Highlight Thermal Bursts",
                    isOn: $store.highlightThermalSpikes,
                    disabled: !store.showTemperature
                )
                CardDivider()
                ToggleRow(
                    icon: "paintpalette",
                    title: "Color System Metrics",
                    subtitle: "Tint CPU, RAM, and temperature values based on load",
                    isOn: $store.colorMetrics
                )
            }
        }
    }

    // MARK: - Live Activity Page

    private var liveActivityPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageTitle(.liveActivity)

            SectionHeader(title: "Header & Battery")
            SettingsCard {
                BatteryPreviewCardsSection(store: store)
                SubToggleRow(
                    title: "Show Battery Time Estimate",
                    isOn: $store.showBatteryTimeEstimate,
                    disabled: store.batteryDisplayMode == .off
                )
                HStack(spacing: 12) {
                    Text("Charge time target")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle((store.batteryDisplayMode == .off || !store.showBatteryTimeEstimate) ? Theme.textMuted : Theme.textPrimary.opacity(0.85))
                    Spacer(minLength: 12)
                    Picker("", selection: $store.batteryChargeTarget) {
                        Text("70%").tag(70)
                        Text("75%").tag(75)
                        Text("80%").tag(80)
                        Text("85%").tag(85)
                        Text("90%").tag(90)
                        Text("95%").tag(95)
                        Text("100% (Full)").tag(100)
                    }
                    .labelsHidden()
                    .frame(width: 118)
                    .disabled(store.batteryDisplayMode == .off || !store.showBatteryTimeEstimate)
                }
                .padding(.leading, 38)
                .padding(.top, 2)
                .padding(.bottom, 11)
            }

            SectionHeader(title: "Graphs & Sensors")
            SettingsCard {
                // CPU Temp Smoothing
                HStack(spacing: 12) {
                    IconBadge(systemName: "thermometer.sun")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CPU Temp Smoothing")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Rolling average window for temperature graph & menu bar")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 12)
                    Picker("", selection: $store.temperatureAveragingWindow) {
                        Text("15s (Default)").tag(15)
                        Text("10s Average").tag(10)
                        Text("30s Average").tag(30)
                        Text("Instant (1s)").tag(1)
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
                .padding(.vertical, 11)

                CardDivider()

                // Lock Interface
                HStack(spacing: 12) {
                    IconBadge(systemName: "cable.connector")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lock Interface")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Pin network speed graph & menu bar to a specific interface")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 12)
                    Picker("", selection: $store.lockedInterface) {
                        ForEach(store.interfaces, id: \.displayName) { iface in
                            Text(iface.displayName).tag(iface.rawName)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 156)
                }
                .padding(.vertical, 11)
                .onAppear { store.refreshInterfaces() }
            }
        }
    }

    // MARK: - Top Processes Page

    private var topProcessesPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageTitle(.topProcesses)

            SectionHeader(title: "RAM Tab")
            SettingsCard {
                ToggleRow(
                    icon: "internaldrive",
                    title: "Show Swap in RAM Processes",
                    subtitle: "Display current Swap usage next to TOP PROCESSES (e.g. · SWAP 1.2 GB)",
                    isOn: $store.showSwapInTopProcesses
                )
            }

            SectionHeader(title: "Energy Tab")
            SettingsCard {
                HStack(spacing: 12) {
                    IconBadge(systemName: "bolt.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Energy Window")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(store.energySinceUnplug ? Theme.textSecondary : Theme.textPrimary)
                        Text("Time span used to rank Top Energy processes")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 12)
                    Picker("", selection: $store.energyAveragingWindow) {
                        Text("30 Minutes").tag(1800)
                        Text("1 Hour (Default)").tag(3600)
                        Text("2 Hours").tag(7200)
                        Text("3 Hours").tag(10800)
                        Text("5 Hours").tag(18000)
                        Text("10 Hours").tag(36000)
                    }
                    .labelsHidden()
                    .frame(width: 156)
                    .disabled(store.energySinceUnplug)
                }
                .padding(.top, 11)
                .padding(.bottom, 6)

                SubToggleRow(
                    title: "Count energy since Mac was unplugged",
                    isOn: $store.energySinceUnplug
                )
            }
        }
    }

    // MARK: - Network & IP Page

    private var networkPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageTitle(.network)

            SectionHeader(title: "Dropdown Menu")
            SettingsCard {
                ToggleRow(
                    icon: "globe",
                    title: "Show IP in Menu",
                    subtitle: "Display your public IP address inside the dropdown menu",
                    isOn: $store.showIPInMenu
                )
            }

            HStack {
                SectionHeader(title: "Country Lookup Services")
                Spacer()
                Button {
                    store.testProviders()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .medium))
                        Text(store.isTestingProviders ? "Checking…" : "Check latency")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .disabled(store.isTestingProviders)
                .padding(.top, 6)
            }

            SettingsCard {
                ForEach(Array(IPFlagFetcher.providers.enumerated()), id: \.element.name) { idx, provider in
                    if idx > 0 { CardDivider() }
                    let isEnabled = store.enabledIPProviders.contains(provider.name)
                    let isLastActive = isEnabled && store.enabledIPProviders.count <= 1
                    HStack(spacing: 12) {
                        IconBadge(systemName: "server.rack")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            if let status = store.providerLatencies[provider.name] {
                                Text(status)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                        Spacer()
                        SleekToggle(
                            isOn: Binding(
                                get: { store.enabledIPProviders.contains(provider.name) },
                                set: { _ in store.toggleProvider(provider.name) }
                            ),
                            disabled: isLastActive
                        )
                    }
                    .padding(.vertical, 10)
                }
            }
            .onAppear {
                if store.providerLatencies.isEmpty { store.testProviders() }
            }
        }
    }

    // MARK: - General Page

    private var generalPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageTitle(.general)

            SectionHeader(title: "Startup")
            SettingsCard {
                ToggleRow(
                    icon: "power",
                    title: "Launch at Login",
                    subtitle: "Automatically start Flagship when you sign in to macOS",
                    isOn: Binding(
                        get: { store.launchAtLogin },
                        set: { store.setLaunchAtLogin($0) }
                    )
                )
            }

            SectionHeader(title: "Reset")
            SettingsCard {
                HStack(spacing: 12) {
                    IconBadge(systemName: "arrow.counterclockwise")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset to Defaults")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Restore all appearance and monitoring preferences")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 12)
                    Button("Reset…") {
                        onResetDefaults()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - About Page

    private var aboutPage: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4.0"
        return VStack(alignment: .leading, spacing: 14) {
            pageTitle(.about)

            SettingsCard {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 64, height: 64)

                    Text("Flagship")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)

                    Text("v\(version)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)

                    HStack(spacing: 4) {
                        Text("Developed by")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textMuted)
                        Button("BeNDYGo") {
                            NSWorkspace.shared.open(URL(string: "https://github.com/BeNDYGo")!)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(nsColor: .systemBlue))
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
        }
    }

    // MARK: - Search Results

    private func matches(_ keywords: String...) -> Bool {
        keywords.contains { $0.lowercased().contains(trimmedSearch) }
    }

    private var searchResultsView: some View {
        let q = trimmedSearch
        return VStack(alignment: .leading, spacing: 14) {
            Text("Results for \"\(store.searchText)\"")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            if matches("battery", "ring", "percent", "time", "estimate", "charge") {
                SettingsCard {
                    BatteryPreviewCardsSection(store: store)
                    SubToggleRow(
                        title: "Show Battery Time Estimate",
                        isOn: $store.showBatteryTimeEstimate,
                        disabled: store.batteryDisplayMode == .off
                    )
                }
            }

            SettingsCard {
                var shownAny = false
                if matches("country", "flag") {
                    let _ = (shownAny = true)
                    ToggleRow(icon: "flag", title: "Show Country Flag", subtitle: "Display IP country flag in menu bar", isOn: $store.showFlag)
                }
                if matches("ip", "flag", "address") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "network", title: "Show IP Instead of Flag", subtitle: "Replace flag with external IP", isOn: $store.showIPInsteadOfFlag)
                }
                if matches("ip", "menu", "popover") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "globe", title: "Show IP in Menu", subtitle: "Show public IP inside dropdown", isOn: $store.showIPInMenu)
                }
                if matches("network", "speed", "arrows") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "arrow.up.arrow.down", title: "Show Network Speed", subtitle: "Download / upload throughput", isOn: $store.showSpeed)
                    SubToggleRow(title: "Show direction arrows (↓ / ↑)", isOn: $store.showArrows, disabled: !store.showSpeed)
                }
                if matches("cpu", "usage", "processor") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "cpu", title: "Show CPU Usage", subtitle: "Display total CPU load", isOn: $store.showCPU)
                }
                if matches("memory", "ram", "swap") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "memorychip", title: "Show Memory Usage", subtitle: "Display active RAM usage", isOn: $store.showMemory)
                    SubToggleRow(title: "Add Swap to Menu Bar Memory", isOn: $store.addSwapToMenuBarMemory, disabled: !store.showMemory)
                    CardDivider()
                    ToggleRow(icon: "internaldrive", title: "Show Swap in RAM Processes", subtitle: "Show Swap next to TOP PROCESSES", isOn: $store.showSwapInTopProcesses)
                }
                if matches("temperature", "temp", "thermal", "burst", "cpu") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "thermometer.medium", title: "Show CPU Temperature", subtitle: "Display smoothed CPU temperature", isOn: $store.showTemperature)
                    SubToggleRow(title: "Highlight Thermal Bursts", isOn: $store.highlightThermalSpikes, disabled: !store.showTemperature)
                }
                if matches("color", "metrics") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "paintpalette", title: "Color System Metrics", subtitle: "Tint metrics by load", isOn: $store.colorMetrics)
                }
                if matches("login", "launch", "startup") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(
                        icon: "power",
                        title: "Launch at Login",
                        subtitle: "Start Flagship automatically",
                        isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) })
                    )
                }
                if matches("energy", "unplug", "battery") {
                    if shownAny { CardDivider() }
                    let _ = (shownAny = true)
                    ToggleRow(icon: "bolt.fill", title: "Count Energy Since Unplug", subtitle: "Track energy usage from unplug time", isOn: $store.energySinceUnplug)
                }
                if !shownAny && !matches("battery", "ring", "percent", "time", "estimate", "charge") {
                    Text("No settings match \"\(q)\"")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                }
            }
        }
    }
}

// MARK: - Settings Window Controller

class SettingsWindowController: NSWindowController {
    private let store = SettingsStore()

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        window.title = "Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(white: 0.095, alpha: 1.0)
        window.center()
        window.level = .normal
        window.appearance = NSAppearance(named: .darkAqua)

        self.init(window: window)

        let rootView = FlagshipSettingsRootView(
            store: store,
            onResetDefaults: { [weak self] in self?.resetDefaults() },
            onOpenReleases: { NSWorkspace.shared.open(UpdateChecker.releasesURL) }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = window.contentView!.bounds
        hostingView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(hostingView)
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
