<div align="center">
  <img src="Icon.png" width="96" height="96" alt="Flagship Icon" />
  <h1>Flagship</h1>

  <p>
    <a href="https://github.com/BeNDYGo/Flagship/releases"><img src="https://img.shields.io/badge/version-1.5.0-007AFF?style=flat-square" alt="Version"></a>
    <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/macOS-13.0%2B-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+"></a>
    <img src="https://img.shields.io/badge/arch-Universal%20(arm64%20|%20x86__64)-2ea44f?style=flat-square" alt="Universal Binary">
    <a href="https://swift.org"><img src="https://img.shields.io/badge/Swift-Native-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift"></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="License: MIT"></a>
    <a href="https://github.com/BeNDYGo/Flagship"><img src="https://img.shields.io/github/stars/BeNDYGo/Flagship?style=social" alt="GitHub stars"></a>
  </p>

  <p>
    <a href="README.md">Русский</a> |
    <b>English</b>
  </p>

  <p>
    <b>Flagship</b> is a lightweight, informative system monitor for the macOS menu bar. The application combines real-time network activity monitoring, core system metrics (CPU load, RAM with Swap, CPU temperature), and a detailed process activity and battery drain tracker.
  </p>

  <p>
    <img src="Screenshot1.png" width="191" height="36" alt="Flagship Menu Bar Indicator (Light)" />
    &nbsp;
  </p>
</div>

<table align="center">
  <tr>
    <th></th>
    <th></th>
  </tr>
  <tr>
    <td align="center"><img src="Screenshot2.png" width="380" alt="Metrics Dashboard" /></td>
    <td align="center"><img src="Screenshot4.png" width="380" alt="Compact Mode" /></td>
  </tr>
</table>

<div align="center">
  <img src="Screenshot3.png" width="450" alt="Flagship 1.4.0 settings" /><br>
  <sub>Settings in 1.4.0. In 1.5.0, Top Processes includes Live Activity and no longer has an Energy Window picker.</sub>
</div>


## Key Features

- **Compact menu bar indicator**: Two-line display showing current upload and download speeds, country flag / external IP, CPU load, used RAM (with optional Swap inclusion), and temperature.
- **Pop-up metrics dashboard**: 5-minute historical sparkline graphs for each metric (CPU, RAM, temperature, and combined network graph), plus a live battery indicator in the header with a circular charge ring (`Off` / `Percent` / `Ring & %`), charging/adapter state distinction, color-coded normal / Low Power Mode / low-battery states, and optional **macOS estimates for time to empty or time to full charge**.
- **Collapsible Live Activity tiles**: One-click collapsible graph section to instantly switch into a compact process monitor view.
- **Top Processes** ranks up to 10 apps by CPU, RAM and battery use. Choose 3–10 visible rows and optionally show Swap in the RAM header. On Macs with a built-in battery, **Energy** shows estimated battery use since unplugging. When power is connected, the tab shows time to full charge or adapter status.
- **Country flag and external IP.** Flagship checks your public IP at startup, once a minute and after network or VPN changes.
- **Metric colors.** The menu bar can highlight CPU load, temperature and macOS memory pressure. The dashboard and Settings use a dark appearance.
- **Settings.** Choose visible metrics, adjust temperature smoothing, select a network interface and compare the IP and country returned by each lookup service.
- **Update notifications.** Flagship checks at startup, hourly and after wake. When an update is available, **Update App** appears in the dashboard and Settings.
- **Native monitoring.** Flagship reads SMC sensors and Mach statistics directly using Swift and system frameworks.

---

## Installation

### Requirements
- macOS 13.0 (Ventura) or later.
- Universal binary for Apple Silicon (arm64) and Intel (x86_64).

