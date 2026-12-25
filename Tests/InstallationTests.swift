import Foundation

@main
struct InstallationTests {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("installation-id")
        let first = InstallationID.load(from: file)
        precondition(first != nil && first == InstallationID.load(from: file))
        precondition(InstallationID.load(from: dir.appendingPathComponent("second")) != first)
        var retries = WakeRetries()
        precondition(retries.nextDelay() == nil)
        retries.start()
        for delay in [5, 10, 60] { precondition(retries.nextDelay() == delay) }
        precondition(retries.nextDelay() == nil)
        retries.start()
        retries.reset()
        precondition(retries.nextDelay() == nil)
        print("Installation and retry checks passed")
    }
}
