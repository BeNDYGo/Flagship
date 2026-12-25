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
    private var checking = false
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
        check()
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.check() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check(afterWake: Bool = false, ipChanged: Bool = false) {
        guard !checking else {
            pendingWake = pendingWake || afterWake
            pendingIPChange = pendingIPChange || ipChanged
            return
        }
        if afterWake {
            retryWork?.cancel()
            retryWork = nil
            retries.start()
        } else if retryWork != nil {
            // The scheduled wake retry will use the current network.
            return
        }
        checking = true
        let endpoint = URL(string: "https://bendygo.github.io/PingCountryURL/url.json")!
        fetch(URLRequest(url: endpoint)) { [weak self] data in
            guard let self = self else { return }
            guard let data = data, let response = try? JSONDecoder().decode(Endpoint.self, from: data),
                  let url = URL(string: response.url), url.scheme?.lowercased() == "https", url.host != nil else {
                DispatchQueue.main.async { self.finishCheck(version: nil) }
                return
            }
            var request = URLRequest(url: url)
            request.setValue(self.installationID, forHTTPHeaderField: "X-Installation-ID")
            request.setValue(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                             forHTTPHeaderField: "X-App-Version")
            self.fetch(request) { data in
                let version = data.flatMap { try? JSONDecoder().decode(Version.self, from: $0).version }
                DispatchQueue.main.async { self.finishCheck(version: version) }
            }
        }
    }

    private func finishCheck(version: String?) {
        checking = false
        let wake = pendingWake
        let changed = pendingIPChange
        pendingWake = false
        pendingIPChange = false
        if let version, Self.parts(version) != nil {
            retries.reset()
            UserDefaults.standard.set(version, forKey: latestVersionKey)
            NotificationCenter.default.post(name: Self.changedNotification, object: self)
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

    private func fetch(_ request: URLRequest, completion: @escaping (Data?) -> Void) {
        let task = session.dataTask(with: request) { data, response, error in
            guard error == nil, let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                completion(nil)
                return
            }
            completion(data)
        }
        if request.value(forHTTPHeaderField: "X-Installation-ID") != nil { task.delegate = self }
        task.resume()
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
