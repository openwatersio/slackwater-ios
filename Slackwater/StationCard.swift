import SwiftUI
import SlackwaterKit

func cardDownloadLabel(_ job: ChsJob, position: Int?, at now: Date = appNow()) -> String {
    switch job.status {
    case .downloading:
        return String(localized: "Downloading", comment: "Compact download status.")
    case .pending:
        if let due = job.retryAfter {
            guard due > now else { return String(localized: "Retrying", comment: "Compact download status.") }
            let minutes = max(1, Int((due.timeIntervalSince(now) / 60).rounded(.up)))
            return String(localized: "Retrying in \(minutes) min", comment: "Compact retry delay. The integer is a number of minutes; 'min' remains invariant.")
        }
        return position.map {
            $0 <= 1
                ? String(localized: "Next", comment: "First position in the download queue.")
                : String(localized: "\(ordinal($0)) in line", comment: "Download queue position. The value is a locale-formatted ordinal.")
        } ?? String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.")
    case .ready: return String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.")
    case .failed: return String(localized: "Failed", comment: "Compact download status.")
    }
}

func onlineCardDownloadLabel(state: ChsFitService.OnlineFetchState, position: Int?,
                             at now: Date = appNow()) -> String? {
    switch state {
    case .fetching: return String(localized: "Downloading", comment: "Compact download status.")
    case .deferred(let due):
        guard due > now else { return String(localized: "Retrying", comment: "Compact download status.") }
        let minutes = max(1, Int((due.timeIntervalSince(now) / 60).rounded(.up)))
        return String(localized: "Retrying in \(minutes) min", comment: "Compact retry delay. The integer is a number of minutes; 'min' remains invariant.")
    case .idle: return position.map {
        $0 <= 1
            ? String(localized: "Next", comment: "First position in the download queue.")
            : String(localized: "\(ordinal($0)) in line", comment: "Download queue position. The value is a locale-formatted ordinal.")
    }
    case .failed: return nil
    }
}
/// One eager seed, remembered. A preview shows one card at a time, so a
/// single entry is the whole cache; it holds for a minute, the same
/// freshness the map's own pins carry (`PIN_REFRESH_S`).
///
/// Lock-protected rather than actor-isolated: SwiftUI calls `init` wherever
/// it rebuilds a body, and a lock around one comparison is smaller than
/// moving every card initialiser onto an actor.
final class SeedCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var key: String?
    private var at = Date.distantPast
    private var cached: Value?

    func value(for key: String, now: Date, build: () -> Value) -> (value: Value, at: Date) {
        lock.lock(); defer { lock.unlock() }
        if self.key == key, let cached, (0..<PIN_REFRESH_S).contains(now.timeIntervalSince(at)) { return (cached, at) }
        let value = build()
        (self.key, at, cached) = (key, now, value)
        return (value, at)
    }
}

private let tideSeeds = SeedCache<(CardState, StationCardGraph)>()
private let currentSeeds = SeedCache<(CurrentCardState, StationCardGraph)>()

struct StationItemCard: View {
    let item: StationItem
    let imperial: Bool
    var km: Double? = nil
    var eager = false
    var liveEnabled = false

    var body: some View {
        switch item {
        case .tide(let info): StationCardView(info: info, imperial: imperial, km: km, eager: eager, liveEnabled: liveEnabled)
        case .current(let info): CurrentCardView(info: info, km: km, eager: eager)
        case .chs(let info): ChsCardView(info: info, imperial: imperial, km: km, eager: eager, liveEnabled: liveEnabled)
        case .chsGate(let gate): ChsGateCardView(gate: gate, km: km)
        case .chsCurrent(let gate): ChsCurrentGateCardView(gate: gate, km: km, eager: eager)
        }
    }
}

extension StationCardGraph {
    @MainActor
    func displayedTideGraph(liveEnabled: Bool, store: LiveReadingsStore?, reading: LiveReading?, at time: Date) -> Self {
        guard !liveRun.isEmpty else { return self }
        if liveEnabled, let reading, (0..<liveReadingLifetime).contains(time.timeIntervalSince(reading.time)),
           store?.readings.contains(reading) == true {
            return self
        }
        var prediction = self
        prediction.liveRun = []
        return prediction
    }
}

