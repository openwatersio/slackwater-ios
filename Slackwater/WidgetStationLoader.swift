// Slackwater — GPL v3. Widgets use only bundled or shared saved predictions;
// the extension never fits stations or fetches from the network.
import Foundation
import SlackwaterKit

enum WidgetStation: Sendable {
    case tide(any TidePredicting, tz: TimeZone, name: String)
    case current(any CurrentPredicting, tz: TimeZone, name: String)
    case derived(DerivedSlackStation, tz: TimeZone, name: String)

    /// The station's own zone — what its times are read in, wherever the phone is.
    var tz: TimeZone {
        switch self {
        case .tide(_, let tz, _), .current(_, let tz, _), .derived(_, let tz, _): tz
        }
    }
}

enum WidgetRecord: Sendable {
    case tide(TideStationRecord, station: any TidePredicting)
    case current(CurrentStationRecord, station: any CurrentPredicting)
    case derived(DerivedGateRecord)
}

enum WidgetStationLoader {
    /// Capture storage once; online coverage still depends on each entry's date.
    /// `id` may be one saved releases ago, so it is resolved through
    /// `StationSuccessors` first.
    static func recordSource(
        id: String, locator: CatalogFileLocator = .shared,
        successors: [String: String] = StationSuccessors.bundled
    ) -> (Date) -> WidgetRecord? {
        let id = StationSuccessors.resolve(id, in: successors)
        return locator.load { directory in try recordSource(id: id, directory: directory) } ?? { _ in nil }
    }

    /// Online gates need a saved window covering `date`; widgets cannot request one themselves.
    static func loadRecord(
        id: String, at date: Date = appNow(), locator: CatalogFileLocator = .shared,
        successors: [String: String] = StationSuccessors.bundled
    ) -> WidgetRecord? {
        recordSource(id: id, locator: locator, successors: successors)(date)
    }

    private static func recordSource(id: String, directory: URL) throws -> ((Date) -> WidgetRecord?)? {
        guard let item = try StationItem.widgetItem(id: id, directory: directory) else { return nil }
        let record: WidgetRecord
        switch item {
        // `widgetItem` hands back identity only (#317), so the record costs a
        // second lookup in the same mapped file. ponytail: two lookups, not
        // one; give `widgetItem` a record-returning sibling if this ever measures.
        case .tide(let info):
            let database = try tideDatabase(directory: directory)
            guard let r = database.station(id: info.id).map(TideStationRecord.init) else { return nil }
            let reference = r.reference.flatMap { database.station(id: $0) }.map(TideStationRecord.init)
            record = .tide(r, station: try r.checkedEngineStation(referenceRecord: reference))
        case .current(let info):
            let database = try currentDatabase(directory: directory)
            guard let r = database.station(id: info.id).map(CurrentStationRecord.init) else { return nil }
            let reference = r.reference.flatMap { database.station(id: $0) }.map(CurrentStationRecord.init)
            record = .current(r, station: try r.checkedEngineStation(referenceRecord: reference))
        case .chs(let info):
            guard let model = ChsModelStore.load(info.id) else { return nil }
            let r = info.record(with: model)
            record = .tide(r, station: r.harmonicStation)
        case .chsGate(let gate):
            // Mirrors DerivedGateRecord.engineGate (ChsGate.swift:40-43): the
            // reference port's fitted model → DerivedSlackStation(hwLag/lwLag).
            // nil when the reference port isn't fitted yet.
            guard let derived = try derivedRecord(for: gate, directory: directory) else { return nil }
            record = derived
        case .chsCurrent(let info):
            if info.isOnline {
                let blocks = ChsModelStore.loadOnline(info.id)?.blocks ?? []
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = info.tz
                return { date in
                    let neededStart = min(calendar.startOfDay(for: date),
                                          date.addingTimeInterval(-StationCardGraph.backWindow))
                    let neededEnd = date.addingTimeInterval(2 * 86_400 + 6 * 3_600)
                    guard let window = blocks.first(where: {
                        $0.start <= neededStart && $0.end >= neededEnd
                            && $0.times.count > 1 && $0.times.count == $0.speeds.count
                            && ($0.times.first ?? .infinity) <= neededStart.timeIntervalSince1970
                            && ($0.times.last ?? -.infinity) >= neededEnd.timeIntervalSince1970
                    }) else { return nil }
                    // No harmonic fit exists here; the window supplies the actual predictions.
                    let record = CurrentStationRecord(
                        id: info.id, name: info.name, region: info.region, aliases: info.aliases,
                        latitude: info.latitude, longitude: info.longitude, timezone: info.timezone,
                        floodDirection: window.floodDirection, ebbDirection: window.ebbDirection,
                        meanFlow: 0, tideReference: info.tideReference, constituents: [])
                    return .current(record, station: window)
                }
            }
            guard let r = fittedCurrentRecord(for: info) else { return nil }
            record = .current(r, station: r.harmonicStation)
        }
        return { _ in record }
    }

