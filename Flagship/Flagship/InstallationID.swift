import Foundation

enum InstallationID {
    static let current = load(from: URL.applicationSupportDirectory.appending(path: "Flagship/installation-id"))

    static func load(from url: URL) -> String? {
        do {
            let file = FileManager.default
            try file.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !file.fileExists(atPath: url.path) {
                // A second process may have initialized the file in the meantime.
                try? Data(UUID().uuidString.utf8).write(to: url, options: .withoutOverwriting)
            }
            let value = try String(contentsOf: url, encoding: .utf8)
            return UUID(uuidString: value)?.uuidString
        } catch {
            // Keep update checks working even if Application Support is unavailable.
            return nil
        }
    }
}

struct WakeRetries {
    private var delays: [Int] = []
    mutating func start() { delays = [5, 10, 60] }
    mutating func reset() { delays.removeAll() }
    mutating func nextDelay() -> Int? { delays.isEmpty ? nil : delays.removeFirst() }
}
