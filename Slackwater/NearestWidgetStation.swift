// Slackwater — GPL v3. The nearest stations the "Any/Tide/Current Station"
// widgets follow, cached into the App Group by whichever has a fix: the
// phone's LocationService, the phone widget's own fix (#1020), and the
// watch's list (#524).
import CoreLocation
import Foundation

/// Caches the nearest station of any series, of tide, and of current into the
/// App Group. A namesake chosen in the app answers for its place. Returns
/// whether any key changed, so a caller reloads widget timelines only then.
///
/// `fixedAt` is when the fix was taken. A fix older than the one the cache was
/// last ranked from re-ranks nothing, but a new namesake pick still replaces
/// its place's station. Nil ranks regardless. `items` is the catalog to rank,
/// `StationItem.all` unless the caller cannot keep that resident. A nearest
/// station `accepts` turns down leaves its key as it was.
func cacheNearestWidgetStations(lat: Double, lon: Double, fixedAt: Date? = nil, now: Date = appNow(),
                                items: [StationItem] = StationItem.all,
                                accepts: (String) -> Bool = { _ in true },
                                defaults: UserDefaults = AppGroup.defaults) -> Bool {
    let keys = [AppGroup.currentLocationStationKey, AppGroup.nearestTideStationKey,
                AppGroup.nearestCurrentStationKey]
    func outdated() -> Bool {
        guard let fixedAt, let last = storedNearestFixTime(defaults, now: now) else { return false }
        return fixedAt < last
    }
    let ranks = !outdated()
    let nearest: [StationItem?]
    if ranks {
        var any: (km: Double, item: StationItem)?
        var tide: (km: Double, item: StationItem)?
        var current: (km: Double, item: StationItem)?
        for item in items {
            let km = item.km(fromLat: lat, lon: lon)
            if any == nil || km < any!.km { any = (km, item) }
            switch item.series {
            case .tide: if tide == nil || km < tide!.km { tide = (km, item) }
            case .current: if current == nil || km < current!.km { current = (km, item) }
            }
        }
        nearest = [any?.item, tide?.item, current?.item]
    } else {
        nearest = keys.map { key in defaults.string(forKey: key).flatMap { id in items.first { $0.id == id } } }
    }
    let chosen = chosenStationIDs(defaults)
    // Every id is settled before anything is written: `accepts` can take a
    // while, and the check below must sit right before the writes.
    var writes: [(key: String, id: String)] = []
    var anyStands = false
    for (item, key) in zip(nearest, keys) {
        guard let item else { continue }
        // The first chosen member in catalog order, as `StationItem.byPlace` groups it.
        let pick = chosen.isEmpty ? nil
            : items.first { chosen.contains($0.id) && $0.placeKey == item.placeKey }
        let id = pick?.id ?? item.id
        if defaults.string(forKey: key) == id { anyStands = true; continue }
        guard accepts(id) else { continue }
        writes.append((key, id))
        anyStands = true
    }
    // The other process may have stored a newer fix meanwhile: its ranking
    // stands, and only this call's picks fold into it.
    if ranks && outdated() {
        return cacheNearestWidgetStations(lat: lat, lon: lon, fixedAt: fixedAt, now: now,
                                          items: items, accepts: accepts, defaults: defaults)
    }
    // A fix none of whose stations was taken ranked nothing.
    if ranks, anyStands, let fixedAt {
        defaults.set(fixedAt, forKey: AppGroup.nearestStationsFixTimeKey)
    }
    for write in writes { defaults.set(write.id, forKey: write.key) }
    return !writes.isEmpty
}

/// The time of the fix the nearest stations were last ranked from. One further
/// ahead of `now` than `recentFix` accepts came from a clock since set back,
/// and would hold the cache until real time caught up, so it counts as none.
func storedNearestFixTime(_ defaults: UserDefaults, now: Date) -> Date? {
    guard let last = defaults.object(forKey: AppGroup.nearestStationsFixTimeKey) as? Date,
          last <= now.addingTimeInterval(600) else { return nil }
    return last
}

/// The namesake picks on disk. Builds before the catalog could rename a
/// station kept them as place key → id; the values are the ids.
func chosenStationIDs(_ defaults: UserDefaults) -> Set<String> {
    if let ids = defaults.stringArray(forKey: AppGroup.chosenStationsKey) { return Set(ids) }
    let legacy = defaults.dictionary(forKey: AppGroup.chosenStationsKey) as? [String: String] ?? [:]
    return Set(legacy.values)
}

/// A CLLocation fix with a valid accuracy, no more than ten minutes old.
/// Older, it says where the person was, not where they are.
func recentFix(_ location: CLLocation?, now: Date) -> CLLocation? {
    guard let location, location.horizontalAccuracy >= 0,
          abs(location.timestamp.timeIntervalSince(now)) <= 600 else { return nil }
    return location
}

extension StationItem {
    /// `all`, decoded for one ranking and then released, for the widget
    /// extension, which cannot keep the whole catalog resident. Nil when a
    /// file is missing or undecodable, where `all` would stop the process.
    static func transientCatalog(bundle: Bundle = .main) -> [StationItem]? {
        let directory = bundle.resourceURL ?? bundle.bundleURL
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("station-index.json"),
                                   options: .mappedIfSafe),
              let index = try? JSONDecoder().decode(StationIndex.self, from: data),
              let chs: [ChsStationInfo] = try? readCatalog("chs-stations", directory: directory),
              let gates: [ChsGateInfo] = try? readCatalog("chs-gates", directory: directory),
              let currents: [ChsCurrentGateInfo] = try? readCatalog("chs-current-gates", directory: directory)
        else { return nil }
        return merged(index: index, chs: chs, gates: gates, chsCurrents: currents)
    }
}