struct StationCardView: View {
    let name: String
    let region: String
    let imperial: Bool
    var km: Double? = nil
    /// Resolved off the first frame, in `.task`. A bundled NOAA station enters
    /// through `init(info:)` and its record is decoded on demand (#317); a
    /// CHS-fitted port already has one and hands it over directly.
    private let resolve: @Sendable () async -> TideStationRecord?
    private let liveEnabled: Bool
    private let chsLive: Bool
    @State private var hasLinkedGauge = false
    private let preview: ChsTidePreview?
    /// A refit replaces a Canadian port's record under a card that keeps its identity.
    private let fitKey: Int
    private let status: CardStatus?
    private let statusDetail: String?
    private let downloadProgress: Double?
    @State private var state: CardState?
    @State private var graph: StationCardGraph?
    @State private var calculatedAt: Date?
    @State private var appliedInputKey: String?
    @State private var appliedRevision = 0
    @State private var appliedReading: LiveReading?
    @State private var liveReadings: LiveReadingsStore?
    @Environment(\.cardRefreshTime) private var refreshTime
    @Environment(\.scenePhase) private var scenePhase

    private var inputKey: String { "\(imperial)-\(preview?.fetchedAt.timeIntervalSince1970 ?? 0)-\(fitKey)" }
    private var refreshKey: String { "\(inputKey)-\(refreshTime?.timeIntervalSince1970 ?? 0)" }

    init(record: TideStationRecord, imperial: Bool, km: Double? = nil, eager: Bool = false,
         liveEnabled: Bool = false, chsLive: Bool = false, preview: ChsTidePreview? = nil, status: CardStatus? = nil, statusDetail: String? = nil, downloadProgress: Double? = nil) {
        name = record.name
        region = record.region
        self.imperial = imperial
        self.km = km
        resolve = { record }
        fitKey = record.isChs ? record.hashValue : 0
        self.liveEnabled = liveEnabled
        self.chsLive = chsLive
        self.preview = preview
        self.status = status
        self.statusDetail = statusDetail
        self.downloadProgress = downloadProgress
        if eager { seed(record) }
    }

    init(info: StationIndexInfo, imperial: Bool, km: Double? = nil, eager: Bool = false, liveEnabled: Bool = false) {
        name = info.name
        region = info.region
        self.liveEnabled = liveEnabled
        chsLive = false
        self.imperial = imperial
        self.km = km
        resolve = { await info.resolveTideRecord() }
        fitKey = 0
        preview = nil
        status = nil
        statusDetail = nil
        downloadProgress = nil
        if eager, let record = info.tideRecord { seed(record) }
    }

    /// Eager: state and curve computed IN init, so the card's first frame is
    /// complete. The map preview panel needs this — its entrance captures
    /// the first frame, and a `.task`-resolved curve arrives after the slide
    /// has started and animates separately from the chrome. The list keeps
    /// the lazy path (#317: no first-frame computation per row).
    ///
    /// Memoised, because `init` runs on every body pass of the view holding
    /// the card while `State(initialValue:)` keeps only the first — without
    /// the cache this put a full prediction on the main thread every time
    /// `StationListView` republished, and it observes `LocationService`,
    /// which publishes continuously while the map is up.
    private mutating func seed(_ record: TideStationRecord) {
        let now = appNow()
        if let preview, preview.coverage?.contains(now) != true { return }
        let station: any TidePredicting = preview.map { $0 as any TidePredicting } ?? record.engineStation
        let seeded = tideSeeds.value(for: "\(record.id)-\(inputKey)", now: now) {
            (record.cardState(at: now, station: station), record.cardGraph(at: now, imperial: imperial, station: station))
        }
        _hasLinkedGauge = State(initialValue: linkedGauge(for: record) != nil)
        _state = State(initialValue: seeded.value.0)
        _graph = State(initialValue: seeded.value.1)
        _calculatedAt = State(initialValue: seeded.at)
        _appliedInputKey = State(initialValue: inputKey)
    }

