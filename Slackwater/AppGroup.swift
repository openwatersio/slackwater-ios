// Slackwater — GPL v3. The App Group shared by the app and the widget
// extension: shared UserDefaults (favorites, recents, premium flag) and the
// shared container (CHS fitted models). One-time migration from the
// pre-widget standard-defaults/App-Support locations.
import Foundation
import os

enum AppGroup {
    static let id = "group.io.openwaters.slackwater"

    /// The shared suite, with NO migration side effect — touching this must
    /// be safe from either process regardless of which one runs first. A
    /// widget-extension process is not guaranteed to run after the app has
    /// ever launched (the appex can be the first process on a freshly
    /// installed device to read this), so migration is the caller's job:
    /// `SlackwaterApp.init()` runs `migrateIfNeeded` explicitly, first thing,
    /// before anything touches FavoritesStore/RecentsStore/ChsFitService.
    // UserDefaults synchronizes its own access: https://developer.apple.com/documentation/foundation/userdefaults
    nonisolated(unsafe) static let defaults: UserDefaults = {
        validateEntitlement(
            containerURL: FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: id
            ),
            isTesting: NSClassFromString("XCTestCase") != nil
        )
        guard let d = UserDefaults(suiteName: id) else {
            #if DEBUG
            assertionFailure("App Group suite unavailable — widget will not see shared state")
            #endif
            // Release has no other symptom: the app works and the widget silently
            // shows nobody's favorites. A fault is what a sysdiagnose can find.
            Logger(subsystem: "io.openwaters.slackwater", category: "AppGroup")
                .fault("App Group suite unavailable — falling back to standard defaults")
            return .standard
        }
        return d
    }()

    @discardableResult
    static func validateEntitlement(containerURL: URL?, isTesting: Bool) -> Bool {
        guard containerURL != nil else {
            Logger(subsystem: "io.openwaters.slackwater", category: "AppGroup")
                .fault("App Group entitlement unavailable — shared state will not reach extensions")
            #if DEBUG
            if !isTesting {
                assertionFailure("App Group entitlement unavailable — shared state will not reach extensions")
            }
            #endif
            return false
        }
        return true
    }

    /// Shared container; falls back to App Support so unit tests (no
    /// provisioned group) still get a real directory.
    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
            ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                        in: .userDomainMask)[0]
    }

    static let favoritesKey = "slackwater.favorites"
    static let recentsKey = "slackwater.recents"
    static let currentLocationStationKey = "slackwater.currentLocationStation"
    static let currentLocationStationID = "slackwater:current-location"
    // The series-narrowed siblings of Current Location: synthetic picker
    // entries that follow the fix but resolve to the nearest station OF THAT
    // SERIES. Cached alongside the any-series id on every fix
    // (cacheNearestWidgetStations), resolved in
    // WidgetStationLoader.resolvedStationID.
    static let nearestTideStationKey = "slackwater.nearestTideStation"
    static let nearestTideStationID = "slackwater:nearest-tide"
    static let nearestCurrentStationKey = "slackwater.nearestCurrentStation"
    static let nearestCurrentStationID = "slackwater:nearest-current"
    /// When the fix the three nearest ids were ranked from was taken. The app
    /// and the phone widget both write them, and a slower writer holding an
    /// older fix must not overwrite a newer one.
    static let nearestStationsFixTimeKey = "slackwater.nearestStationsFixTime"
    /// Series-and-name → the station picked for it in the matching-station
    /// chooser. The app folds it into the three nearest ids above.
    static let chosenStationsKey = "slackwater.chosenStations"
    static let premiumKey = "slackwater.premium"
    /// Start of the running or last free day, a `Date`. The app's copy of
    /// record is its own store; this one lets widgets see the end without it.
    static let freeDayStartKey = "slackwater.freeDay.start"
    /// How far out the CHS download queue is allowed to walk
    /// (`DownloadTier`'s raw value). A preference, not a job: the manager's
    /// switch has to still be on next launch, and an accepted tier has to
    /// resume the work it started.
    static let downloadTierKey = "slackwater.downloadTier"
    static let answeredDownloadAreasKey = "slackwater.answeredDownloadAreas"
    static let downloadAllCurrentsKey = "slackwater.downloadAllCurrents"
    static let cancelledDownloadsKey = "slackwater.cancelledDownloads"
    static let requestedDownloadsKey = "slackwater.requestedDownloads"
    static let slackWindowSpeedKey = "slackwater.slackWindowSpeedKn"
    static let skyBodiesKey = "slackwater.skyBodies"
    /// Alert rules (docs/alerts.md §3): JSON, device-local — two devices holding one
    /// rule would each deliver it.
    static let alertRulesKey = "slackwater.alertRules"
    /// Which stations publish a calendar, and the identifier of each one (spec §5.1).
    static let stationCalendarsKey = "slackwater.stationCalendars"

    private static let migratedKey = "slackwater.appgroup.migrated"
    private static let arrayKeys = [favoritesKey, recentsKey]
    /// String-valued settings (Units.swift) that predate the App Group too —
    /// same migration, different UserDefaults accessor since they're not
    /// arrays.
    private static let stringKeys = [unitsKey, speedUnitKey]

    static func migrateIfNeeded(into d: UserDefaults, from standard: UserDefaults) {
        guard !d.bool(forKey: migratedKey) else { return }
        for key in arrayKeys {
            if d.object(forKey: key) == nil, let v = standard.stringArray(forKey: key) {
                d.set(v, forKey: key)
            }
        }
        for key in stringKeys {
            if d.object(forKey: key) == nil, let v = standard.object(forKey: key) {
                d.set(v, forKey: key)
            }
        }
        d.set(true, forKey: migratedKey)
    }
}

/// The sky shows celestial objects until the person turns them off.
func showsSkyBodies(defaults: UserDefaults = AppGroup.defaults) -> Bool {
    defaults.object(forKey: AppGroup.skyBodiesKey) as? Bool ?? true
}

/// Turning the bodies off is Premium; turning them on never is, so readers honor any stored
/// off — set before the gate, or before a subscription lapsed — until the person changes it.
func skyBodiesSwitchAllowed(to on: Bool, premium: Bool) -> Bool { on || premium }
