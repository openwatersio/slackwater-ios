// Slackwater — GPL v3. Canadian (CHS) tide stations: bundled identity from the
// station database's curated records and the IWLS station list (name/region/
// position/aliases only, nothing CHS-published), plus the on-device fitted
// harmonic model store.
//
// Licensing posture (chs-online-design §2): the app ships identity we authored.
// CHS predictions are fetched by each user under DFO's own terms, fitted
// on-device, stored on the user's devices, and never publicly re-served.
// Fitted models can be copied privately to the user's paired watch. No CHS data is bundled.
import Foundation
import SlackwaterKit
import Synchronization

/// Bundled identity for one CHS tide reference port (chs-stations.json).
struct ChsStationInfo: Decodable, Identifiable, Hashable, StationIdentity {
    let id: String        // registry key, e.g. "chs-victoria"
    let name: String
    let region: String
    let aliases: [String]
    let latitude: Double
    let longitude: Double
    let timezone: String
    var legacyID: String? = nil
    var stationCode: String? = nil
    var live: ChsLiveAvailability? = nil
    var tz: TimeZone { TimeZone(identifier: timezone) ?? .current }

    static let all: [ChsStationInfo] = bundled("chs-stations")
}

struct ChsLiveAvailability: Decodable, Hashable {
    let available: Bool
    let checked_at: String
}

func isChsStationKey(_ id: String) -> Bool {
    id.hasPrefix("chs-") || id.hasPrefix("chs/") || id == "slackwater/1-malibu"
}

/// Identity for a station that HAS shipped and no longer does
/// (chs-tombstones.json, issue #91). Favorites persist a bare `StationItem.id`
/// and nothing else, so when a station leaves the bundle this file is the only
/// thing left that can name what someone starred — and its last known position
/// is what a replacement gets offered from.
///
/// Two files, one per producer: chs-tombstones.json from
/// `gen-chs-stations.mjs` for the CHS ports CHS withdrew, and
/// station-tombstones.json from `gen-slugs.mjs` for tide and current stations
/// that left with no successor (`StationSuccessors`).
struct StationTombstone: Decodable, Identifiable, Hashable, StationIdentity {
    let id: String
    let name: String
    let region: String
    let latitude: Double
    let longitude: Double
    /// StationIdentity's search hook, computed rather than stored: removed
    /// stations are never searched, and aliases are omitted from generated
    /// tombstone data.
    var aliases: [String] { [] }

    /// Tide and current stations that left with no successor
    /// (station-tombstones.json, written by `gen-slugs.mjs`).
    static let stations: [StationTombstone] = bundled("station-tombstones")
    static let all: [StationTombstone] = bundled("chs-tombstones") + stations

    /// CHS withdrew the station. Every other tombstone is a station Slackwater
    /// stopped carrying, which says nothing about its publisher.
    var isChsWithdrawal: Bool { isChsStationKey(id) }
    static let byId: [String: StationTombstone] =
        Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
}

/// Identity for a station that exists, that we know about, and that we may
/// never ship (unavailable-stations.json, issue #401) — the opposite fact from
/// `StationTombstone` above, which is a station that shipped and stopped.
///
/// The map's problem is the hole, not the licence: near Gijon the app draws
/// empty water and the honest reading of that is "broken", when the truth is
/// that the nearest predictions are non-commercial and we have no right to
/// serve them. These rows put a pin back at the right place so the map can say
/// so in the one spot where the question gets asked.
///
/// Written by `gen-tides.mjs` as the complement of its own commercial-use
/// filter — never hand-maintained, and never carrying a constituent, which
/// that generator asserts on the way out.
///
/// ponytail: bundle-only, so it is NOT in `CatalogSnapshot.resources`. Add it
/// there when this list needs to change without an app update.
struct UnavailableStation: Decodable, Identifiable, Hashable, StationIdentity {
    let id: String
    let name: String
    let region: String
    let latitude: Double
    let longitude: Double
    /// Why this one is blocked: the upstream licence id ("cc-by-nc-4.0") and
    /// the publisher it came from ("TICON-4").
    let license: String
    let source: String
    /// StationIdentity's search hook. Same posture as the tombstone above:
    /// generated identity carries no aliases.
    var aliases: [String] { [] }

