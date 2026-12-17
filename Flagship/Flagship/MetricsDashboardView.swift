import Cocoa
import IOKit
import IOKit.ps

final class MetricsDashboardView: NSView {
    let history: MetricsHistory
    var isMenuOpen = false {
        didSet {
            stopMomentumScroll()
            if isMenuOpen {
                processScrollOffset = 0
                refreshBatteryStatus()
                layoutHeaderRightItems()
                installScrollMonitor()
            } else {
                processScrollOffset = 0
                isDraggingProcessList = false
                resetHoverCursorIfNeeded()
                removeScrollMonitor()
            }
        }
    }
    override var isFlipped: Bool { true }

    private struct BatteryStatus: Equatable {
        let percent: Int
        let isLowBattery: Bool
        let onACPower: Bool
        let isCharging: Bool
        /// Estimated minutes remaining (to 80% / 100% when charging, or to empty when discharging).
        let estimatedMinutes: Int?
    }

    private var topProcesses: TopProcessesSnapshot?
    private var selectedCategory: ProcessCategory = .energy
    private var batteryStatus: BatteryStatus?
    private var processScrollOffset: CGFloat = 0
    private var scrollMonitor: Any?
    private var lastScrollEventTimestamp: TimeInterval = -1
    private var isDraggingProcessList = false
    private var isHoveringScrollableList = false
    private var hoverTrackingArea: NSTrackingArea?
    private var momentumTimer: Timer?
    private var momentumVelocity: CGFloat = 0
    private var momentumLastTick: CFTimeInterval = 0
    private static let viewWidth: CGFloat = 392
    /// Vertical space occupied by the tiles (cards + gap before the divider).
    private static let cardsBlockHeight: CGFloat = 232
    private static let cardInset: CGFloat = 10
    private static let cardSpacing: CGFloat = 10
    private static let cardWidth: CGFloat = (viewWidth - cardInset * 2 - cardSpacing) / 2
    private static let cardCornerRadius: CGFloat = 14
    private static let processListTopY: CGFloat = 300
    private static let processRowHeight: CGFloat = 21
    private static let processListBottomPadding: CGFloat = 3
    private static let processEdgeFadeHeight: CGFloat = 24
    private static let nonPreciseScrollLineStep: CGFloat = 14
    private static let headerRightX: CGFloat = viewWidth - 14
    private static let headerUpdateGap: CGFloat = 8
    private static let chargingDiameter: CGFloat = 16
    private static let chargingGap: CGFloat = 5
    /// Exact yellow used by the macOS status bar battery indicator in Low Power Mode.
    private static let lowPowerYellow = NSColor(srgbRed: 1.0, green: 220.0 / 255.0, blue: 0.0, alpha: 1.0)
    private let headerToggleRect = NSRect(x: 0, y: 0, width: 200, height: 30)
    private let updateButton = UpdateChecker.makeButton()

    private var isCollapsed: Bool { Preferences.shared.liveActivityCollapsed }
    /// Shift applied to the "top processes" section when tiles are hidden.
    private var sectionOffset: CGFloat { isCollapsed ? -Self.cardsBlockHeight : 0 }
    private var tabContainerRect: NSRect {
        NSRect(x: Self.headerRightX - 162, y: 273 + sectionOffset, width: 162, height: 21)
    }
    private var processListHeight: CGFloat {
        CGFloat(Preferences.shared.topProcessesVisibleCount) * Self.processRowHeight
    }
    private var fullHeight: CGFloat {
        Self.processListTopY + processListHeight + Self.processListBottomPadding
    }
    private var processListRect: NSRect {
        NSRect(x: 0, y: Self.processListTopY + sectionOffset, width: bounds.width, height: processListHeight)
    }
    private var processScrollHitRect: NSRect {
        let topY = Self.processListTopY + sectionOffset
        return NSRect(x: 0, y: topY, width: bounds.width, height: max(processListHeight, bounds.maxY - topY))
    }
    private var currentProcessItems: [ProcessDisplayItem] {
        switch selectedCategory {
        case .cpu: return topProcesses?.cpu ?? []
        case .memory: return topProcesses?.memory ?? []
        case .energy: return topProcesses?.energy ?? []
        }
    }
    private var maxProcessScrollOffset: CGFloat {
        let contentHeight = CGFloat(currentProcessItems.count) * Self.processRowHeight
        return max(0, contentHeight - processListHeight)
    }

    init(history: MetricsHistory) {
        self.history = history
        let initialHeight = Self.processListTopY
            + CGFloat(Preferences.shared.topProcessesVisibleCount) * Self.processRowHeight
            + Self.processListBottomPadding
        super.init(frame: NSRect(x: 0, y: 0, width: Self.viewWidth, height: initialHeight))
        appearance = NSAppearance(named: .darkAqua)
        applyCollapsedLayout()
        batteryStatus = Self.readBatteryStatus()
        updateButton.isHidden = !UpdateChecker.shared.updateAvailable
        addSubview(updateButton)
        layoutHeaderRightItems()
        NotificationCenter.default.addObserver(self, selector: #selector(updateAvailabilityChanged), name: UpdateChecker.changedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(powerStateChanged), name: NSNotification.Name.NSProcessInfoPowerStateDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: Preferences.changedNotification, object: nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Live CPU, memory, temperature, network history and top active processes")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        stopMomentumScroll()
        removeScrollMonitor()
        NotificationCenter.default.removeObserver(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self = self, self.isMenuOpen, let window = self.window, window.isVisible else {
                return event
            }
            let mouseScreen = NSEvent.mouseLocation
            guard window.frame.contains(mouseScreen) else { return event }
            let windowPoint = window.convertPoint(fromScreen: mouseScreen)
            let localPoint = self.convert(windowPoint, from: nil)
            guard self.processScrollHitRect.contains(localPoint) else { return event }
            self.handleProcessScroll(event)
            return nil
        }
    }

    private func removeScrollMonitor() {
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
            scrollMonitor = nil
        }
    }