    var body: some View {
        let revision = liveReadings?.revision ?? 0
        let displayed = graph?.displayedTideGraph(liveEnabled: liveEnabled, store: liveReadings,
                                                  reading: appliedReading, at: cardCalculationTime(refreshTime))
        let liveHeight = displayed?.liveRun.last?.value
        let fetching = liveEnabled && scenePhase == .active && liveReadings?.fetching == true
        StationCard(name: name, region: region, km: km, status: status, usableWhileDownloading: preview != nil, statusDetail: statusDetail, downloadProgress: downloadProgress, graph: displayed) {
            if let state {
                ConditionsItem(reading: .tide(state, imperial: imperial), liveHeight: liveHeight,
                               showsGauge: chsLive || hasLinkedGauge, showLiveDot: fetching || liveHeight != nil,
                               pulseLiveDot: fetching && !uiTestQuiet)
            }
        }
        .task(id: liveEnabled && scenePhase == .active && state != nil) {
            guard liveEnabled, scenePhase == .active, state != nil else { return }
            await followGauge()
        }
        .task(id: "\(refreshKey)-\(revision)") {
            let now = cardCalculationTime(refreshTime)
            if let preview, preview.coverage?.contains(now) != true {
                state = nil
                graph = nil
                return
            }
            if appliedRevision == revision, appliedInputKey == inputKey,
               cardCalculationIsCurrent(calculatedAt, refreshTime: refreshTime) { return }
            guard let record = await resolve(), !Task.isCancelled else { return }
            let station: any TidePredicting = preview.map { $0 as any TidePredicting } ?? record.engineStation
            let imperial = imperial
            let reading = liveReadings?.freshReading(at: now)
            let readings = reading == nil ? [] : liveReadings?.readings.filter { $0.time >= now - LivePlan.cardWindow } ?? []
            guard let result = await cardPrediction({
                var chart = record.cardGraph(at: now, imperial: imperial, station: station)
                if !readings.isEmpty {
                    chart.liveRun = chart.observationRun(readings, station: station)
                }
                return (record.cardState(at: now, station: station), chart)
            }) else { return }
            appliedReading = reading
            appliedRevision = revision
            hasLinkedGauge = linkedGauge(for: record) != nil
            state = result.0
            graph = result.1
            calculatedAt = now
            appliedInputKey = inputKey
        }
    }

    private func followGauge() async {
        if liveReadings == nil {
            guard let record = await resolve(), !Task.isCancelled,
                  let link = liveGauge(for: record, premium: liveEnabled, preview: preview != nil) else { return }
            #if DEBUG
            if FixtureLiveSource.enabled {
                liveReadings = LiveReadingsStore(source: FixtureLiveSource(station: record.engineStation, delay: .seconds(6)),
                                                scope: .card)
            }
            #endif
            if liveReadings == nil, !networkKillSwitch {
                liveReadings = LiveReadingsCache.shared.store(for: link, source: link.appSource, card: true)
            }
        }
        await liveReadings?.run()
    }
}

extension ChsStationInfo {
    var hasLiveGauge: Bool { live?.available == true && stationCode?.isEmpty == false }
}

/// A Canadian (CHS) tide port. Fitted: the ordinary tide card, navigable.
/// Not yet fitted: the same card shell with identity and an honest message
/// — never an empty chart, never a spinner to nothing.
struct ChsCardView: View {
    let info: ChsStationInfo
    let imperial: Bool
    var km: Double? = nil
    var eager = false
    var liveEnabled = false
    @ObservedObject private var service = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared
    @Environment(\.cardRefreshTime) private var refreshTime

    var body: some View {
        switch service.state(info.id, at: cardCalculationTime(refreshTime)) {
        case .fitted(let record):
            StationCardView(record: record, imperial: imperial, km: km, eager: eager,
                            liveEnabled: liveEnabled, chsLive: info.hasLiveGauge)
                // A new gauge resets the card. The station is part of the identity because
                // LazyVGrid draws only the first of several cards that share one.
                .id([info.id, record.chsObservationGauge?.fittedStationID])
        case .preview(let preview):
            StationCardView(record: info.previewIdentity, imperial: imperial, km: km, eager: eager,
                            chsLive: info.hasLiveGauge, preview: preview, status: cardStatus(id: info.id),
                            statusDetail: cardStatusDetail(id: info.id, status: cardStatus(id: info.id)),
                            downloadProgress: service.queue.job(info.id)?.downloadProgress)
        case .fitting:
            pending()
        case .pending:
            pending()
        case .failed:
            pending()
        }
    }

