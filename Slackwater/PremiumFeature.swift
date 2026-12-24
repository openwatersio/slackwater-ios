// Slackwater — GPL v3. The Premium features the sheet pages through, in carousel order.
import SwiftUI

enum PremiumFeature: String, CaseIterable, Identifiable {
    case print, live, alerts, calendars, lockScreen, watch, sky

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .print: "Print your week"
        case .live: "Live readings"
        case .alerts: "Alerts"
        case .calendars: "Calendars"
        case .lockScreen: "Lock screen"
        case .watch: "Watch complications"
        case .sky: "Sky controls"
        }
    }

    var detail: LocalizedStringResource {
        switch self {
        case .print: "A week of tides and currents on paper or as a PDF, for the boat, the dock or the fridge."
        case .live: LocalizedStringResource("What a nearby gauge is measuring now, drawn beside the prediction.", comment: "Premium feature description. A tide gauge's live water level is drawn on the tide chart next to the predicted tide.")
        case .alerts: SettingsPlatform.current == .mac
            ? LocalizedStringResource("A reminder before the slack or tide you're waiting for.", comment: "Premium sheet card for alerts on a Mac, where they arrive as notifications.")
            : "A reminder before the slack or tide you're waiting for, right on your lock screen."
        case .calendars: "Tides and slack windows in your calendar, next to your plans."
        case .lockScreen: "The next tide without unlocking your phone."
        case .watch: "The tide on your watch face."
        case .sky: LocalizedStringResource("Hide sky objects for a quieter chart.", comment: "Premium feature description. Sky objects are the sun, moon, stars and planets drawn above the station chart.")
        }
    }

    var symbol: String {
        switch self {
        case .print: "printer"
        case .live: "dot.radiowaves.left.and.right"
        case .alerts: "bell"
        case .calendars: "calendar"
        case .lockScreen: "lock.iphone"
        case .watch: "applewatch"
        case .sky: "moon.stars"
        }
    }

    /// The comparison table's row label.
    var tableLabel: LocalizedStringKey {
        switch self {
        case .print: "Print and PDF"
        case .live: "Live readings"
        case .alerts: "Alerts"
        case .calendars: "Calendars"
        case .lockScreen: "Lock screen widgets"
        case .watch: "Watch complications"
        case .sky: "Sky controls"
        }
    }

    /// Lock screen widgets are a phone feature.
    static func carousel(for platform: SettingsPlatform) -> [PremiumFeature] {
        allCases.filter { $0 != .lockScreen || platform == .mobile }
    }
}
