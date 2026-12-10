// Slackwater — GPL v3. The widget's own fix (#1020), so a widget that follows
// the nearest station re-ranks after a move with the app closed.
import CoreLocation

/// One fix per timeline reload, never continuous updates. iOS hands a widget
/// location only while the person has extended Slackwater's While Using
/// permission to widgets, and only for a short while after the widget was on
/// screen. Every other reload gets nil, and the station cached from the last
/// fix stands.
@MainActor final class WidgetLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
    /// The phone's cutoff (`LocationService.recentLocation`): older than this,
    /// a fix says where the person was, not where they are.
    nonisolated static let maxAge: TimeInterval = 600

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    /// A fix no older than `maxAge`, or nil when widgets may not use location
    /// or none arrives within `timeout`.
    static func fix(timeout: Duration = .seconds(8)) async -> CLLocation? {
        await WidgetLocation().request(timeout: timeout)
    }

    private func request(timeout: Duration) async -> CLLocation? {
        guard manager.isAuthorizedForWidgetUpdates else { return nil }
        if let recent = Self.recent(manager.location) { return recent }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.requestLocation()
            Task {
                try? await Task.sleep(for: timeout)
                self.finish(nil)
            }
        }
    }

    nonisolated static func recent(_ location: CLLocation?, now: Date = Date()) -> CLLocation? {
        guard let location, location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSince(now)) <= maxAge else { return nil }
        return location
    }

    private func finish(_ location: CLLocation?) {
        continuation?.resume(returning: location)
        continuation = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        finish(Self.recent(locations.last))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }
}
