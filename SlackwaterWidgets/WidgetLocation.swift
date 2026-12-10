// Slackwater — GPL v3. The widget's own fix (#1020), so a widget that follows
// the nearest station re-ranks after a move with the app closed.
import CoreLocation

/// One fix per timeline reload, never continuous updates. iOS hands a widget
/// location only while the person has extended Slackwater's While Using
/// permission to widgets, and only for a short while after the widget was on
/// screen. Every other reload gets nil, and the station cached from the last
/// fix stands.
@MainActor final class WidgetLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?
    private var timeout: Task<Void, Never>?

    /// Whether the person extended location to Slackwater's widgets.
    nonisolated static var authorized: Bool { CLLocationManager().isAuthorizedForWidgetUpdates }

    /// A new fix when one arrives within `timeout`; else the last fix iOS
    /// holds, if it is recent (`recentFix`). Nil when widgets may not use
    /// location.
    static func fix(timeout: Duration = .seconds(8)) async -> CLLocation? {
        await WidgetLocation().request(timeout: timeout)
    }

    private func request(timeout: Duration) async -> CLLocation? {
        guard manager.isAuthorizedForWidgetUpdates else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.requestLocation()
            self.timeout = Task {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self.finish(nil)
            }
        }
    }

    private func finish(_ location: CLLocation?) {
        timeout?.cancel()
        continuation?.resume(returning: recentFix(location, now: Date())
            ?? recentFix(manager.location, now: Date()))
        continuation = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        finish(locations.last)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }
}

/// The catalog a following widget ranks, decoded once for the timelines that
/// ask while a decode is under way, and released when they are done with it.
actor WidgetCatalog {
    static let shared = WidgetCatalog()
    private var loading: Task<[StationItem]?, Never>?

    func items() async -> [StationItem]? {
        if let loading { return await loading.value }
        let task = Task.detached(priority: .utility) { StationItem.transientCatalog() }
        loading = task
        defer { loading = nil }
        return await task.value
    }
}