    static func load(id: String) -> WidgetStation? {
        loadRecord(id: id).map(station(from:))
    }

    /// The engine station a record builds — shared by `load(id:)` and the
    /// timeline provider, which loads the record once and derives both the
    /// snapshot's station and the card from it.
    static func station(from record: WidgetRecord) -> WidgetStation {
        switch record {
        case .tide(let r, let station): .tide(station, tz: r.tz, name: r.name)
        case .current(let r, let station): .current(station, tz: r.tz, name: r.name)
        case .derived(let r): .derived(r.engineGate, tz: r.gate.tz, name: r.gate.name)
        }
    }

    /// The reference port is itself a CHS tide station, resolved by id and
    /// fitted the same way `.chs` above is.
    private static func derivedRecord(for gate: ChsGateInfo, directory: URL) throws -> WidgetRecord? {
        let ports: [ChsStationInfo] = try readCatalog("chs-stations", directory: directory)
        guard let portInfo = ports.first(where: { $0.id == gate.reference }),
              let model = ChsModelStore.load(portInfo.id) else { return nil }
        return .derived(DerivedGateRecord(gate: gate, port: portInfo.record(with: model)))
    }

    /// Mirrors `ChsCurrentGateInfo.record(with:)` (ChsCurrentGate.swift:306-315),
    /// fed by the on-device fitted model — never `ChsFitService`'s in-memory cache.
    private static func fittedCurrentRecord(for info: ChsCurrentGateInfo) -> CurrentStationRecord? {
        guard let model = ChsModelStore.usableCurrent(info.id) else { return nil }
        return info.record(with: model)
    }

    static func resolvedStationID(
        _ id: String,
        defaults: UserDefaults = AppGroup.defaults,
        locator: CatalogFileLocator = .shared
    ) -> String {
        let cacheKey: String? = switch id {
        case AppGroup.currentLocationStationID: AppGroup.currentLocationStationKey
        case AppGroup.nearestTideStationID: AppGroup.nearestTideStationKey
        case AppGroup.nearestCurrentStationID: AppGroup.nearestCurrentStationKey
        default: nil
        }
        guard let cacheKey else { return id }
        if let cached = defaults.string(forKey: cacheKey),
           StationItem.widgetItem(id: cached, locator: locator) != nil { return cached }
        return fallbackStationID(defaults: defaults, locator: locator)
    }

    /// Current Location follows the latest fix, the app's or the widget's
    /// own, and is the widget's zero-configuration default.
    static func defaultStationID() -> String {
        AppGroup.currentLocationStationID
    }

    /// Whether a widget's chosen station follows the nearest one rather than
    /// staying pinned: Current Location, Nearest Tide, or Nearest Current.
    static func followsLocation(
        _ selectedID: String?, successors: [String: String] = StationSuccessors.bundled
    ) -> Bool {
        let selected = StationSuccessors.resolve(selectedID ?? defaultStationID(), in: successors)
        return [AppGroup.currentLocationStationID, AppGroup.nearestTideStationID,
                AppGroup.nearestCurrentStationID].contains(selected)
    }