    private func pending() -> ChsPendingCard {
        let status = listCardStatus(id: info.id)
        return ChsPendingCard(name: info.name, region: info.region, id: info.id, km: km,
                              status: status, detail: cardStatusDetail(id: info.id, status: status),
                              progress: status == .downloading ? service.queue.job(info.id)?.downloadProgress ?? 0 : nil,
                              showsGauge: info.hasLiveGauge)
    }
}

/// The not-yet-fitted CHS shell: identity + one status strip, no numbers.
/// Shared by the tide ports and the derived gates —
/// a gate is pending exactly while its reference port is.
struct ChsPendingCard: View {
    let name: String
    let region: String
    let id: String
    var km: Double? = nil
    let status: CardStatus
    var detail: String? = nil
    var progress: Double? = nil
    var showsGauge = false

    var body: some View {
        StationCard(name: name, region: region, km: km,
                    status: status,
                    statusDetail: detail,
                    downloadProgress: progress,
                    opacity: 0.82,  // visibly quieter than a station with numbers
                    showsGauge: showsGauge, trailing: { EmptyView() })
            // Named per station. "Some card on screen says 'Canadian tidal
            // predictions'" was a unique locator with a handful of Canadian stations and
            // is meaningless with a thousand — every undownloaded station says it, so a test
            // waiting for THIS station's copy to go never sees it go.
            .accessibilityIdentifier("chs-pending-\(ChsModelStore.legacyIDs[id] ?? id)")
    }
}

/// A derived gate's card: identity, flow direction, and a schematic curve with
/// slack times; no speed is shown. Pending while its reference port is unfitted.
struct ChsGateCardView: View {
    let gate: ChsGateInfo
    var km: Double? = nil
    @ObservedObject private var service = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared

    /// Phase → tone. `static` so tests can call it without mounting the view.
    static func glyphTone(_ phase: DerivedPhase?) -> StationGlyph.Tone {
        switch phase {
        case .flood: .flood
        case .ebb: .ebb
        case .slack: .slack
        case nil: .unknown
        }
    }

    var body: some View {
        switch service.state(gate.reference) {
        case .fitted(let port):
            DerivedGateCardView(record: DerivedGateRecord(gate: gate, port: port), km: km)
        case .preview:
            pending()
        case .fitting:
            pending()
        case .pending:
            pending()
        case .failed:
            pending()
        }
    }

    /// A derived gate waits on its reference PORT's tidal download.
    private func pending() -> ChsPendingCard {
        let status = listCardStatus(id: gate.reference)
        return ChsPendingCard(name: gate.name, region: gate.region, id: gate.id, km: km,
                              status: status, detail: cardStatusDetail(id: gate.reference, status: status),
                              progress: status == .downloading ? service.queue.job(gate.reference)?.downloadProgress ?? 0 : nil)
    }

}

struct DerivedGateCardView: View {
    let record: DerivedGateRecord
    var km: Double? = nil
    @Environment(\.cardRefreshTime) private var refreshTime
    @State private var state: DerivedGateCardState?
    @State private var graph: StationCardGraph?

    var body: some View {
        StationCard(name: record.gate.name, region: record.gate.region, km: km, graph: graph) {
            if let state {
                ConditionsItem(reading: .gate(state.phase))
            }
        }
        .task(id: CardRefreshInput(time: refreshTime, record: record)) {
            let now = cardCalculationTime(refreshTime)
            let record = record
            guard let result = await cardPrediction({
                (record.cardState(at: now), record.cardGraph(at: now))
            }) else { return }
            state = result.0
            graph = result.1
        }
    }
}

/// A validated CHS current gate. Fitted: the ordinary current card — real
/// velocities, navigable. Not yet fitted: the pending shell in the established
/// register, naming currents — never an empty chart.
struct ChsCurrentGateCardView: View {
    let gate: ChsCurrentGateInfo
    var km: Double? = nil
    var eager = false
    @ObservedObject private var service = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared
    /// Only ever read for an online gate — a fitted gate never touches this.
    @State private var onlineStore: ChsOnlineStore?
    @State private var legacyOnlineStore: ChsOnlineStore?
    @Environment(\.cardRefreshTime) private var refreshTime

