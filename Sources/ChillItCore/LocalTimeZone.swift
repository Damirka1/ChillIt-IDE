import Foundation
#if os(Windows)
import WinSDK
#endif

/// The user's time zone. On Windows, Foundation's `TimeZone.current` reports GMT, so dates
/// from servers (stored in UTC) were shown hours off; the offset comes from Windows instead.
public enum LocalTimeZone {
    public static var resolved: TimeZone {
        #if os(Windows)
        var info = TIME_ZONE_INFORMATION()
        let kind = GetTimeZoneInformation(&info)
        guard kind != TIME_ZONE_ID_INVALID else { return TimeZone.current }
        // Bias is minutes to add to local time to get UTC; daylight saving adds its own bias.
        var bias = Int(info.Bias)
        if kind == DWORD(TIME_ZONE_ID_DAYLIGHT) { bias += Int(info.DaylightBias) } else { bias += Int(info.StandardBias) }
        return TimeZone(secondsFromGMT: -bias * 60) ?? TimeZone.current
        #else
        return TimeZone.current
        #endif
    }

    /// Makes `Calendar.current` and new `DateFormatter`s use the user's zone. Call once at launch.
    public static func install() {
        #if os(Windows)
        NSTimeZone.default = resolved
        #endif
    }

    /// "UTC+05:00" style name, readable where an identifier like "GMT+0500" would not be.
    public static var displayName: String {
        let zone = resolved
        #if os(Windows)
        let seconds = zone.secondsFromGMT()
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        return String(format: "UTC%@%02d:%02d", sign, minutes / 60, minutes % 60)
        #else
        return zone.identifier
        #endif
    }
}
