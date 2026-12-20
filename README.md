<div align="center">
  <img src="Icon.png" width="96" height="96" alt="Flagship Icon" />
  <h1>Flagship</h1>

  <p>
    <a href="https://github.com/BeNDYGo/Flagship/releases"><img src="https://img.shields.io/badge/version-1.4.0-007AFF?style=flat-square" alt="Version"></a>
    <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/macOS-13.0%2B-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+"></a>
    <img src="https://img.shields.io/badge/arch-Universal%20(arm64%20|%20x86__64)-2ea44f?style=flat-square" alt="Universal Binary">
    <a href="https://swift.org"><img src="https://img.shields.io/badge/Swift-Native-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift"></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="License: MIT"></a>
    <a href="https://github.com/BeNDYGo/Flagship"><img src="https://img.shields.io/github/stars/BeNDYGo/Flagship?style=social" alt="GitHub stars"></a>
  </p>

  <p>
    <b>English</b> |
    <a href="README-RU.md">Русский</a>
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
  <img src="Screenshot3.png" width="450" alt="Настройки Flagship" />
</div>


## Key Features

- **Compact menu bar indicator**: Two-line display showing current upload and download speeds, country flag / external IP, CPU load, used RAM (with optional Swap inclusion), and temperature.
- **Pop-up metrics dashboard**: 5-minute historical sparkline graphs for each metric (CPU, RAM, temperature, and combined network graph), plus a live battery indicator in the header with a circular charge ring (`Off` / `Percent` / `Ring & %`), charging/adapter state distinction, color-coded normal / Low Power Mode / low-battery states, and optional **macOS estimates for time to empty or time to full charge**.
- **Collapsible Live Activity tiles**: One-click collapsible graph section to instantly switch into a compact process monitor view.
- **Top processes and battery drain tracking**: Scrollable top-10 process list (with configurable visible row count from 3 to 10 and smooth edge fade) across CPU, RAM, and Energy tabs. The **RAM** tab supports an optional live **Swap** indicator right in the `TOP PROCESSES · SWAP ...` header. The **Energy** tab with **Since Unplug** mode calculates battery discharge percentage per app since disconnection from power (with unified `TOP PROCESSES · XH YM` window header), grouping background macOS system daemons.
- **Country flag and external IP lookup**: Automatic geolocation detection with country flag display, reacting instantly to network and VPN changes.
- **Dynamic load coloring**: Configurable color-coded metrics based on load level and macOS Memory Pressure (green, yellow/orange, red), supporting both light and dark macOS appearance modes.
- **Redesigned Settings window**: Native single-column macOS grouped Settings window organized into **Menu Bar**, **Battery & Live Activity**, **Top Processes**, **Network & IP**, **Country Lookup Services**, and **General**. Includes visual preview cards for the Battery Indicator, granular toggles for every metric, configurable visible process count, interface pinning, CPU Temp Smoothing, thermal burst highlighting, and live latency checks for Geo-IP providers.
- **Update notifications**: Checks for new releases automatically (hourly and after waking from sleep) and displays an outlined `↓ Update App` pill button in the dashboard header and the top card of the Settings window when a newer version is available.
- **Minimal resource footprint**: Native Swift/AppKit application querying SMC sensors and Mach kernel statistics directly without external dependencies.

---

## Installation

### Requirements
- macOS 13.0 (Ventura) or later.
- Universal binary for Apple Silicon (M1/M2/M3/M4) and Intel (x86_64).

