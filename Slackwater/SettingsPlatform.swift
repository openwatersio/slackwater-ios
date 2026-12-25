// Slackwater — GPL v3. Settings copy follows the platform where the app is running.
import UIKit

enum SettingsPlatform: String {
    case mobile, mac, tv

    static var current: Self {
        #if DEBUG
            if let index = CommandLine.arguments.firstIndex(of: "-settingsPlatform"),
                CommandLine.arguments.indices.contains(index + 1),
                let platform = Self(rawValue: CommandLine.arguments[index + 1])
            {
                return platform
            }
        #endif
        #if os(macOS) || targetEnvironment(macCatalyst)
            return .mac
        #elseif os(tvOS)
            return .tv
        #elseif os(iOS)
            return ProcessInfo.processInfo.isiOSAppOnMac ? .mac : .mobile
        #else
            return .mobile
        #endif
    }

    enum Permission { case location, calendars }

    /// Where the reader turns a refused permission back on. iOS keeps an app's permissions on its
    /// own Settings page. On a Mac that link opens the Touch Alternatives window, which has none.
    func settingsURL(for permission: Permission) -> URL? {
        guard self == .mac else { return URL(string: UIApplication.openSettingsURLString) }
        let pane = switch permission {
        case .location: "Privacy_LocationServices"
        case .calendars: "Privacy_Calendars"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }
}