    var body: some View {
        Group {
            if gate.isOnline {
                onlineCard
            } else {
                switch service.currentState(gate.id) {
                case .fitted(let record):
                    CurrentCardView(record: record, km: km,
                                    provisional: service.isProvisional(gate.id) ? gate : nil, bounded: gate.isBounded,
                                    eager: eager)
                case .fitting:
                    pending()
                case .pending:
                    pending()
                case .failed:
                    pending()
                }
            }
        }
        .task(id: refreshTime) { refreshOnlineWindow() }
        // The fitted path re-renders off `service.currentRecords` (the
        // `@ObservedObject` above) the moment a fit lands. An online gate's
        // data isn't in that dictionary — it's a disk read — so without this
        // the row stayed on its stale `.task`-time read: opening the gate's
        // detail (which fetches, saves, and pops back to this same
        // still-mounted row) never re-fired `.task`, and the card sat on
        // "fetched when connected" after the fetch had already landed.
        // `onlineFetchStamp` is the same "something changed, reload" signal
        // for the online-gate seam that `currentRecords` already is for the
        // fitted one.
        .onReceive(service.$onlineFetchStamp) { _ in refreshOnlineWindow() }
    }

    private func refreshOnlineWindow() {
        guard gate.isOnline else { return }
        onlineStore = ChsModelStore.loadOnline(gate.id)
        legacyOnlineStore = ChsModelStore.loadLegacyOnline(gate.id)
    }

    private func pending() -> ChsPendingCard {
        let status = listCardStatus(id: gate.id)
        return ChsPendingCard(name: gate.name, region: gate.region, id: gate.id, km: km,
                              status: status, detail: cardStatusDetail(id: gate.id, status: status),
                              progress: status == .downloading ? service.queue.job(gate.id)?.downloadProgress ?? 0 : nil)
    }

    /// The online (fit-reject) gates: a covering fetched window
    /// reads like any other current card; without one, the pending shell
    /// carries the strip `onlineGateStatus` picks — never a queue status this
    /// gate can't be in.
    @ViewBuilder private var onlineCard: some View {
        let now = cardCalculationTime(refreshTime)
        let today = dayLocal(now, gate.tz)
        let cutoff = service.onlinePredictionEnds[gate.id]
        let short = onlineStore?.shortBlock(covering: today, through: now)
        if let block = onlineStore?.block(covering: today, predictionEnd: cutoff) ?? short,
           now <= block.end {
            OnlineGateCardView(gate: gate, window: block, km: km)
        } else if let speed = legacyOnlineStore?.blocks.lazy.compactMap({ $0.signedSpeed(at: cardCalculationTime(refreshTime)) }).first {
            let fetchState = service.onlineState(gate.id)
            let status = onlineGateStatus(nil, online: net.online, state: fetchState, position: service.onlinePosition(gate.id))
            StationCard(name: gate.name, region: gate.region, km: km,
                        status: status == .notQueued ? nil : status, usableWhileDownloading: true,
                        statusDetail: onlineCardDownloadLabel(state: fetchState, position: service.onlinePosition(gate.id))) {
                LegacyAxisReading(speed: speed)
            }
        } else {
            let previous = onlineStore?.blocks.last
            let fetchState = service.onlineState(gate.id)
            let position = service.onlinePosition(gate.id)
            // The list distinguishes never fetched from expired (#93), while
            // the shared detail status remains `.offline` so it cannot offer
            // a download action without a connection.
            let status = onlineGateStatus(previous, online: net.online,
                                          state: fetchState, position: position)
            let listStatus = status == .offline
                ? (previous == nil ? CardStatus.notDownloaded : .expired) : status
            ChsPendingCard(name: gate.name, region: gate.region, id: gate.id, km: km,
                           status: listStatus,
                           detail: onlineCardDownloadLabel(state: fetchState, position: position),
                           progress: listStatus == .downloading ? service.onlineProgress[gate.id] ?? 0 : nil)
        }
    }
}

/// A legacy download contains only the speed projected onto the station axis.
struct LegacyAxisReading: View {
    let speed: Double
    @AppStorage(speedUnitKey, store: AppGroup.defaults) private var speedUnit = "kn"

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("Approximate axis speed")
                .font(.caption2)
                .foregroundStyle(SN.foam)
            Text("\(formatSpeed(abs(speed), unit: speedUnit)) \(speedUnitLabel(speedUnit))")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(String(localized: "Approximate axis speed")) \(formatSpeed(abs(speed), unit: speedUnit)) \(spokenUnit(speedUnitLabel(speedUnit)))")
    }
}

