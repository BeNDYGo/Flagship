import Foundation
import IOKit.ps

struct BatteryStatus: Equatable {
    let percent: Int
    let isLowBattery: Bool
    let onACPower: Bool
    let isCharging: Bool
    /// macOS estimate in minutes until full or empty.
    let estimatedMinutes: Int?

    static func read() -> BatteryStatus? {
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
            let powerState = desc[kIOPSPowerSourceStateKey] as? String
            let onACPower = powerState == kIOPSACPowerValue
            let isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
            let isLowBattery = percent <= 20 || IOPSGetBatteryWarningLevel() != kIOPSLowBatteryWarningNone
            let estimatedMinutes: Int?
            if isCharging {
                estimatedMinutes = desc[kIOPSTimeToFullChargeKey] as? Int
            } else if powerState == kIOPSBatteryPowerValue {
                estimatedMinutes = desc[kIOPSTimeToEmptyKey] as? Int
            } else {
                estimatedMinutes = nil
            }
            return BatteryStatus(percent: percent, isLowBattery: isLowBattery,
                                 onACPower: onACPower, isCharging: isCharging,
                                 estimatedMinutes: estimatedMinutes)
        }
        return nil
    }

    var adapterMessage: (title: String, detail: String) {
        if percent >= 100 { return ("100%", "Fully Charged") }
        guard isCharging else { return ("\(percent)%", "Power Adapter Connected") }
        guard let minutes = estimatedMinutes, minutes > 0 else {
            return ("Charging", "Estimating Time Remaining")
        }
        let time = minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
        return (time, "Until Fully Charged")
    }
}
