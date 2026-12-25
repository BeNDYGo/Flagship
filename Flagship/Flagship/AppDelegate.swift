import Cocoa
import Foundation
import Network
import IOKit.ps

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    var statusItem: NSStatusItem!
    var menuBarView: MenuBarView!
    var networkMonitor: NetworkMonitor!
    var ipFetcher: IPFlagFetcher!
    private var currentIP: String = ""
    var settingsController: SettingsWindowController?
    var networkChangeDetector: NetworkChangeDetector!
    private let systemMonitor = SystemMonitor()
    private let processMonitor = ProcessMonitor()
    private var powerSource: CFRunLoopSource?
    private let history = MetricsHistory()
    private lazy var dashboard = MetricsDashboardView(history: history)
    // The dashboard receives every sample. The two one-second sources tick independently.
    private var systemRefresh = MenuBarRefresh()
    private var speedRefresh = MenuBarRefresh()
    private var monitorStarted = false
    private var monitorInterface: String?
    private var ipMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        UpdateChecker.shared.start()
        // Create the status item with variable length initially
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        menuBarView = MenuBarView()
        
        if let button = statusItem.button {
            button.title = ""
            menuBarView.frame = button.bounds
            menuBarView.autoresizingMask = [.width, .height]
            button.addSubview(menuBarView)
        }
        
        // Setup Menu
        let menu = NSMenu()
        menu.delegate = self
        let dashboardItem = NSMenuItem()
        dashboardItem.view = dashboard
        menu.addItem(dashboardItem)
        menu.addItem(NSMenuItem.separator())

        let ipItem = NSMenuItem(title: currentIPTitle(), action: nil, keyEquivalent: "")
        ipItem.isEnabled = false
        ipItem.isHidden = !Preferences.shared.showIPInMenu
        menu.addItem(ipItem)
        self.ipMenuItem = ipItem

        let refreshItem = NSMenuItem(title: "Refresh IP", action: #selector(refreshIP), keyEquivalent: "r")
        menu.addItem(refreshItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(settingsItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let quitItem = NSMenuItem(title: "Quit Flagship", action: #selector(quitApp), keyEquivalent: "q")
        menu.addItem(quitItem)
        
        statusItem.menu = menu
        
        // Initialize Core Components
        ipFetcher = IPFlagFetcher()
        networkMonitor = NetworkMonitor()
        
        // Wire up callbacks
        networkMonitor.onSpeedUpdate = { [weak self] upload, download in
            guard let self = self else { return }
            guard self.speedRefresh.shouldDisplaySample(seconds: Preferences.shared.menuBarRefreshSeconds) else { return }
            self.menuBarView.updateSpeeds(upload: upload, download: download)
            self.updateMenuBarWidth()
        }
        
        networkMonitor.onRatesUpdate = { [weak self] upload, download in
            self?.history.append(upload: upload, download: download)
            self?.dashboard.refresh()
        }

        ipFetcher.onIPChange = { UpdateChecker.shared.check(ipChanged: true) }
        ipFetcher.onUpdate = { [weak self] flag, ipString in
            guard let self = self else { return }
            self.currentIP = ipString
            self.menuBarView.updateFlag(flag, ip: ipString)
            self.updateMenuBarWidth()
            self.updateIPMenuItem()
        }
        
        // Listen for preference changes
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: Preferences.changedNotification, object: nil)
        
        NotificationCenter.default.addObserver(self, selector: #selector(refreshIP), name: Preferences.ipProvidersChangedNotification, object: nil)

        // Setup network change detector (uses SCDynamicStore + NWPathMonitor + interface polling)
        // to reliably detect VPN connections/disconnections from any VPN app
        networkChangeDetector = NetworkChangeDetector()
        networkChangeDetector.onNetworkChange = { [weak self] didWake in
            // Fetch immediately on network change for instant flag update
            self?.ipFetcher.fetchWithRetry()
            if didWake { UpdateChecker.shared.check(afterWake: true) }
        }
        networkChangeDetector.start()
        
        // Start monitoring immediately
        startNetworkMonitor()

        systemMonitor.onUpdate = { [weak self] cpu, memory, processes in
            guard let self = self else { return }
            self.history.append(cpu: cpu, memory: memory)
            if let processes, self.dashboard.isMenuOpen {
                self.dashboard.updateTopProcesses(processes)
            }
            self.dashboard.refresh()
            guard self.systemRefresh.shouldDisplaySample(seconds: Preferences.shared.menuBarRefreshSeconds) else { return }
            self.menuBarView.updateSystem(cpu: cpu, memory: memory)
            let temperature: String
            if cpu.temperature > 0 {
                let window = Preferences.shared.temperatureAveragingWindow
                let avgStr = window > 1 ? "\(window)s avg" : "instant"
                if cpu.isThermalSpike {
                    temperature = String(format: "CPU temperature: %.0f °C (%@, burst: %.0f °C)", cpu.temperature, avgStr, cpu.instantTemperature)
                } else {
                    temperature = String(format: "CPU temperature: %.0f °C (%@)", cpu.temperature, avgStr)
                }
            } else {
                temperature = "CPU temperature: unavailable"
            }
            let swapSummary: String
            if memory.swapUsedBytes >= 1_073_741_824 {
                swapSummary = String(format: " (%.1f GB RAM | %.1f GB Swap)", memory.ramUsedGB, memory.swapUsedGB)
            } else {
                swapSummary = String(format: " (%.1f GB RAM | %.0f MB Swap)", memory.ramUsedGB, memory.swapUsedMB)
            }
            let accessibilitySummary = [
                self.currentIP.isEmpty ? "" : "IP: \(self.currentIP)",
                String(format: "CPU: %.0f%%", cpu.usagePercent),
                String(format: "Memory: %.1f / %.1f GB%@", memory.usedGB, memory.totalGB, swapSummary),
                temperature
            ].filter { !$0.isEmpty }.joined(separator: "\n")
            self.menuBarView.setAccessibilityLabel(accessibilitySummary)
            self.updateMenuBarWidth()
        }
        processMonitor.onBackgroundSnapshot = { [weak self] snapshot in
            guard let self, !self.dashboard.isMenuOpen else { return }
            self.dashboard.updateTopProcesses(snapshot)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            delegate.processMonitor.powerChanged()
            delegate.dashboard.refreshBatteryStatus()
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        processMonitor.start()
        systemMonitor.start(processMonitor: processMonitor)

        // Trigger an initial fetch
        ipFetcher.fetch()
        
        // Setup repeating fetch for IP (every 60 seconds as safety net)
        let ipTimer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.ipFetcher.fetch() }
        RunLoop.main.add(ipTimer, forMode: .common)
    }
    
    @objc func preferencesChanged() {
        startNetworkMonitor()
        menuBarView.applyPreferences()
        dashboard.applyPreferences()
        updateMenuBarWidth()
        updateIPMenuItem()

        // If the Settings window is not currently on screen, drop the cached
        // controller so the next openSettings() rebuilds it from the (possibly
        // reset) preferences. Avoids showing stale toggle/dropdown state after
        // "Reset to Defaults" closed the window.
        if settingsController?.window?.isVisible != true {
            settingsController = nil
        }
    }
    
    private func updateMenuBarWidth() {
        let optimalLength = menuBarView.calculateOptimalWidth()
        statusItem.length = optimalLength
    }
    
    private func currentIPTitle() -> String {
        if currentIP.isEmpty || currentIP == "..." {
            return "IP: ..."
        } else if currentIP.contains("Checking") {
            return "IP: Checking…"
        } else if currentIP.contains("unavailable") {
            return "IP: Unavailable"
        } else {
            return "IP: \(currentIP)"
        }
    }

    private func updateIPMenuItem() {
        guard let ipMenuItem = ipMenuItem else { return }
        ipMenuItem.title = currentIPTitle()
        ipMenuItem.isEnabled = false
        ipMenuItem.isHidden = !Preferences.shared.showIPInMenu
    }
    
    private func startNetworkMonitor() {
        let prefs = Preferences.shared
        guard !monitorStarted || monitorInterface != prefs.lockedInterface else { return }
        monitorStarted = true
        monitorInterface = prefs.lockedInterface
        speedRefresh = MenuBarRefresh()
        networkMonitor.start()
    }
    
    @objc func openSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController { [weak self] in
                self?.processMonitor.resetEnergy { result in
                    switch result {
                    case .success(let active):
                        self?.dashboard.clearEnergyResults(active: active)
                    case .failure(let error):
                        NSAlert(error: error).runModal()
                    }
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    func menuWillOpen(_ menu: NSMenu) {
        dashboard.isMenuOpen = true
        dashboard.needsDisplay = true
        processMonitor.menuWillOpen()
        updateIPMenuItem()
    }

    func menuDidClose(_ menu: NSMenu) {
        dashboard.isMenuOpen = false
        processMonitor.menuDidClose()
    }

    @objc func refreshIP() {
        ipFetcher.fetch(force: true)
        updateIPMenuItem()
    }

    @objc private func willSleep() {
        processMonitor.flushEnergy()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        systemMonitor.stop()
        processMonitor.stop()
    }

    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