/// An online gate's list card with a covering fetched window: same shell and
/// reading treatment as `CurrentCardView`, off `ChsOnlineWindow.cardState`
/// instead of a `CurrentStationRecord` — this gate has no harmonic model to
/// build one from.
struct OnlineGateCardView: View {
    let gate: ChsCurrentGateInfo
    let window: ChsOnlineWindow
    var km: Double? = nil
    @AppStorage(speedUnitKey, store: AppGroup.defaults) private var speedUnit = "kn"
    @AppStorage(AppGroup.slackWindowSpeedKey, store: AppGroup.defaults)
    private var slackWindowSpeed = defaultSlackThresholdKn

    @Environment(\.cardRefreshTime) private var refreshTime

    var body: some View {
        let now = cardCalculationTime(refreshTime)
        let state = window.cardState(at: now)
        let graph = window.cardGraph(at: now, unit: speedUnit,
                                     threshold: normalizedSlackThresholdKn(slackWindowSpeed))
        StationCard(name: gate.name, region: gate.region, km: km, graph: graph) {
            ConditionsItem(reading: .current(
                magnitude: state.magnitude,
                direction: state.direction,
                speed: state.signed,
                unit: speedUnit,
                inWindow: graph.isSlack(at: now),
                directionUnknown: state.directionUnknown))
        }
    }
}

/// The current-station card: same layout-A shell, but the reading is signed
/// velocity — speed + set arrow + Flooding/Ebbing, a Slack pill at slack, and
/// the next slack/max as the detail line (web StationCard's current layout).
struct CurrentCardView: View {
    let name: String
    let region: String
    var km: Double? = nil
    /// Set while this gate is showing its 60-day fast answer. On the LIST card
    /// that is the ongoing download status and a `~` on the readings — nothing
    /// else. The measured timing tolerance lives in the detail notice.
    var provisional: ChsCurrentGateInfo? = nil
    var bounded = false
    /// The caller's own record, when it has one. A CHS fit is replaced under
    /// an open list when a refinement lands, so it has to stay observable; a
    /// bundled NOAA station's record never changes and is decoded on demand
    /// in `.task` instead of on the first frame (#317).
    private let fitted: CurrentStationRecord?
    private let resolve: @Sendable () async -> CurrentStationRecord?
    @AppStorage(speedUnitKey, store: AppGroup.defaults) private var speedUnit = "kn"
    @AppStorage(AppGroup.slackWindowSpeedKey, store: AppGroup.defaults)
    private var slackWindowSpeed = defaultSlackThresholdKn
    @State private var record: CurrentStationRecord?
    @State private var state: CurrentCardState?
    @State private var graph: StationCardGraph?
    @State private var graphKey: String?
    @State private var calculatedAt: Date?
    @Environment(\.cardRefreshTime) private var refreshTime

    private var graphInputKey: String {
        "\(speedUnit)-\(normalizedSlackThresholdKn(slackWindowSpeed))"
    }

    private var refreshKey: CardRefreshInput<CurrentStationRecord?> {
        .init(time: refreshTime, record: fitted, settings: graphInputKey)
    }

    init(record: CurrentStationRecord, km: Double? = nil, provisional: ChsCurrentGateInfo? = nil, bounded: Bool = false,
         eager: Bool = false) {
        name = record.name
        region = record.region
        self.km = km
        self.provisional = provisional
        self.bounded = bounded
        fitted = record
        resolve = { record }
        if eager { seed(record) }
    }

    init(info: StationIndexInfo, km: Double? = nil, eager: Bool = false) {
        name = info.name
        region = info.region
        self.km = km
        fitted = nil
        resolve = { await info.resolveCurrentRecord() }
        if eager, let record = info.currentRecord { seed(record) }
    }