### Downloading Pre-built App
1. Download `Flagship.dmg` (or `Flagship.zip`) from the [Releases](https://github.com/BeNDYGo/Flagship/releases) page.
2. Open `Flagship.dmg` and drag `Flagship.app` into your `/Applications` folder.
3. Launch the app. The indicator will appear in your menu bar.
4. Click the indicator to view the dashboard. Use **Settings...** in the menu to customize appearance and enable **Launch at Login**.

> **Note on First Launch (macOS Gatekeeper):**  
> Because this application uses an ad-hoc local signature without a paid Apple Developer certificate, macOS may warn you on first launch.
>
> **Ways to open the app:**
> 1) Run in Terminal (fastest and most reliable method for all versions, including macOS 15 Sequoia):  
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
2. **Color thresholds (Color System Metrics)**: When enabled, colors are assigned as follows: CPU is green up to 50%, orange from 50%, red from 80%; RAM follows native macOS Memory Pressure levels (`normal` → green, `warning` → yellow, `critical` → red); CPU temperature is green up to 70°C, orange from 70°C, red from 90°C. The dashboard header battery percentage is green normally, yellow in macOS Low Power Mode, and red when on battery at ≤ 20% or during a system low-battery warning. Palette is dynamically adjusted for contrast across light and dark themes. Network speeds always maintain the system monochrome menu bar color.
3. **Background resource sampling**: All polling runs once per second on a dedicated serial background queue `flagship.system` (`qos: .utility`), never blocking the main UI thread.
4. **RAM and Swap measurement formula**: Used memory is calculated as `active + wired + compressed` from `host_statistics64` (1 GB = 1024³ bytes). Active swapfile usage is read via `sysctl` (`vm.swapusage`) for both *Add Swap to Menu Bar Memory* and the optional *Show Swap in RAM Processes* header indicator.
5. **CPU temperature sampling and smoothing**: Read directly through IOKit from the `AppleSMC` driver. Features a moving average filter (CPU Temp Smoothing up to 30 seconds) to mitigate short thermal spikes, alongside a Highlight Thermal Bursts indicator.
6. **Battery ring and time estimation**: The header indicator supports three modes (`Off`, `Percent`, `Ring & %`) and distinguishes active charging from holding on AC power. Flagship uses only the macOS estimates for time to empty (`kIOPSTimeToEmptyKey`) and time to full charge (`kIOPSTimeToFullChargeKey`). Missing or nonpositive estimates are hidden. Macs without a built-in battery show no battery indicator.
7. **Process and Energy tracking**: Aggregates CPU load, physical RAM allocation, and power drain deltas using IOKit (`IOPMPowerSource`), displaying a scrollable top-10 list per category with edge fading. In *Since Unplug* mode, app energy consumption is tracked against total battery drain. Helper processes, including system WebKit and video services, are grouped with their responsible application using the dynamically loaded private macOS API `responsibility_get_pid_responsible_for_pid`. No additional user permission is required; if the API or application owner is unavailable, grouping falls back to bundle and executable paths. Remaining macOS system daemons are consolidated under the unified `macOS System` item. Previously recorded energy history retains its original attribution.
8. **Network accounting and VPN handling**: In Auto mode, the monitor tallies only physical adapters (`en*`, `pdp_ip*`). Virtual tunnel interfaces (`utun*`) are excluded from the total to prevent double-counting traffic already routed through the physical adapter. When an interface is locked manually to a specific `utun*`, only that tunnel's traffic is counted.
9. **Speed measurement accuracy**: Speeds are calculated using the byte delta divided by actual elapsed astronomical time (`uptimeNanoseconds`), rather than assuming a precise 1.000-second timer interval. When a new interface appears, a baseline snapshot is taken first to prevent artificial speed spikes. If a locked interface disconnects, speed immediately drops to zero.
10. **Network change detection**: Combines `SCDynamicStore` notifications (global IPv4/IPv6 routing shifts, service state, link changes), `NWPathMonitor`, 1-second address polling, and system wake events (`didWakeNotification`).
11. **Geo-IP failover and rate limits**: On network change, an immediate lookup is fired, followed by verification retries after 1 and 3 seconds to catch delayed VPN routing. Five providers are supported (`ip-api.com`, `ipapi.co`, `api.country.is`, `ipinfo.io`, `ipwho.is`), with live latency checks in Settings and graceful HTTP 429 / `Retry-After` handling. A white flag 🏳️ is displayed while checking or when services are unreachable.
12. **Data persistence and history**: The 5-minute historical graph data is stored strictly in volatile RAM and is reset upon app restart. Settings are saved under the isolated bundle domain `local.flagship.app` without conflicting with other tools.
13. **Version and update checks**: `UpdateChecker` performs lightweight background checks once per hour and after macOS wake (`didWakeNotification`), comparing against the current app version. No files are downloaded automatically; when a newer release exists, an outlined `↓ Update App` button opens the GitHub Releases page.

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

Open the Flagship dashboard and select **Energy**. To estimate each app's share of the battery charge used since disconnecting from power, enable **Count Energy Since Unplug** under **Settings → Top Processes**.

### Does Flagship work on Apple Silicon and Intel Macs?

Yes. The universal build runs on both Apple Silicon and Intel Macs with macOS 13 Ventura or later. The dashboard shows battery status on Macs with a built-in battery.