### Downloading Pre-built App
1. Download `Flagship.dmg` (or `Flagship.zip`) from the [Releases](https://github.com/BeNDYGo/Flagship/releases) page.
2. Open `Flagship.dmg` and drag `Flagship.app` into your `/Applications` folder.
3. Launch the app. The indicator will appear in your menu bar.
4. Click the indicator to view the dashboard. Use **Settings...** in the menu to customize appearance and enable **Launch at Login**.

> **Note on First Launch (macOS Gatekeeper):**<br>
> Because this application uses an ad-hoc local signature without a paid Apple Developer certificate, macOS may warn you on first launch.
>
> **Ways to open the app:**
> 1) Run in Terminal (fastest and most reliable method for all versions, including macOS 15 Sequoia):<br>
> ```sh
> xattr -cr /Applications/Flagship.app
> ```
> 2) Or go to **System Settings** → **Privacy & Security** → scroll down to the **Security** section and click **Open Anyway**.
>
> <img src="Screenshot5.png" width="420" alt="Open Anyway in Privacy & Security" />
>
> 3) On older macOS versions: right-click (or Control-click) `Flagship.app` in Finder and select **Open**.

---

## Building from Source

To build the application yourself, you will need Xcode Command Line Tools.

1. Clone the repository:
   ```sh
   git clone https://github.com/BeNDYGo/Flagship.git
   cd Flagship
   ```
2. Build the application (`.app`):
   ```sh
   ./build.sh
   ```
   The script compiles a universal binary for `arm64` and `x86_64`, packages the bundle, and ad-hoc signs it. The compiled application will be generated at `build/Flagship.app`.

3. *(Optional)* Build the disk image installer (`.dmg`):
   ```sh
   ./create-dmg.sh
   ```
   The script verifies `build/Flagship.app` (running `build.sh` if needed), attaches the `/Applications` shortcut, and generates a compressed `build/Flagship.dmg` disk image.

---

## Technical Details and Architecture

1. **Menu bar typography and layout**: Uses a fixed 9.5 pt regular font (`monospacedDigitSystemFont`) to avoid indicator jitter when digits change. Automatic narrowing is disabled — reserved width remains consistent even when numbers drop to single digits or zeros. Remaining metrics are automatically centered when others are hidden.
2. **Color System Metrics.** CPU changes from green to orange at 50% and red at 80%. Temperature thresholds are 70 °C and 90 °C. RAM follows macOS memory pressure. The battery indicator is yellow in Low Power Mode, otherwise red at 20% or below or on a system warning, and green in normal use.
3. **Sampling frequency.** System metrics and the open process table refresh once per second. Enable **Live Activity** under **Settings → Top Processes → Visible Processes** to sample every 100 ms and catch more short-lived tasks. This uses more CPU and is off by default. With the menu closed, Flagship samples processes every 15 seconds.
4. **RAM and Swap.** Flagship sums internal, wired and compressed page counts from `host_statistics64` and multiplies by the page size. It reads used Swap via `vm.swapusage`. **Add Swap to Menu Bar Memory** includes Swap in the menu bar total by default. **Show Swap in RAM Processes** controls the separate Swap value in the RAM tab header.
5. **CPU temperature sampling and smoothing**: Read directly through IOKit from the `AppleSMC` driver. Features a moving average filter (CPU Temp Smoothing up to 30 seconds) to mitigate short thermal spikes, alongside a Highlight Thermal Bursts indicator.
6. **Battery ring and time estimation**: The header indicator supports three modes (`Off`, `Percent`, `Ring & %`) and distinguishes active charging from holding on AC power. Flagship uses only the macOS estimates for time to empty (`kIOPSTimeToEmptyKey`) and time to full charge (`kIOPSTimeToFullChargeKey`). Missing or nonpositive estimates are hidden. Macs without a built-in battery show no battery indicator.
7. **Process and energy tracking.** Flagship allocates observed battery drain using changes in per-process energy counters. When counters are unavailable, including on some Intel Macs, it estimates each app’s share from CPU time and changes in wakeup counts. Values may stay at zero until the first measurable drop in charge. Helper processes, including system WebKit and video services, are grouped with their responsible application using the dynamically loaded private macOS API `responsibility_get_pid_responsible_for_pid`. No additional user permission is required; if the API or application owner is unavailable, grouping falls back to bundle and executable paths. Remaining macOS system daemons are consolidated under the unified `macOS System` item.
8. **Network accounting and VPN handling**: In Auto mode, the monitor tallies only physical adapters (`en*`, `pdp_ip*`). Virtual tunnel interfaces (`utun*`) are excluded from the total to prevent double-counting traffic already routed through the physical adapter. When an interface is locked manually to a specific `utun*`, only that tunnel's traffic is counted.
9. **Speed measurement accuracy**: Speeds are calculated using the byte delta divided by elapsed time measured by the monotonic clock (`uptimeNanoseconds`), rather than assuming a precise 1.000-second timer interval. When a new interface appears, a baseline snapshot is taken first to prevent artificial speed spikes. If a locked interface disconnects, speed drops to zero on the next sample.
10. **Network change detection**: Combines `SCDynamicStore` notifications (global IPv4/IPv6 routing shifts, service state, link changes), `NWPathMonitor`, 1-second address polling, and system wake events (`didWakeNotification`).
11. **Country lookup.** After 0.8 seconds without further network changes, Flagship queries enabled services in parallel and takes the first valid result. It retries up to twice if the lookup fails or the IP is unchanged, then checks again at three seconds. **Country Lookup Services** tests all five providers, including disabled ones, and shows each IP and country or availability. The providers are `ip-api.com` (HTTP), `ipapi.co`, `api.country.is`, `ipinfo.io` and `ipwho.is` (HTTPS).
12. **Storage.** Five minutes of graphs stay in memory and clear on restart. Settings use `UserDefaults` in the `local.flagship.app` domain. Battery session totals persist in a local JSON file as described in the FAQ.
13. **Updates.** At launch, hourly and after wake, Flagship retrieves version metadata. **Update App** opens GitHub Releases. Installation is manual.