    /// The station a widget's chosen station resolves to now, and the prefix
    /// its name carries when the choice follows the nearest one.
    static func configured(
        _ selectedID: String?, successors: [String: String] = StationSuccessors.bundled
    ) -> (id: String, prefix: String?) {
        let selected = StationSuccessors.resolve(selectedID ?? defaultStationID(), in: successors)
        let prefix: String? = switch selected {
        case AppGroup.currentLocationStationID: "Current Location"
        case AppGroup.nearestTideStationID: "Nearest Tide"
        case AppGroup.nearestCurrentStationID: "Nearest Current"
        default: nil
        }
        return (resolvedStationID(selected), prefix)
    }

    /// No fix: first available favorite, else recent, else Friday Harbor.
    static func fallbackStationID(
        defaults: UserDefaults = AppGroup.defaults,
        locator: CatalogFileLocator = .shared
    ) -> String {
        let exists = { StationItem.widgetItem(id: $0, locator: locator) != nil }
        return defaults.stringArray(forKey: AppGroup.favoritesKey)?.first(where: exists)
            ?? defaults.stringArray(forKey: AppGroup.recentsKey)?.first(where: exists)
            ?? TideStationRecord.fridayHarborID
    }
}

extension ChsOnlineWindow: CurrentPredicting {
    func speeds(from start: Date, to end: Date, step: TimeInterval) -> [CurrentPoint] {
        guard step > 0, times.count > 1, times.count == speeds.count, let first = times.first,
              let last = times.last else { return [] }
        let vectorAvailable = hasVectors
        var result: [CurrentPoint] = []
        var time = start.timeIntervalSince1970
        var index = 1
        while time <= end.timeIntervalSince1970 {
            if time >= first && time <= last {
                while index < times.count - 1 && times[index] < time { index += 1 }
                let span = times[index] - times[index - 1]
                guard span > 0 else { return [] }
                // CHS samples are `ChsGrid` apart; widget readings also land between them.
                let fraction = (time - times[index - 1]) / span
                let value = speeds[index - 1] + (speeds[index] - speeds[index - 1]) * fraction
                if vectorAvailable, let magnitudes, let directions {
                    let magnitude: Double
                    let direction: Double?
                    if fraction == 0 {
                        magnitude = magnitudes[index - 1]; direction = directions[index - 1]
                    } else if fraction == 1 {
                        magnitude = magnitudes[index]; direction = directions[index]
                    } else if let a = directions[index - 1], magnitudes[index] == 0 {
                        magnitude = magnitudes[index - 1] * (1 - fraction); direction = a
                    } else if let b = directions[index], magnitudes[index - 1] == 0 {
                        magnitude = magnitudes[index] * fraction; direction = b
                    } else if let a = directions[index - 1], let b = directions[index] {
                        let ar = a * .pi / 180, br = b * .pi / 180
                        let east = magnitudes[index - 1] * sin(ar) * (1 - fraction) + magnitudes[index] * sin(br) * fraction
                        let north = magnitudes[index - 1] * cos(ar) * (1 - fraction) + magnitudes[index] * cos(br) * fraction
                        magnitude = hypot(east, north)
                        direction = magnitude > 0 ? (atan2(east, north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) : nil
                    } else {
                        magnitude = magnitudes[index - 1] + (magnitudes[index] - magnitudes[index - 1]) * fraction
                        direction = nil
                    }
                    result.append(CurrentPoint(time: Date(timeIntervalSince1970: time), speed: value,
                                               magnitude: magnitude, direction: direction,
                                               magnitudeIsKnown: direction == nil && magnitude > 0))
                } else {
                    result.append(CurrentPoint(time: Date(timeIntervalSince1970: time), speed: value))
                }
            }
            time += step
        }
        return result
    }

    func events(from start: Date, to end: Date) -> [CurrentEvent] {
        let candidates = sampleEvents(points).filter { $0.time >= start && $0.time <= end }
        return currentEventsMatchingWater(self, events: candidates)
    }
}
