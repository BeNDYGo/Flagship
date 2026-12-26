import Cocoa

final class UpdateChecker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = UpdateChecker()
    static let changedNotification = Notification.Name("UpdateCheckerChanged")
    static let releasesURL = URL(string: "https://github.com/BeNDYGo/Flagship/releases/latest")!
    private let installationID = InstallationID.current
    private let latestVersionKey = "lastSuccessfullyCheckedVersion"
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()
    private var timer: Timer?
    private(set) var checking = false
    private(set) var checkMessage: String?
    private static let sources = [
        URL(string: "https://raw.githubusercontent.com/BeNDYGo/PingCountryURL/main/url.json")!,
        URL(string: "https://bendygo.github.io/PingCountryURL/url.json")!
    ]
    private var retries = WakeRetries()
    private var retryWork: DispatchWorkItem?
    private var pendingWake = false
    private var pendingIPChange = false

    var updateAvailable: Bool {
        guard let latest = UserDefaults.standard.string(forKey: latestVersionKey),
              let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let latestParts = Self.parts(latest), let currentParts = Self.parts(current) else { return false }
        for index in 0..<max(latestParts.count, currentParts.count) {
            let a = index < latestParts.count ? latestParts[index] : 0
            let b = index < currentParts.count ? currentParts[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func parts(_ version: String) -> [Int]? {
        var value = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") { value.removeFirst() }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && Int($0) != nil }) else { return nil }
        return components.compactMap { Int($0) }
    }

    func start() {
        guard timer == nil else { return }
        retries.start()
        check()
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.check() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check(afterWake: Bool = false, ipChanged: Bool = false, manual: Bool = false) {
        guard !checking else {
            pendingWake = pendingWake || afterWake
            pendingIPChange = pendingIPChange || ipChanged
            return
        }
        if afterWake || manual {
            retryWork?.cancel()
            retryWork = nil
            if afterWake { retries.start() }
        } else if retryWork != nil {
            // The scheduled wake retry will use the current network.
            return
        }
        checking = true
        checkMessage = nil
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
        Task { @MainActor in
            do {
                let version = try await self.loadVersion()
                self.finishCheck(version: version, message: nil)
            } catch {
                self.finishCheck(version: nil, message: error.localizedDescription)
            }
        }
    }

    private enum CheckFailure: LocalizedError {
        case directory, invalidVersion, http(Int)
        var errorDescription: String? {
            switch self {
            case .directory: return "Couldn’t load the update server address."
            case .invalidVersion: return "The server returned no valid version."
            case .http(let code): return "Update server error (HTTP \(code))."
            }
        }
    }

    private func loadVersion() async throws -> String {
        var attempted = Set<URL>()
        var failure: Error = CheckFailure.directory
        for source in Self.sources {
            // Directory requests never receive installation headers. A stale
            // directory may still point to a previous Cloudflare tunnel.
            var directory = URLRequest(url: source, timeoutInterval: 6)
            directory.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            guard let (data, response) = try? await session.data(for: directory),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let endpoint = try? JSONDecoder().decode(Endpoint.self, from: data),
                  let url = URL(string: endpoint.url), url.scheme?.lowercased() == "https",
                  url.host != nil, attempted.insert(url).inserted else { continue }
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue(installationID, forHTTPHeaderField: "X-Installation-ID")
            request.setValue(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                             forHTTPHeaderField: "X-App-Version")
            do {
                let (body, result) = try await session.data(for: request, delegate: self)
                let code = (result as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else { throw CheckFailure.http(code) }
                guard let version = try? JSONDecoder().decode(Version.self, from: body).version,
                      Self.parts(version) != nil else { throw CheckFailure.invalidVersion }
                return version
            } catch {
                failure = error
            }
        }
        throw failure
    }

    private func finishCheck(version: String?, message: String?) {
        checking = false
        checkMessage = message
        defer { NotificationCenter.default.post(name: Self.changedNotification, object: self) }
        let wake = pendingWake
        let changed = pendingIPChange
        pendingWake = false
        pendingIPChange = false
        if let version, Self.parts(version) != nil {
            retries.reset()
            UserDefaults.standard.set(version, forKey: latestVersionKey)
            checkMessage = updateAvailable ? "Update available" : "Up to date"
        } else if !wake, let delay = retries.nextDelay() {
            let work = DispatchWorkItem { [weak self] in
                self?.retryWork = nil
                self?.check()
            }
            retryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
            return
        }
        if wake || changed { check(afterWake: wake, ipChanged: changed) }
    }

    // Never forward installation headers to a redirect destination.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private struct Endpoint: Decodable { let url: String }
    private struct Version: Decodable { let version: String }

    static func makeButton() -> NSButton {
        let button = UpdatePillButton(target: shared, action: #selector(openReleases))
        button.setAccessibilityLabel("Update Flagship")
        return button
    }

    @objc private func openReleases() { NSWorkspace.shared.open(Self.releasesURL) }
}

private final class UpdatePillButton: NSButton {
    private static let text = "Update App"
    private static let font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
    private static let iconConfig = NSImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold)
    private static let pillHeight: CGFloat = 18
    private static let leftPadding: CGFloat = 6
    private static let rightPadding: CGFloat = 7
    private static let iconTextGap: CGFloat = 3.5

    private var isHovered = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.title = ""
        self.isBordered = false
        self.focusRingType = .none
        self.bezelStyle = .regularSquare
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var accentColor: NSColor {
        NSColor.systemBlue.blended(withFraction: 0.25, of: .white) ?? .systemBlue
    }

    private var iconImage: NSImage? {
        NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(Self.iconConfig)
    }

    override var fittingSize: NSSize {
        let textSize = (Self.text as NSString).size(withAttributes: [.font: Self.font])
        let iconWidth = iconImage?.size.width ?? 8
        let width = ceil(Self.leftPadding + iconWidth + Self.iconTextGap + textSize.width + Self.rightPadding)
        return NSSize(width: width, height: Self.pillHeight)
    }

    override var intrinsicContentSize: NSSize { fittingSize }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.push()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.pop()
    }

    override func draw(_ dirtyRect: NSRect) {
        let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = pillRect.height / 2
        let path = NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius)

        if isHighlighted {
            NSColor.systemBlue.withAlphaComponent(0.28).setFill()
            path.fill()
        } else if isHovered {
            NSColor.systemBlue.withAlphaComponent(0.16).setFill()
            path.fill()
        }

        NSColor.systemBlue.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 1.0
        path.stroke()

        let fg = accentColor
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: fg
        ]
        let textSize = (Self.text as NSString).size(withAttributes: attrs)
        var x = Self.leftPadding

        if let icon = iconImage {
            let iconSize = icon.size
            let iconY = (bounds.height - iconSize.height) / 2
            let tinted = NSImage(size: iconSize, flipped: false) { rect in
                icon.draw(in: rect)
                fg.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: x, y: iconY, width: iconSize.width, height: iconSize.height))
            x += iconSize.width + Self.iconTextGap
        }

        let textY = (bounds.height - textSize.height) / 2
        (Self.text as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: attrs)
    }
}