    private func handleProcessScroll(_ event: NSEvent) {
        guard event.timestamp != lastScrollEventTimestamp else { return }
        lastScrollEventTimestamp = event.timestamp
        stopMomentumScroll()

        let maxOffset = maxProcessScrollOffset
        guard maxOffset > 0 else {
            if processScrollOffset != 0 {
                processScrollOffset = 0
                needsDisplay = true
            }
            return
        }

        let rawDelta = event.scrollingDeltaY
        guard rawDelta != 0 else { return }
        let delta = event.hasPreciseScrollingDeltas ? rawDelta : rawDelta * Self.nonPreciseScrollLineStep
        let nextOffset = min(maxOffset, max(0, processScrollOffset - delta))
        if abs(nextOffset - processScrollOffset) > 0.01 {
            processScrollOffset = nextOffset
            needsDisplay = true
        }
    }

    @objc private func updateAvailabilityChanged() {
        updateButton.isHidden = !UpdateChecker.shared.updateAvailable
        layoutHeaderRightItems()
    }

    @objc private func powerStateChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isMenuOpen else { return }
            self.needsDisplay = true
        }
    }

    private static func readBatteryStatus() -> BatteryStatus? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey] as? Int, maxCap > 0 else {
                continue
            }
            let percent = max(0, min(100, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
            let onACPower = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
            let isLowBattery = percent <= 20 || IOPSGetBatteryWarningLevel() != kIOPSLowBatteryWarningNone
            let estimatedMinutes = estimateBatteryMinutes(
                percent: percent,
                onACPower: onACPower,
                isCharging: isCharging,
                timeToEmpty: desc[kIOPSTimeToEmptyKey] as? Int,
                timeToFull: desc[kIOPSTimeToFullChargeKey] as? Int
            )
            return BatteryStatus(percent: percent, isLowBattery: isLowBattery,
                                 onACPower: onACPower, isCharging: isCharging,
                                 estimatedMinutes: estimatedMinutes)
        }
        return nil
    }

    private static func readSmartBatteryMetrics() -> (rawCurrent: Int, rawMax: Int, amperage: Int)? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        guard let rawCurrent = props["AppleRawCurrentCapacity"] as? Int,
              let rawMax = props["AppleRawMaxCapacity"] as? Int, rawMax > 0,
              let amperage = props["InstantAmperage"] as? Int else {
            return nil
        }
        return (rawCurrent, rawMax, amperage)
    }

    private static func estimateBatteryMinutes(
        percent: Int,
        onACPower: Bool,
        isCharging: Bool,
        timeToEmpty: Int?,
        timeToFull: Int?
    ) -> Int? {
        if isCharging {
            let target = Preferences.shared.batteryChargeTarget
            guard percent < target else { return nil }
            if target == 100 {
                if let full = timeToFull, full > 0, full < 6000 {
                    return full
                }
                if let smart = readSmartBatteryMetrics(), smart.amperage > 50 {
                    let remainingMAh = max(0.0, Double(smart.rawMax) - Double(smart.rawCurrent))
                    let mins = Int((remainingMAh / Double(smart.amperage) * 60.0).rounded())
                    if mins > 0 && mins < 6000 { return mins }
                }
                return nil
            } else {
                if let smart = readSmartBatteryMetrics(), smart.amperage > 50 {
                    let targetMAh = Double(smart.rawMax) * (Double(target) / 100.0)
                    let remainingMAh = max(0.0, targetMAh - Double(smart.rawCurrent))
                    let mins = Int((remainingMAh / Double(smart.amperage) * 60.0).rounded())
                    if mins > 0 && mins < 6000 { return mins }
                }
                if let full = timeToFull, full > 0, full < 6000, percent < 100 {
                    let ratio = Double(target - percent) / Double(100 - percent)
                    let cvFactor = target <= 85 ? 0.72 : 0.85
                    let mins = max(1, Int((Double(full) * ratio * cvFactor).rounded()))
                    return mins
                }
                return nil
            }
        }

        if !onACPower {
            if let empty = timeToEmpty, empty > 0, empty < 6000 {
                return empty
            }
            if let smart = readSmartBatteryMetrics(), smart.amperage < -50 {
                let mins = Int((Double(smart.rawCurrent) / Double(-smart.amperage) * 60.0).rounded())
                if mins > 0 && mins < 6000 { return mins }
            }
        }
        return nil
    }

    private static let batteryTimeGap: CGFloat = 6

    private func batteryTimeDisplay(for battery: BatteryStatus?) -> (text: String, weight: NSFont.Weight)? {
        guard Preferences.shared.showBatteryTimeEstimate,
              let battery = battery, let mins = battery.estimatedMinutes, mins > 0 else { return nil }
        let hours = mins / 60
        let remMins = mins % 60
        if battery.isCharging {
            let text = hours > 0 ? "~\(hours)H \(remMins)M" : "~\(remMins)M"
            return (text, .semibold)
        } else {
            let text = hours > 0 ? (remMins > 0 ? "\(hours)h \(remMins)m" : "\(hours)h") : "\(remMins)m"
            return (text, .medium)
        }
    }

    private func batteryTimeWidth(for battery: BatteryStatus?) -> CGFloat {
        guard let display = batteryTimeDisplay(for: battery) else { return 0 }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: display.weight)
        return ceil((display.text as NSString).size(withAttributes: [.font: font]).width)
    }

    private func batteryTextWidth(for percent: Int?) -> CGFloat {
        guard let percent = percent else { return 0 }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        return ceil(("\(percent)%" as NSString).size(withAttributes: [.font: font]).width)
    }

    private func batteryIndicatorWidth(for mode: BatteryDisplayMode, battery: BatteryStatus?) -> CGFloat {
        guard mode != .off else { return 0 }
        let textWidth = batteryTextWidth(for: battery?.percent)
        guard textWidth > 0 else { return 0 }
        let timeWidth = batteryTimeWidth(for: battery)
        let extraTime = timeWidth > 0 ? (Self.batteryTimeGap + timeWidth) : 0
        switch mode {
        case .off:
            return 0
        case .percent:
            return textWidth + extraTime
        case .ringAndPercent:
            return textWidth + Self.chargingGap + Self.chargingDiameter + extraTime
        }
    }

    private func layoutHeaderRightItems() {
        let updateSize = updateButton.fittingSize
        let updateWidth = ceil(updateSize.width)
        let updateHeight = ceil(updateSize.height)
        let indicatorWidth = batteryIndicatorWidth(
            for: Preferences.shared.batteryDisplayMode,
            battery: batteryStatus
        )
        let updateX = indicatorWidth > 0
            ? Self.headerRightX - indicatorWidth - Self.headerUpdateGap - updateWidth
            : Self.headerRightX - updateWidth
        updateButton.frame = NSRect(x: updateX, y: 8, width: updateWidth, height: updateHeight)
    }

    func applyPreferences() {
        refreshBatteryStatus()
        layoutHeaderRightItems()
        needsDisplay = true
    }

    private func refreshBatteryStatus() {
        let latest = Self.readBatteryStatus()
        if latest != batteryStatus {
            batteryStatus = latest
            layoutHeaderRightItems()
            needsDisplay = true
        }
    }

    private func drawBatteryRing(_ battery: BatteryStatus, textX: CGFloat, color: NSColor) {
        let radius = Self.chargingDiameter / 2
        let center = NSPoint(x: textX - Self.chargingGap - radius, y: 16)
        let ring = NSBezierPath()
        ring.lineWidth = 1.5
        ring.appendArc(withCenter: center, radius: radius - ring.lineWidth / 2,
                       startAngle: -90, endAngle: 270)
        color.withAlphaComponent(0.2).setStroke()
        ring.stroke()
        if battery.percent > 0 {
            ring.removeAllPoints()
            ring.appendArc(withCenter: center, radius: radius - ring.lineWidth / 2,
                           startAngle: -90, endAngle: -90 + 3.6 * CGFloat(battery.percent))
            color.setStroke()
            ring.stroke()
        }

        guard battery.onACPower else { return }
        let symbol = battery.isCharging ? "bolt.fill" : "powerplug.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let scale = min(12 / icon.size.width, 10 / icon.size.height)
            let width = icon.size.width * scale
            let height = icon.size.height * scale
            let rect = NSRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func applyCollapsedLayout() {
        let height = fullHeight + sectionOffset
        if frame.height != height || frame.width != Self.viewWidth {
            setFrameSize(NSSize(width: Self.viewWidth, height: height))
        }
    }

    @objc private func preferencesChanged() {
        applyCollapsedLayout()
        processScrollOffset = min(maxProcessScrollOffset, max(0, processScrollOffset))
        needsDisplay = true
    }

    private func toggleCollapsed() {
        Preferences.shared.liveActivityCollapsed.toggle()
        applyCollapsedLayout()
        needsDisplay = true
    }

    private func drawDisclosureTriangle(at origin: NSPoint, expanded: Bool) {
        let path = NSBezierPath()
        if expanded {
            path.move(to: NSPoint(x: origin.x, y: origin.y))
            path.line(to: NSPoint(x: origin.x + 8, y: origin.y))
            path.line(to: NSPoint(x: origin.x + 4, y: origin.y + 5))
        } else {
            path.move(to: NSPoint(x: origin.x + 1, y: origin.y - 1))
            path.line(to: NSPoint(x: origin.x + 6, y: origin.y + 2.5))
            path.line(to: NSPoint(x: origin.x + 1, y: origin.y + 6))
        }
        path.close()
        NSColor.secondaryLabelColor.setFill()
        path.fill()
    }

    func updateTopProcesses(_ snapshot: TopProcessesSnapshot) {
        self.topProcesses = snapshot
        processScrollOffset = min(maxProcessScrollOffset, max(0, processScrollOffset))
        if isMenuOpen { needsDisplay = true }
    }

    func refresh() {
        if isMenuOpen {
            refreshBatteryStatus()
            needsDisplay = true
        }
    }

    private func label(_ text: String, rect: NSRect, size: CGFloat = 10,
                       weight: NSFont.Weight = .regular, color: NSColor = .secondaryLabelColor,
                       alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: rect, withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: paragraph
        ])
    }

    private func color(_ value: Double, warning: Double, high: Double) -> NSColor {
        MetricColors.level(value, warning: warning, high: high)
    }

    override func draw(_ dirtyRect: NSRect) {
        let now = Date.timeIntervalSinceReferenceDate
        let system = history.system.filter { $0.time >= now - history.duration }
        let network = history.network.filter { $0.time >= now - history.duration }
        let latest = system.last.flatMap { now - $0.time < 10 ? $0 : nil }
        let net = network.last.flatMap { now - $0.time < 15 ? $0 : nil }
        drawDisclosureTriangle(at: NSPoint(x: 14, y: 14), expanded: !isCollapsed)
        label("LIVE ACTIVITY", rect: NSRect(x: 28, y: 10, width: 186, height: 16),
              size: 10, weight: .semibold, color: .labelColor)
        let batteryMode = Preferences.shared.batteryDisplayMode
        if batteryMode != .off, let battery = batteryStatus {
            let batteryText = "\(battery.percent)%"
            let batteryWidth = batteryTextWidth(for: battery.percent)
            let timeDisplay = batteryTimeDisplay(for: battery)
            let timeWidth = batteryTimeWidth(for: battery)
            let percentRightEdge = timeWidth > 0
                ? Self.headerRightX - timeWidth - Self.batteryTimeGap
                : Self.headerRightX
            let batteryColor: NSColor
            if ProcessInfo.processInfo.isLowPowerModeEnabled {
                batteryColor = Self.lowPowerYellow
            } else if battery.isLowBattery {
                batteryColor = .systemRed
            } else {
                batteryColor = .systemGreen
            }
            if batteryMode == .ringAndPercent {
                drawBatteryRing(battery, textX: percentRightEdge - batteryWidth, color: batteryColor)
            }
            label(batteryText,
                  rect: NSRect(x: percentRightEdge - batteryWidth, y: 10, width: batteryWidth, height: 16),
                  size: 10, weight: .semibold, color: batteryColor, alignment: .right)
            if let timeDisplay = timeDisplay, timeWidth > 0 {
                label(timeDisplay.text,
                      rect: NSRect(x: Self.headerRightX - timeWidth, y: 10, width: timeWidth, height: 16),
                      size: 10, weight: timeDisplay.weight, color: .secondaryLabelColor, alignment: .right)
            }
        }
        if !isCollapsed {
            let leftCardX = Self.cardInset
            let rightCardX = Self.cardInset + Self.cardWidth + Self.cardSpacing
            let cpuRect = NSRect(x: leftCardX, y: 34, width: Self.cardWidth, height: 106)
            let ramRect = NSRect(x: rightCardX, y: 34, width: Self.cardWidth, height: 106)
            let tempRect = NSRect(x: leftCardX, y: 150, width: Self.cardWidth, height: 106)
            let netRect = NSRect(x: rightCardX, y: 150, width: Self.cardWidth, height: 106)
            let cpuColor = color(latest?.cpu ?? 0, warning: 50, high: 80)
            let ramColor = MetricColors.memoryLevel(latest?.pressure)
            let tempColor = color(latest?.temperature ?? 0, warning: 70, high: 90)

            card(cpuRect, icon: "cpu", title: "CPU",
                 value: latest.map { String(format: "%.0f%%", $0.cpu) } ?? "—", tint: cpuColor)
            let ramGB = latest?.ramUsedGB ?? (latest?.memoryGB ?? 0)
            let swapMB = latest?.swapUsedMB ?? 0
            let totalUsedGB = latest?.memoryGB ?? ramGB

            let ramTrailing: String
            if latest != nil {
                let ramText = ramGB >= 1 ? String(format: "%.1fGB", ramGB) : String(format: "%.0fMB", ramGB * 1024)
                let swapText = swapMB >= 1024 ? String(format: "%.1fGB", swapMB / 1024) : String(format: "%.0fMB", swapMB)
                ramTrailing = "\(ramText) + \(swapText) swap"
            } else {
                ramTrailing = ""
            }
            card(ramRect, icon: "memorychip", title: "MEMORY", headerTrailing: ramTrailing,
                 value: latest.map { _ in String(format: "%.1f GB", totalUsedGB) } ?? "—",
                 tint: ramColor)
            card(tempRect, icon: "thermometer.medium", title: "CPU TEMP",
                 value: latest?.temperature.map { String(format: "%.0f °C", $0) } ?? "—",
                 tint: tempColor)
            card(netRect, icon: "network", title: "NETWORK", value: "", tint: .systemBlue)
            let netColumnWidth = (netRect.width - 22) / 2
            label(net.map { "↓ " + NetworkMonitor.formatSpeed($0.download) } ?? "↓ —",
                  rect: NSRect(x: netRect.minX + 11, y: netRect.minY + 30, width: netColumnWidth, height: 18),
                  size: 11, weight: .medium, color: .systemBlue, alignment: .left)
            label(net.map { "↑ " + NetworkMonitor.formatSpeed($0.upload) } ?? "↑ —",
                  rect: NSRect(x: netRect.minX + 11 + netColumnWidth, y: netRect.minY + 30, width: netColumnWidth, height: 18),
                  size: 11, weight: .medium, color: .systemPurple, alignment: .right)

            plot(system.map { ($0.time, Optional($0.cpu)) }, in: plotRect(cpuRect), maxValue: 100, now: now, fill: true) {
                self.color($0, warning: 50, high: 80)
            }
            let pressureByTime = system.reduce(into: [TimeInterval: MemoryPressureLevel]()) { result, sample in
                result[sample.time] = sample.pressure
            }
            plot(system.map { ($0.time, Optional($0.memoryGB)) }, in: plotRect(ramRect),
                 maxValue: system.last?.totalMemoryGB ?? 1, now: now, fill: true,
                 colorAtTime: { MetricColors.memoryLevel(pressureByTime[$0]) }) { _ in .labelColor }
            plot(system.map { ($0.time, $0.temperature) }, in: plotRect(tempRect), maxValue: 110, now: now, fill: true) {
                self.color($0, warning: 70, high: 90)
            }
            let netMax = max(1000, network.map { max($0.upload, $0.download) }.max() ?? 0) * 1.1
            plot(network.map { ($0.time, Optional($0.download)) }, in: plotRect(netRect), maxValue: netMax, now: now,
                 grid: true, maxGap: 15) { _ in .systemBlue }
            plot(network.map { ($0.time, Optional($0.upload)) }, in: plotRect(netRect), maxValue: netMax, now: now,
                 grid: false, maxGap: 15) { _ in .systemPurple }
        }

        // ==========================================
        // TOP PROCESSES SECTION
        // ==========================================

        // Divider
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        let divider = NSBezierPath()
        divider.move(to: NSPoint(x: 14, y: 266 + sectionOffset))
        divider.line(to: NSPoint(x: Self.headerRightX, y: 266 + sectionOffset))
        divider.lineWidth = 0.5
        divider.stroke()

        // Section Title
        let sectionTitle: String
        if selectedCategory == .energy {
            let win = Preferences.shared.energyAveragingWindow
            if Preferences.shared.energySinceUnplug, let mins = topProcesses?.energySinceUnplugMinutes {
                sectionTitle = mins >= 60 ? "TOP PROCESSES · \(mins / 60)H \(mins % 60)M" : "TOP PROCESSES · \(mins)M"
            } else if win >= 3600 {
                let hours = win / 3600
                sectionTitle = "TOP PROCESSES · \(hours)H"
            } else {
                let mins = win / 60
                sectionTitle = "TOP PROCESSES · \(mins)M"
            }
        } else if selectedCategory == .memory, Preferences.shared.showSwapInTopProcesses, let swapMB = latest?.swapUsedMB {
            let swapText = swapMB >= 1024 ? String(format: "%.1f GB", swapMB / 1024) : String(format: "%.0f MB", swapMB)
            sectionTitle = "TOP PROCESSES · SWAP \(swapText)"
        } else {
            sectionTitle = "TOP PROCESSES"
        }
        label(sectionTitle, rect: NSRect(x: 14, y: 276 + sectionOffset, width: tabContainerRect.minX - 22, height: 16),
              size: 10, weight: .semibold, color: .labelColor)

        // Segmented Pill Control (CPU / RAM / Energy)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: tabContainerRect, xRadius: 5.5, yRadius: 5.5).fill()

        let categories = ProcessCategory.allCases
        let segWidth = tabContainerRect.width / CGFloat(categories.count)
        for (idx, cat) in categories.enumerated() {
            let isSelected = (selectedCategory == cat)
            let tabX = tabContainerRect.minX + CGFloat(idx) * segWidth
            let tabRect = NSRect(x: tabX, y: tabContainerRect.minY, width: segWidth, height: tabContainerRect.height)

            if isSelected {
                NSColor.labelColor.withAlphaComponent(0.13).setFill()
                let pillRect = NSRect(x: tabRect.minX + 1.5, y: tabRect.minY + 1.5, width: tabRect.width - 3.0, height: tabRect.height - 3.0)
                NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4).fill()
            }

            label(cat.title,
                  rect: NSRect(x: tabRect.minX, y: tabRect.minY + 3.0, width: tabRect.width, height: 14),
                  size: 9.5,
                  weight: isSelected ? .medium : .regular,
                  color: isSelected ? .labelColor : .secondaryLabelColor,
                  alignment: .center)
        }

        // Process Rows
        let items = currentProcessItems
        let listRect = processListRect

        if items.isEmpty {
            label("Sampling active processes…", rect: NSRect(x: 14, y: listRect.midY - 8, width: Self.viewWidth - 28, height: 16),
                  size: 10, color: .tertiaryLabelColor, alignment: .center)
        } else {
            let maxOffset = max(0, CGFloat(items.count) * Self.processRowHeight - listRect.height)
            let scrollOffset = min(maxOffset, max(0, processScrollOffset))
            processScrollOffset = scrollOffset

            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.clip(to: listRect)
                ctx.beginTransparencyLayer(in: listRect, auxiliaryInfo: nil)
                drawProcessRows(items, in: listRect, scrollOffset: scrollOffset)
                drawProcessListEdgeFade(in: ctx, rect: listRect, scrollOffset: scrollOffset, maxOffset: maxOffset)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            } else {
                drawProcessRows(items, in: listRect, scrollOffset: scrollOffset)
            }
        }
    }

    private func drawProcessRows(_ items: [ProcessDisplayItem], in listRect: NSRect, scrollOffset: CGFloat) {
        for (i, item) in items.enumerated() {
            let rowY = listRect.minY + CGFloat(i) * Self.processRowHeight - scrollOffset
            if rowY + Self.processRowHeight <= listRect.minY || rowY >= listRect.maxY {
                continue
            }

            // 1. Icon (16x16)
            let iconRect = NSRect(x: 14, y: rowY + 1.5, width: 16, height: 16)
            if let icon = item.icon {
                icon.draw(in: iconRect)
            } else {
                NSColor.labelColor.withAlphaComponent(0.15).setFill()
                NSBezierPath(ovalIn: iconRect.insetBy(dx: 1, dy: 1)).fill()
            }

            // 2. Name (width expanded for better readability)
            let nameRect = NSRect(x: 36, y: rowY + 2, width: 152, height: 15)
            label(item.name, rect: nameRect, size: 10.5, weight: .regular, color: .labelColor)

            // 3. Wide Visual Gauge Bar
            let barRect = NSRect(x: 194, y: rowY + 7, width: 124, height: 5.5)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 2.75, yRadius: 2.75).fill()

            let fillWidth = max(2.5, min(barRect.width, barRect.width * CGFloat(item.fraction)))
            let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: fillWidth, height: barRect.height)
            let cornerRadius = min(fillWidth / 2.0, 2.75)

            let gaugeColor: NSColor
            switch selectedCategory {
            case .cpu:
                if item.normalizedCpuPercent >= 50.0 {
                    gaugeColor = .systemRed
                } else if item.normalizedCpuPercent >= 25.0 {
                    gaugeColor = .systemOrange
                } else {
                    gaugeColor = NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
                }
            case .memory:
                if item.fraction >= 0.40 {
                    gaugeColor = .systemOrange
                } else if item.fraction >= 0.20 {
                    gaugeColor = .systemPurple
                } else {
                    gaugeColor = .systemBlue
                }
            case .energy:
                // Color by absolute drain rate (% of battery per hour)
                if item.energyRatePerHour >= 8.0 {
                    gaugeColor = NSColor(srgbRed: 1.0, green: 0.25, blue: 0.40, alpha: 1.0)
                } else if item.energyRatePerHour >= 3.0 {
                    gaugeColor = .systemOrange
                } else {
                    gaugeColor = .systemTeal
                }
            }

            gaugeColor.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()

            // 4. Formatted Value
            let valRect = NSRect(x: Self.headerRightX - 54, y: rowY + 2, width: 54, height: 15)
            label(item.formattedValue, rect: valRect,
                  size: 10, weight: .medium, color: .secondaryLabelColor, alignment: .right)
        }
    }

    private func drawProcessListEdgeFade(in ctx: CGContext, rect: NSRect, scrollOffset: CGFloat, maxOffset: CGFloat) {
        guard maxOffset > 0 else { return }
        let fadeHeight = min(Self.processEdgeFadeHeight, rect.height * 0.45)
        guard fadeHeight > 0, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return }

        let locations: [CGFloat] = [0.0, 0.5, 1.0]

        ctx.saveGState()
        ctx.setBlendMode(.destinationOut)

        let topFadeAlpha = min(1.0, scrollOffset / fadeHeight)
        if topFadeAlpha > 0.001 {
            let colors = [
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: topFadeAlpha),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: topFadeAlpha * 0.35),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.0)
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: rect.minX, y: rect.minY),
                    end: CGPoint(x: rect.minX, y: rect.minY + fadeHeight),
                    options: []
                )
            }
        }

        let bottomRemaining = maxOffset - scrollOffset
        let bottomFadeAlpha = min(1.0, bottomRemaining / fadeHeight)
        if bottomFadeAlpha > 0.001 {
            let colors = [
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: bottomFadeAlpha),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: bottomFadeAlpha * 0.35),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.0)
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: rect.minX, y: rect.maxY),
                    end: CGPoint(x: rect.minX, y: rect.maxY - fadeHeight),
                    options: []
                )
            }
        }

        ctx.restoreGState()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)

        // 0. Collapse / expand the tiles
        if headerToggleRect.contains(loc) {
            toggleCollapsed()
            return
        }

        // 1. Tab switching (swallow event so NSMenu does not dismiss)
        if tabContainerRect.contains(loc) {
            stopMomentumScroll()
            let segWidth = tabContainerRect.width / CGFloat(ProcessCategory.allCases.count)
            let index = Int((loc.x - tabContainerRect.minX) / segWidth)
            if let cat = ProcessCategory(rawValue: index), cat != selectedCategory {
                selectedCategory = cat
                processScrollOffset = 0
                needsDisplay = true
            }
            return
        }

        // 2. Drag-to-scroll on process list
        if processScrollHitRect.contains(loc), maxProcessScrollOffset > 0 {
            handleProcessDragScroll(startingWith: event)
            return
        }

        // Clicking on process rows does nothing; pass other clicks to super
        super.mouseDown(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        updateHoverCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        resetHoverCursorIfNeeded()
    }

    override func cursorUpdate(with event: NSEvent) {
        updateHoverCursor(for: event)
    }

    private func updateHoverCursor(for event: NSEvent) {
        guard isMenuOpen, !isDraggingProcessList else { return }
        let loc = convert(event.locationInWindow, from: nil)
        updateHoverCursor(at: loc)
    }

    private func updateHoverCursor(at localPoint: NSPoint) {
        let shouldShowHand = isMenuOpen && !isDraggingProcessList && maxProcessScrollOffset > 0 && processScrollHitRect.contains(localPoint)
        if shouldShowHand {
            isHoveringScrollableList = true
            NSCursor.openHand.set()
        } else if isHoveringScrollableList {
            isHoveringScrollableList = false
            NSCursor.arrow.set()
        }
    }

    private func resetHoverCursorIfNeeded() {
        guard isHoveringScrollableList else { return }
        isHoveringScrollableList = false
        NSCursor.arrow.set()
    }

    private func handleProcessDragScroll(startingWith startEvent: NSEvent) {
        stopMomentumScroll()
        guard let window = self.window else { return }

        isDraggingProcessList = true
        NSCursor.closedHand.push()
        defer {
            isDraggingProcessList = false
            NSCursor.pop()
            let currentLocal = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            updateHoverCursor(at: currentLocal)
        }

        var lastY = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil).y
        var lastTime = startEvent.timestamp
        var velocity: CGFloat = 0

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { [weak self] event, stop in
            guard let self = self, self.isMenuOpen, let event = event else {
                stop.pointee = true
                return
            }

            switch event.type {
            case .leftMouseDragged:
                let currentY = self.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil).y
                let stepDelta = lastY - currentY
                let maxOffset = self.maxProcessScrollOffset
                let nextOffset = min(maxOffset, max(0, self.processScrollOffset + stepDelta))
                if abs(nextOffset - self.processScrollOffset) > 0.01 {
                    self.processScrollOffset = nextOffset
                    self.needsDisplay = true
                }

                let dt = event.timestamp - lastTime
                if dt > 0.0001 {
                    let instantVelocity = stepDelta / CGFloat(dt)
                    velocity = velocity * 0.4 + instantVelocity * 0.6
                    lastTime = event.timestamp
                }
                lastY = currentY

            case .leftMouseUp:
                stop.pointee = true
                if event.timestamp - lastTime <= 0.08, abs(velocity) > 60 {
                    self.startMomentumScroll(initialVelocity: velocity)
                }

            default:
                break
            }
        }
    }

    private func startMomentumScroll(initialVelocity: CGFloat) {
        stopMomentumScroll()
        guard isMenuOpen, maxProcessScrollOffset > 0 else { return }

        momentumVelocity = max(-2400, min(2400, initialVelocity))
        momentumLastTick = CACurrentMediaTime()

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            self?.stepMomentumScroll()
        }
        RunLoop.main.add(timer, forMode: .common)
        momentumTimer = timer
    }

    private func stepMomentumScroll() {
        guard isMenuOpen else {
            stopMomentumScroll()
            return
        }
        let maxOffset = maxProcessScrollOffset
        guard maxOffset > 0 else {
            stopMomentumScroll()
            return
        }

        let now = CACurrentMediaTime()
        let dt = min(0.05, max(0.001, now - momentumLastTick))
        momentumLastTick = now

        let nextOffset = min(maxOffset, max(0, processScrollOffset + momentumVelocity * CGFloat(dt)))
        let moved = abs(nextOffset - processScrollOffset)
        processScrollOffset = nextOffset
        if moved > 0.01 {
            needsDisplay = true
        }

        // Smooth exponential deceleration
        momentumVelocity *= CGFloat(pow(0.0015, dt))

        let hitBoundary = (nextOffset <= 0 && momentumVelocity < 0) || (nextOffset >= maxOffset && momentumVelocity > 0)
        if hitBoundary || abs(momentumVelocity) < 15 {
            stopMomentumScroll()
        }
    }

    private func stopMomentumScroll() {
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumVelocity = 0
    }

    override func scrollWheel(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        guard processScrollHitRect.contains(loc) else {
            super.scrollWheel(with: event)
            return
        }
        handleProcessScroll(event)
    }

    private func drawCardSurface(in rect: NSRect) {
        let radius = Self.cardCornerRadius
        NSColor.white.withAlphaComponent(0.055).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()

        guard let ctx = NSGraphicsContext.current?.cgContext,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(
                  colorsSpace: colorSpace,
                  colors: [
                      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14),
                      CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.04)
                  ] as CFArray,
                  locations: [0.0, 1.0]
              ) else {
            return
        }

        ctx.saveGState()
        let lineWidth: CGFloat = 0.75
        let inset = lineWidth / 2
        let strokeRect = rect.insetBy(dx: inset, dy: inset)
        let strokeRadius = max(0, radius - inset)
        let strokePath = CGPath(
            roundedRect: strokeRect,
            cornerWidth: strokeRadius,
            cornerHeight: strokeRadius,
            transform: nil
        )
        ctx.addPath(strokePath)
        ctx.setLineWidth(lineWidth)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.midX, y: rect.minY),
            end: CGPoint(x: rect.midX, y: rect.maxY),
            options: []
        )
        ctx.restoreGState()
    }

    private func card(_ rect: NSRect, icon symbolName: String, title: String,
                      headerTrailing: String = "", value: String, tint: NSColor) {
        drawCardSurface(in: rect)

        let horizontalPad: CGFloat = 11
        let headerY = rect.minY + 10
        let headerHeight: CGFloat = 13
        var titleX = rect.minX + horizontalPad

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
        if let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig) {
            let maxIconSide: CGFloat = 11.5
            let scale = min(maxIconSide / max(icon.size.width, 1), maxIconSide / max(icon.size.height, 1), 1.0)
            let iconW = icon.size.width * scale
            let iconH = icon.size.height * scale
            let iconRect = NSRect(
                x: titleX,
                y: headerY + (headerHeight - iconH) / 2,
                width: iconW,
                height: iconH
            )
            icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            titleX += iconW + 4
        }

        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 0.3
        ]
        let titleAttrString = NSAttributedString(string: title, attributes: titleAttributes)
        let titleWidth = ceil(titleAttrString.size().width)
        let maxTitleWidth = max(0, rect.maxX - horizontalPad - titleX)
        titleAttrString.draw(in: NSRect(x: titleX, y: headerY, width: min(titleWidth, maxTitleWidth), height: headerHeight))

        if !headerTrailing.isEmpty {
            let trailingLeft = titleX + titleWidth + 4
            let availableWidth = rect.maxX - horizontalPad - trailingLeft
            if availableWidth > 12 {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .right
                paragraph.lineBreakMode = .byTruncatingTail

                var fontSize: CGFloat = 8.0
                var font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
                var measuredWidth = ceil((headerTrailing as NSString).size(withAttributes: [.font: font]).width)
                while measuredWidth > availableWidth && fontSize > 6.5 {
                    fontSize -= 0.25
                    font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
                    measuredWidth = ceil((headerTrailing as NSString).size(withAttributes: [.font: font]).width)
                }

                let trailingY = headerY + (headerHeight - ceil(font.ascender - font.descender)) / 2
                (headerTrailing as NSString).draw(
                    in: NSRect(x: trailingLeft, y: trailingY, width: availableWidth, height: headerHeight),
                    withAttributes: [
                        .font: font,
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: paragraph
                    ]
                )
            }
        }

        if !value.isEmpty {
            label(value, rect: NSRect(x: rect.minX + horizontalPad, y: rect.minY + 26, width: rect.width - horizontalPad * 2, height: 25),
                  size: 20, weight: .medium, color: tint)
        }
    }

    private func plotRect(_ card: NSRect) -> NSRect {
        NSRect(x: card.minX + 11, y: card.minY + 60, width: card.width - 22, height: 34)
    }

    private func plot(_ points: [(TimeInterval, Double?)], in rect: NSRect, maxValue: Double,
                      now: TimeInterval, grid: Bool = true, fill: Bool = false, maxGap: TimeInterval = 3,
                      colorAtTime: ((TimeInterval) -> NSColor)? = nil,
                      tint: (Double) -> NSColor) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: rect.insetBy(dx: -2, dy: -2)).addClip()
        if grid {
            NSColor.labelColor.withAlphaComponent(0.09).setStroke()
            for y in [rect.minY, rect.midY, rect.maxY] {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: rect.minX, y: y))
                line.line(to: NSPoint(x: rect.maxX, y: y))
                line.lineWidth = 0.5
                line.stroke()
            }
        }
        var previous: (TimeInterval, NSPoint)?
        for (time, value) in points {
            guard let value = value, value.isFinite, time <= now else { previous = nil; continue }
            let point = NSPoint(x: rect.minX + (time - now + history.duration) / history.duration * rect.width,
                                y: rect.maxY - min(1, max(0, value / max(1, maxValue))) * rect.height)
            let color = colorAtTime?(time) ?? tint(value)
            if let last = previous, time - last.0 <= maxGap {
                let line = NSBezierPath()
                line.move(to: last.1)
                line.line(to: point)
                line.lineWidth = 1.5
                line.lineCapStyle = .round
                if fill {
                    NSGraphicsContext.saveGraphicsState()
                    let area = NSBezierPath()
                    area.move(to: last.1)
                    area.line(to: point)
                    area.line(to: NSPoint(x: point.x, y: rect.maxY))
                    area.line(to: NSPoint(x: last.1.x, y: rect.maxY))
                    area.close()
                    area.addClip()
                    NSGradient(starting: color.withAlphaComponent(0.30), ending: color.withAlphaComponent(0))?
                        .draw(from: NSPoint(x: 0, y: min(last.1.y, point.y)), to: NSPoint(x: 0, y: rect.maxY), options: [])
                    NSGraphicsContext.restoreGraphicsState()
                }
                color.setStroke()
                line.stroke()
            } else {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3)).fill()
            }
            previous = (time, point)
        }
    }
}