    /// See `StationCardView.seed` — first frame complete for the map
    /// preview, memoised for the same reason.
    private mutating func seed(_ record: CurrentStationRecord) {
        let unit = AppGroup.defaults.string(forKey: speedUnitKey) ?? "kn"
        let now = appNow()
        let tilde = provisional != nil || bounded
        let seeded = currentSeeds.value(for: "\(record.id)-\(unit)-\(tilde)-\(slackThresholdKn)-\(record.isChs ? record.hashValue : 0)", now: now) {
            (record.cardState(at: now), record.cardGraph(at: now, unit: unit, tilde: tilde))
        }
        _record = State(initialValue: record)
        _state = State(initialValue: seeded.value.0)
        _graph = State(initialValue: seeded.value.1)
        _graphKey = State(initialValue: "\(unit)-\(slackThresholdKn)")
        _calculatedAt = State(initialValue: seeded.at)
    }

    private var status: CardStatus? {
        provisional.map { cardStatus(id: $0.id) }
    }

    var body: some View {
        StationCard(name: name, region: region, km: km,
                    status: status, usableWhileDownloading: provisional != nil,
                    statusDetail: provisional.flatMap { cardStatusDetail(id: $0.id, status: cardStatus(id: $0.id)) },
                    downloadProgress: provisional.flatMap { ChsFitService.shared.queue.job($0.id)?.downloadProgress },
                    graph: graph) {
            if let state {
                ConditionsItem(reading: .current(
                    magnitude: state.magnitude,
                    direction: state.direction,
                    speed: state.signed,
                    unit: speedUnit,
                    tilde: provisional != nil || bounded,
                    inWindow: graph?.isSlack(at: cardCalculationTime(refreshTime)) ?? false,
                    directionUnknown: state.directionUnknown))
            }
        }
        .task(id: refreshKey) {
            let key = graphInputKey
            if let fitted, fitted != record { record = fitted; calculatedAt = nil }
            if graphKey == key, cardCalculationIsCurrent(calculatedAt, refreshTime: refreshTime) { return }
            if record == nil { record = await resolve() }
            guard !Task.isCancelled else { return }
            guard let record else { return }
            let now = cardCalculationTime(refreshTime)
            let unit = speedUnit
            let tilde = provisional != nil || bounded
            let threshold = normalizedSlackThresholdKn(slackWindowSpeed)
            guard let result = await cardPrediction({
                (record.cardState(at: now), record.cardGraph(at: now, unit: unit, tilde: tilde, threshold: threshold))
            }) else { return }
            state = result.0
            graph = result.1
            graphKey = key
            calculatedAt = now
        }

    }
}

/// A clean semidiurnal sine for the preview cards. `phase` slides the wave
/// under the now mark (one swing in from the left edge): 2 puts extremes at
/// h ∈ {-5.1, 1.1, 7.3, 13.5}; 3.1 puts a crest exactly at now.
// One line so TypeScaleTests' enclosingDeclaration walk can own the
// formatter calls below (it only recognizes a declaration whose line ends
// with the opening brace).
private func previewGraph(scale: Double, offset: Double, includesZero: Bool, phase: Double = 2, label: (Double) -> String) -> StationCardGraph {
    let now = Date()
    let swing = StationCardGraph.swing / 3600  // hours between extremes
    let backH = StationCardGraph.backWindow / 3600
    let forwardH = StationCardGraph.forwardWindow / 3600
    func value(_ h: Double) -> Double { sin((h + phase) / swing * .pi) * scale + offset }
    let extremeHours = (-2...3).map { swing * (0.5 + Double($0)) - phase }
        .filter { (-backH...forwardH).contains($0) }
    // Analytic slack windows for the sine: |A·sin| = threshold solves to a
    // half-width of swing/π·asin(t/A) around each zero crossing. Spelled as
    // a plain loop with explicit types — the closure-chain form sent the
    // type-checker into the weeds.
    var windows: [WindowRun] = []
    if includesZero {
        let ratio: Double = min(1.0, defaultSlackThresholdKn / scale)
        let halfW: Double = swing / Double.pi * asin(ratio)
        for k in -1...3 {
            let z: Double = swing * Double(k) - phase
            guard z >= -backH, z <= forwardH else { continue }
            let start = now.addingTimeInterval((z - halfW) * 3600)
            let end = now.addingTimeInterval((z + halfW) * 3600)
            windows.append(WindowRun(start: start, end: end))
        }
    }
    return StationCardGraph(
        points: stride(from: -backH, through: forwardH, by: 0.25).map {
            .init(time: now.addingTimeInterval($0 * 3600), value: value($0))
        },
        extremes: extremeHours.map { h in
            let t = now.addingTimeInterval(h * 3600)
            return .init(time: t, value: value(h),
                         valueText: label(value(h)),
                         spokenText: label(value(h)),
                         timeText: cardTime(t, .current),
                         high: value(h) > offset,
                         // Signed preview curves are currents: opposing sets.
                         deg: includesZero ? (value(h) > offset ? 140 : 320) : nil)
        },
        now: now,
        includesZero: includesZero,
        windows: windows)
}