    static let all: [UnavailableStation] = bundled("unavailable-stations")
    static let byId: [String: UnavailableStation] =
        Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
}

/// A harmonic model fitted on this device from IWLS predictions (`wlp` for a
/// tide port, `wcsp1`/`wcdp1` for a current gate) — the only CHS-derived
/// artifact, reusable on the user's paired watch. One shape for both series; the
/// optionals are nil for a tide port, and stay optional so every model file
/// either pre-merge shape ever wrote to a device still decodes.
struct ChsModel: Codable {
    var schemaVersion = 1
    var stationID: String     // registry key
    let iwlsID: String        // resolved at runtime by position (never bundled)
    let iwlsName: String
    let fittedAt: Date
    let fitStartMs: Double
    let fitEndMs: Double
    /// Optional for decoding older files; current models without a recorded window must refit.
    var fitDays: Double? = nil
    var recipe: String? = nil
    /// The flood/ebb axis — IWLS station metadata, fetched by this user, kept
    /// local, never re-served. Gate models only.
    var floodDirection: Double? = nil
    var ebbDirection: Double? = nil
    /// Z0: mean level above chart datum (metres) — for a gate, net mean flow
    /// along the flood axis (knots, signed).
    let offset: Double
    /// Fit residual: metres for a tide port, knots for a gate.
    let rms: Double
    let constituents: [Con]

    /// The recipe a tide port's fit records. The current recipe's stamp also
    /// covers tides: both share one basis, and the stamp changes when a basis
    /// line's argument or nodal correction does. The tide window and sampling are
    /// the tide recipe's own. A change to the current recipe alone refits the
    /// ports too, which costs a download and nothing else.
    static let tideRecipe = "\(ChsCurrentFit.stamp)-\(ChsTideFit.days)d-\(ChsTideFit.sampleMinutes)m"
    /// Whether a tide port's fit came from another recipe. Its constants are
    /// slightly off for this engine, so it stays in use only until it is fitted again.
    var isOutdatedTide: Bool { recipe != Self.tideRecipe }
}

/// The app-only side effect of a fitted model landing on disk: reload the
/// widget's timelines so a freshly-fitted station shows up without waiting
/// for the next half-hourly tick (H1). A closure, not a direct
/// `WidgetCenter.shared.reloadAllTimelines()` call, because this file also
/// compiles into the widget extension (see the appex source list in
/// the project configuration) — the appex has no reason to reload itself mid-fit, so it
/// keeps the default no-op and only `SlackwaterApp.init()` assigns the real
/// trigger.
enum WidgetReload {
    private static let hook = Mutex<@Sendable () -> Void>({})
    static var trigger: @Sendable () -> Void {
        get { hook.withLock { $0 } }
        set { hook.withLock { $0 = newValue } }
    }
}

/// Station downloads live under ChsModels in the app group so widgets can read them.
enum ChsModelStore {
    static let sharedDirectory = AppGroup.container.appendingPathComponent("ChsModels", isDirectory: true)

