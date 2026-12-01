import Cocoa

final class UpdateChecker: NSObject {
    static let shared = UpdateChecker()
    static let changedNotification = Notification.Name("UpdateCheckerChanged")
    static let releasesURL = URL(string: "https://github.com/BeNDYGo/Flagship/releases/latest")!
    private let latestVersionKey = "lastSuccessfullyCheckedVersion"
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()
    private var timer: Timer?
    private var checking = false
    private var retryAfterWake = false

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

    func check(afterWake: Bool = false) {
        guard !checking else {
            retryAfterWake = retryAfterWake || afterWake
            return
        }
        checking = true
        let endpoint = URL(string: "https://bendygo.github.io/PingCountryURL/url.json")!
        fetch(endpoint) { [weak self] data in
            guard let self = self else { return }
            guard let data = data, let response = try? JSONDecoder().decode(Endpoint.self, from: data),
                  let url = URL(string: response.url), url.scheme?.lowercased() == "https", url.host != nil else {
                DispatchQueue.main.async { self.finishCheck(version: nil) }
                return
            }
            self.fetch(url) { data in
                let version = data.flatMap { try? JSONDecoder().decode(Version.self, from: $0).version }
                DispatchQueue.main.async { self.finishCheck(version: version) }
            }
        }
    }

    private func finishCheck(version: String?) {
        checking = false
        let shouldRetry = retryAfterWake
        retryAfterWake = false
        guard let version = version, Self.parts(version) != nil else {
            if shouldRetry { check() }
            return
        }
        UserDefaults.standard.set(version, forKey: latestVersionKey)
        NotificationCenter.default.post(name: Self.changedNotification, object: self)
    }

    private func fetch(_ url: URL, completion: @escaping (Data?) -> Void) {
        session.dataTask(with: url) { data, response, error in
            guard error == nil, let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                completion(nil)
                return
            }
            completion(data)
        }.resume()
    }

    private struct Endpoint: Decodable { let url: String }
    private struct Version: Decodable { let version: String }

    static func makeButton() -> NSButton {
        let button = NSButton(title: "", target: shared, action: #selector(openReleases))
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: "update", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.systemBlue,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        button.setAccessibilityLabel("Update Flagship")
        return button
    }

    @objc private func openReleases() { NSWorkspace.shared.open(Self.releasesURL) }
}