#Preview {
    ZStack {
        SN.canvas.ignoresSafeArea()
        ScrollView {
            VStack(spacing: 16) {
            StationCard(
                name: "Point Atkinson",
                region: "British Columbia",
                km: 12.4,
                graph: previewGraph(scale: 1.4, offset: 1.7, includesZero: false) {
                    "\(formatHeight($0, imperial: false)) m"
                }
            ) {
                ConditionsItem(reading: .tide(
                    CardState(height: 3.1, rising: true, next: nil),
                    imperial: false))
            }
            StationCard(
                name: "First Narrows",
                region: "Lions Gate Bridge",
                km: 8.7,
                graph: previewGraph(scale: 2.2, offset: 0, includesZero: true) {
                    "\(formatSpeed(abs($0), unit: "kn")) kn"
                }
            ) {
                ConditionsItem(reading: .current(magnitude: 1.0, direction: 140, speed: 1.0, unit: "kn"))
            }
            // Now exactly at a crest: the now dot and an extreme dot coincide.
            StationCard(
                name: "Tofino",
                region: "British Columbia",
                km: 41.2,
                graph: previewGraph(scale: 1.4, offset: 1.7, includesZero: false, phase: 3.1) {
                    "\(formatHeight($0, imperial: false)) m"
                }
            ) {
                ConditionsItem(reading: .tide(
                    CardState(height: 3.1, rising: false, next: nil),
                    imperial: false))
            }
            StationCard(
                name: "Active Pass",
                region: "British Columbia",
                km: 22.8,
                graph: previewGraph(scale: 2.2, offset: 0, includesZero: true, phase: 3.1) {
                    "\(formatSpeed(abs($0), unit: "kn")) kn"
                }
            ) {
                ConditionsItem(reading: .current(magnitude: 2.2, direction: 320, speed: 2.2, unit: "kn"))
            }
            StationCard(
                name: "Taumatawhakatangihangakoauauotamateaturipukakapikimaungahoronukupokaiwhenuakitanatahu",
                region: "Hawke's Bay",
                km: 12047.3
            ) {
                ConditionsItem(reading: .tide(
                    CardState(height: 1.2, rising: false, next: nil),
                    imperial: false))
            }
            StationCard(
                name: "Victoria Harbour",
                region: "British Columbia",
                status: .downloading,
                opacity: 0.82
            ) {
                EmptyView()
            }
            }
            .padding()
        }
    }
}

@MainActor func listCardStatus(id: String) -> CardStatus {
    let status = cardStatus(id: id)
    return status == .offline ? .notDownloaded : status
}

@MainActor func cardStatusDetail(id: String, status: CardStatus) -> String? {
    guard status.showsAutomaticStatus else { return nil }
    let queue = ChsFitService.shared.queue
    guard let job = queue.job(id) else { return nil }
    return cardDownloadLabel(job, position: queue.position(id))
}

/// The online (fit-reject) gates: never queued, never fitted, so the only
/// question is what is on disk. Called with a window that does NOT cover the
/// strip on screen — a covering one renders as an ordinary reading.
///
/// Pure, and split from the view for it: the nil/stale distinction is the bug
/// #93 named, and it needs a test that doesn't build a card.
func onlineGateStatus(_ window: ChsOnlineWindow?, online: Bool,
                      state: ChsFitService.OnlineFetchState = .idle,
                      position: Int? = nil) -> CardStatus {
    if case .failed = state { return .failed }
    // Offline first: with no signal, neither tapping nor waiting fetches
    // anything, so "get online" is the only true thing to say.
    guard online else { return .offline }
    switch state {
    case .fetching: return .downloading
    case .deferred: return .retrying
    case .failed: return .failed
    case .idle: return position == nil ? .notQueued : .queued
    }
}
