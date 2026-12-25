/// Each monitor supplies one sample per second. Show the first sample immediately
/// on startup and after an interval change.
struct MenuBarRefresh {
    private var interval = 0
    private var remaining = 0

    mutating func shouldDisplaySample(seconds: Int) -> Bool {
        if interval != seconds || remaining == 0 {
            interval = seconds
            remaining = seconds - 1
            return true
        }
        remaining -= 1
        return false
    }
}