---

## License

Flagship is available under the [MIT License](LICENSE).

## FAQ

### Is Flagship a free alternative to iStat Menus or Stats?

Yes. Flagship is a free, open-source macOS menu bar system monitor. Its two-line indicator shows live network speeds, CPU load and temperature, and RAM usage with optional swap. One click opens five-minute graphs and lists of the top processes by CPU, RAM, or energy. Flagship also shows a country flag for your public IP and estimates how much battery charge each app used since you unplugged your Mac.

Stats also offers modules for GPU usage, disk activity, and Bluetooth devices. iStat Menus adds features such as weather, monitoring alerts, and fan control. See the [Stats feature list](https://github.com/exelban/stats#features) and [iStat Menus feature list](https://bjango.com/mac/istatmenus/).

### Can Flagship monitor network speed over a VPN?

Yes. In Auto mode, Flagship counts traffic on physical network interfaces and skips VPN tunnels to avoid counting the same traffic twice. To measure only the VPN tunnel, choose its `utun` interface under **Settings → Network & IP → Lock Interface**. The country flag follows the location of your public IP as your connection changes.

### How can I see which apps drain my MacBook battery?

Open **Energy** in the Flagship menu. Tracking starts automatically when you unplug your Mac. Connecting power resets the session. Macs without a built-in battery hide both the Energy tab and the battery indicator.

Flagship stores current session totals in `~/Library/Application Support/Flagship/energy-state.json`. It saves changes every five minutes, when power changes, before sleep and on normal quit. The first launch of 1.5.0 after upgrading from 1.4.0 clears the previous minute-by-minute history. If the JSON is corrupt, Flagship starts fresh.

### Does Flagship work on Apple Silicon and Intel Macs?

Yes. The universal build runs on both Apple Silicon and Intel Macs with macOS 13 Ventura or later. The dashboard shows battery status on Macs with a built-in battery.