    static let dir: URL = {
        #if DEBUG
        // Xcode injects a bundle into the unit-test host. UI tests launch the app in a separate process.
        if ProcessInfo.processInfo.environment["XCInjectBundleInto"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("ChsModels-\(UUID())", isDirectory: true)
        }
        #endif
        let dest = sharedDirectory
        let legacy = FileManager.default.urls(for: .applicationSupportDirectory,
                                              in: .userDomainMask)[0]
            .appendingPathComponent("ChsModels", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dest.path), fm.fileExists(atPath: legacy.path) {
            try? fm.createDirectory(at: dest.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            try? fm.moveItem(at: legacy, to: dest)
        }
        return dest
    }()

    static let rekeys = Dictionary(
        ChsStationInfo.all.compactMap { station in station.legacyID.map { ($0, station.id) } }
            + ChsCurrentGateInfo.all.compactMap { gate in gate.legacyID.map { ($0, gate.id) } },
        uniquingKeysWith: { old, _ in old }
    )
    static let legacyIDs = Dictionary(rekeys.map { ($0.value, $0.key) }, uniquingKeysWith: { old, _ in old })

    static func filename(_ stationID: String, suffix: String = "", extension ext: String = ".json") -> String {
        let escaped = stationID.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
        return escaped + suffix + ext
    }

    static func stationID(fromFilenameStem stem: String) -> String {
        stem.removingPercentEncoding ?? stem
    }

    static func url(_ stationID: String, suffix: String = "") -> URL {
        dir.appendingPathComponent(filename(stationID, suffix: suffix))
    }

    static func migrateFiles(in directory: URL = dir, rekeys: [String: String] = ChsModelStore.rekeys) {
        guard !rekeys.isEmpty, let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in files {
            let suffixes = ["-tide-preview.json", "-current.json", "-online.json", "-online-v2", ".json"]
            guard let suffix = suffixes.first(where: { name.hasSuffix($0) }) else { continue }
            let old = stationID(fromFilenameStem: String(name.dropLast(suffix.count)))
            guard let canonical = rekeys[old] else { continue }
            let destination = directory.appendingPathComponent(filename(canonical, extension: suffix))
            guard !FileManager.default.fileExists(atPath: destination.path),
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let rewritten = rekey(data, from: old, to: canonical, suffix: suffix) else { continue }
            // Linking the complete copy leaves an existing canonical file and the downgrade copy intact.
            let temporary = directory.appendingPathComponent(".rekey-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try? rewritten.write(to: temporary, options: .atomic)
            try? FileManager.default.linkItem(at: temporary, to: destination)
        }
    }

    private static func rekey(_ data: Data, from old: String, to canonical: String, suffix: String) -> Data? {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        switch suffix {
        case "-tide-preview.json":
            guard var value = try? decoder.decode(ChsTidePreview.self, from: data), value.stationID == old else { return nil }
            value.stationID = canonical
            return try? encoder.encode(value)
        case "-online.json", "-online-v2":
            if var store = try? decoder.decode(ChsOnlineStore.self, from: data) {
                guard store.stationID == old, store.blocks.allSatisfy({ $0.stationID == old }) else { return nil }
                store.stationID = canonical
                for index in store.blocks.indices { store.blocks[index].stationID = canonical }
                return try? encoder.encode(store)
            }
            guard var value = try? decoder.decode(ChsOnlineWindow.self, from: data), value.stationID == old else { return nil }
            value.stationID = canonical
            return try? encoder.encode(value)
        default:
            guard var value = try? decoder.decode(ChsModel.self, from: data), value.stationID == old else { return nil }
            value.stationID = canonical
            return try? encoder.encode(value)
        }
    }

    static func load<T: Decodable>(_ stationID: String, suffix: String) -> T? {
        if let data = try? Data(contentsOf: url(stationID, suffix: suffix)),
           let model = try? JSONDecoder().decode(T.self, from: data) { return model }
        guard let old = legacyIDs[stationID],
              let data = try? Data(contentsOf: url(old, suffix: suffix)),
              let rewritten = rekey(data, from: old, to: stationID, suffix: suffix + ".json") else { return nil }
        return try? JSONDecoder().decode(T.self, from: rewritten)
    }

    static func save<T: Encodable>(_ value: T, id: String, suffix: String) throws {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        try Task.checkCancellation()
        try data.write(to: url(id, suffix: suffix), options: .atomic)
        // Tide and fitted-current writes both reload the widget.
        WidgetReload.trigger()
    }

    static func load(_ stationID: String) -> ChsModel? { load(stationID, suffix: "") }
    static func save(_ model: ChsModel) throws {
        try save(model, id: model.stationID, suffix: "")
        try? FileManager.default.removeItem(at: url(model.stationID, suffix: "-tide-preview"))
    }
}

extension ChsModelStore {
    /// Current models must pass the same recipe/window check as the detail loader.
    static func fittedIDs(in directory: URL = dir) -> Set<String> {
        migrateFiles(in: directory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.compactMap { name -> String? in
            guard name.hasSuffix(".json") || name.hasSuffix("-online-v2") else { return nil }
            let stem = name.hasSuffix(".json") ? String(name.dropLast(5)) : name
            if stem.hasSuffix("-online") || stem.hasSuffix("-online-v2") {
                let suffix = stem.hasSuffix("-online-v2") ? "-online-v2" : "-online"
                let id = stationID(fromFilenameStem: String(stem.dropLast(suffix.count)))
                let store: ChsOnlineStore?
                if directory == dir {
                    store = loadOnline(id)
                } else if let data = try? Data(contentsOf: directory.appendingPathComponent(name)) {
                    let decoder = JSONDecoder()
                    store = (try? decoder.decode(ChsOnlineStore.self, from: data))
                        ?? (try? decoder.decode(ChsOnlineWindow.self, from: data)).map {
                            ChsOnlineStore(stationID: $0.stationID, blocks: [$0])
                        }
                } else { store = nil }
                guard let store, store.stationID == id,
                      store.blocks.contains(where: { $0.stationID == id && $0.hasVectors && $0.times.count > 1 }) else { return nil }
                return id + "-online"
            }
            guard stem.hasSuffix("-current") else { return stationID(fromFilenameStem: stem) }
            let id = stationID(fromFilenameStem: String(stem.dropLast("-current".count)))
            guard let gate = ChsCurrentGateInfo.all.first(where: { $0.id == id }),
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let model = try? JSONDecoder().decode(ChsModel.self, from: data),
                  gate.usableModel(model) != nil else { return nil }
            return id + "-current"
        })
    }
}

extension StationItem {
    /// Whether this device holds the model `WidgetStationLoader` would read
    /// for this station. The watch lists nothing it cannot open (#521).
    /// An online current's saved window can still miss the date; that stays
    /// the loader's check, and its detail says so.
    func isResolvable(fitted: Set<String>) -> Bool {
        switch self {
        case .tide, .current: true
        case .chs(let s): fitted.contains(s.id)
        case .chsGate(let g): fitted.contains(g.reference)
        case .chsCurrent(let c): fitted.contains(c.id + (c.isOnline ? "-online" : "-current"))
        }
    }
}

/// Translate between the legacy fit convention and the engine's M3/S3/M7 arguments.
/// Applying this twice returns the original phases, so older paired devices keep reading saved fits.
func translatedLegacyFitPhases(_ constituents: [Con]) -> [Con] {
    constituents.map { constituent in
        guard ["M3", "S3", "M7"].contains(constituent.name) else { return constituent }
        return Con(name: constituent.name, amplitude: constituent.amplitude,
                   phase: (constituent.phase + 180).truncatingRemainder(dividingBy: 360))
    }
}

extension ChsStationInfo {
    var previewIdentity: TideStationRecord {
        TideStationRecord(id: id, name: name, region: region, aliases: aliases,
                          latitude: latitude, longitude: longitude, timezone: timezone,
                          chartDatum: "LLWLT", datumOffset: 0, constituents: [])
    }
    /// A fitted CHS station renders through the exact same record/engine/view
    /// path as a bundled NOAA station — provenance shows only in the footer.
    func record(with model: ChsModel) -> TideStationRecord {
        // A silent gauge still has an availability record and may report again.
        let gauge = live == nil ? nil : stationCode.map {
            ChsObservationGauge(stationCode: $0, fittedStationID: model.iwlsID)
        }
        return TideStationRecord(
            id: id, name: name, region: region, aliases: aliases,
            latitude: latitude, longitude: longitude, timezone: timezone,
            chartDatum: "LLWLT",  // CHS chart datum: Lower Low Water, Large Tide
            datumOffset: model.offset,
            constituents: translatedLegacyFitPhases(model.constituents),
            chsObservationGauge: gauge)
    }
}

extension ChsModelStore {
    static func loadTidePreview(_ id: String) -> ChsTidePreview? {
        let preview: ChsTidePreview? = load(id, suffix: "-tide-preview")
        return preview?.stationID == id ? preview : nil
    }

    static func saveTidePreview(_ preview: ChsTidePreview) throws {
        try save(preview, id: preview.stationID, suffix: "-tide-preview")
    }
}

extension TideStationRecord {
    /// Fitted-on-device CHS station, vs a bundled NOAA harmonic station.
    var isChs: Bool { isChsStationKey(id) }
}

/// Presentation cadence follows each engine recipe independently of the request grid.
enum ChsGrid {
    static let minutes = ChsCurrentFit.sampleMinutes
    static let ms = Double(minutes) * 60_000
    static let seconds = Double(minutes) * 60
    static let tideSeconds = Double(ChsTideFit.sampleMinutes) * 60
}
