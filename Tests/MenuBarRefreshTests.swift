@main
struct MenuBarRefreshTests {
    static func main() {
        var refresh = MenuBarRefresh()
        for interval in [1, 3, 5, 1] {
            let visible = (0..<12).filter { _ in refresh.shouldDisplaySample(seconds: interval) }
            precondition(visible == Array(stride(from: 0, to: 12, by: interval)))
        }
        print("Menu bar refresh checks passed")
    }
}
