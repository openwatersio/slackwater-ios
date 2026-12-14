// Slackwater — GPL v3. Live gauge readings for Premium tide details, list cards, and Home Screen widgets.
import Foundation
import Observation
import SlackwaterIWLS
import SwiftUI

// MARK: - Who asks

/// A gauge to ask, the tide station whose page is asking, and the chart datum that page draws on.
struct StillwellGauge: Equatable, Sendable {
    let gauge: String
    let tideStation: String
    let chartDatum: String
}

enum LiveGauge: Equatable, Sendable {
    case stillwell(StillwellGauge)
    case chs(ChsObservationGauge)

    var isCHS: Bool {
        if case .chs = self { return true }
        return false
    }

    var appSource: any LiveSource {
        switch self {
        case .stillwell(let gauge): StillwellSource(gauge: gauge)
        case .chs(let gauge): ChsObservationSource(gauge: gauge, session: .tideObservations, pacer: IwlsClient.pacer)
        }
    }

    var widgetSource: any LiveSource {
        switch self {
        case .stillwell(let gauge): StillwellSource(gauge: gauge, session: .widgetTideObservations)
        case .chs(let gauge): ChsObservationSource(gauge: gauge)
        }
    }
}

func liveGauge(for record: TideStationRecord, premium: Bool, preview: Bool) -> LiveGauge? {
    guard premium, !preview else { return nil }
    if record.isChs, let gauge = record.chsObservationGauge, !gauge.fittedStationID.isEmpty {
        return .chs(gauge)
    }
    return linkedGauge(for: record).map(LiveGauge.stillwell)
}

func linkedGauge(for record: TideStationRecord) -> StillwellGauge? {
    guard !record.isSubordinate, !record.isChs, !record.chartDatum.isEmpty,
          let gauge = record.stillwellGauge, !gauge.isEmpty else { return nil }
    return StillwellGauge(gauge: gauge, tideStation: record.id, chartDatum: record.chartDatum)
}

/// Station details show every credit line returned with the gauge readings.
func liveCredit(attribution: [String]) -> String {
    let service = String(localized: "Live readings are smoothed from gauge measurements served by Open Waters' water levels service; they are preliminary.",
                         comment: "Credit under a tide station's chart while it draws live gauge readings. Open Waters is the company name; keep it exact.")
    let lines = attribution.filter { !$0.isEmpty }
    guard !lines.isEmpty else { return service }
    return String(localized: "\(service) Gauge data: \(lines.joined(separator: " · "))",
                  comment: "The live-readings credit followed by the gauge operators' own credit lines, which stay in their original language.")
}

// MARK: - The request and the checks on its answer

let stillwellBase = URL(string: "https://api.openwaters.io/water-levels")!
/// How long past its newest reading a Stillwell gauge speaks for: its readings pass through the source,
/// Stillwell's poller and the API's cache, and often arrive older than `liveFresh`.
let stillwellReach: TimeInterval = 45 * 60
/// How late a reading can reach Stillwell and still be worth asking for again.
let stillwellLate: TimeInterval = 60 * 60

/// The gauge's own readings in metres between two moments. Whole minutes, and no end for a span that runs to now:
/// the API caches by the span asked for, so readers asking the same question in the same minute share one answer.
func stillwellLevelsURL(_ gauge: StillwellGauge, from: Date, to: Date, now: Date) -> URL {
    let first = Date(timeIntervalSince1970: (from.timeIntervalSince1970 / 60).rounded(.down) * 60)
    let last = Date(timeIntervalSince1970: (to.timeIntervalSince1970 / 60).rounded(.up) * 60)
    var c = URLComponents(url: stillwellBase.appendingPathComponent("stations/\(gauge.gauge)/levels"),
                          resolvingAgainstBaseURL: false)!
    var items = [URLQueryItem(name: "start", value: isoMinute(first))]
    if to < now.addingTimeInterval(-60) { items.append(URLQueryItem(name: "end", value: isoMinute(last))) }
    items += [URLQueryItem(name: "units", value: "meters"), URLQueryItem(name: "step", value: "raw")]
    c.queryItems = items
    return c.url!
}

private func isoMinute(_ d: Date) -> String { d.formatted(.iso8601) }

enum StillwellAnswer: Equatable, Sendable {
    case levels(readings: [LiveReading], attribution: [String])
    /// Stillwell has no gauge to serve here this visit: unknown, barred, or offline.
    case none
    /// Worth asking again.
    case failed
    /// Not this station's water on its chart datum from the gauge's own frame, which would draw as a false gap.
    case mismatch
}

/// Readings flagged anything else are ones Stillwell doubts or filled in.
private let keptFlags: Set<String> = ["good", "preliminary"]

func parseStillwellLevels(status: Int, body: Data, gauge: StillwellGauge, from: Date, to: Date) -> StillwellAnswer {
    if status == 404 || status == 451 { return .none }
    guard (200..<300).contains(status),
          let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return .failed }
    if json["status"] as? String == "offline" { return .none }
    guard let levels = json["levels"] as? [Any] else { return .failed }
    // An answer that names no station is not one to judge by: asked again, not taken for a move.
    guard let station = json["station"] as? [String: Any] else { return .failed }
    guard station["tide_station"] as? String == gauge.tideStation, json["datum"] as? String == gauge.chartDatum,
          json["frame"] as? String == "gauge" else { return .mismatch }
    let first = (from.timeIntervalSince1970 / 60).rounded(.down) * 60
    let last = (to.timeIntervalSince1970 / 60).rounded(.up) * 60
    var readings: [LiveReading] = []
    for case let row as [String: Any] in levels {
        guard let flag = row["flag"] as? String, keptFlags.contains(flag),
              let level = row["level"] as? Double, level.isFinite,
              let text = row["time"] as? String, let time = readingTime(text),
              time.timeIntervalSince1970 >= first, time.timeIntervalSince1970 <= last else { continue }
        readings.append(LiveReading(time: time, level: level))
    }
    let lines = (json["attribution"] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
    if !readings.isEmpty && lines.isEmpty { return .failed }
    return .levels(readings: readings.sorted { $0.time < $1.time }, attribution: lines)
}

/// The instant a row names, or nil unless it reads back as written: a lenient parse rolls 30 February into March.
private func readingTime(_ text: String) -> Date? {
    guard let date = (try? Date(text, strategy: .iso8601))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) else { return nil }
    return date.formatted(.iso8601).prefix(19) == text.prefix(19) ? date : nil
}

// MARK: - When to ask

enum LivePlan {
    /// The first request's reach behind now: enough to fill the strip's opening view.
    static let firstHours = 12.0
    /// The furthest behind now the detail ever asks for, and keeps.
    static let maxHours = 96.0
    /// How old the last answer may get before the newest water is asked for again.
    static let refresh: TimeInterval = 10 * 60
    static let refreshHours = 1.0
    /// The pause before a failed request is asked again, and how many times in a row at that pace.
    static let retry: TimeInterval = 60
    static let retries = 3
}

struct LiveAsk: Equatable, Hashable, Sendable {
    let from: Date
    let to: Date
}

/// The hours already asked for, and when the newest of them was.
struct LiveHave: Equatable, Sendable {
    let from: Date
    let to: Date
    let fetchedAt: Date
}

/// The next request, or nil when there is nothing to ask. `overlap` is how far a refresh looks back over hours
/// already asked for, where readings reach the source late.
func nextLiveAsk(now: Date, have: LiveHave?, overlap: TimeInterval = 0) -> LiveAsk? {
    let hour: TimeInterval = 3600
    let floor = now.addingTimeInterval(-LivePlan.maxHours * hour)
    guard let have else { return LiveAsk(from: now.addingTimeInterval(-LivePlan.firstHours * hour), to: now) }
    if now.timeIntervalSince(have.fetchedAt) >= LivePlan.refresh {
        // From the last answer when that is further back than a refresh reaches, so a long absence leaves no hole.
        let from = max(min(now.addingTimeInterval(-LivePlan.refreshHours * hour), have.to.addingTimeInterval(-overlap)), floor)
        return LiveAsk(from: from, to: now)
    }
    if have.from.timeIntervalSince(floor) >= 60 { return LiveAsk(from: floor, to: have.from) }
    return nil
}

// MARK: - Sources

/// CHS supplies a retry delay only for transient failures. Other failures follow the store's refresh plan.
enum LiveAnswer: Sendable {
    case readings([LiveReading], attribution: [String])
    case failed
    case retry(after: TimeInterval)
    case none
}

protocol LiveSource: Sendable {
    func ask(_ ask: LiveAsk) async -> LiveAnswer
}

/// A gauge in Stillwell. An answer for other water is taken as no gauge, since asking again would not change it.
struct StillwellSource: LiveSource {
    let gauge: StillwellGauge
    var session: URLSession = .tideObservations
    var now: @Sendable () -> Date = { appNow() }

    func ask(_ ask: LiveAsk) async -> LiveAnswer {
        var request = URLRequest(url: stillwellLevelsURL(gauge, from: ask.from, to: ask.to, now: now()))
        request.timeoutInterval = LiveReadingsStore.timeout
        guard let (body, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .failed }
        switch parseStillwellLevels(status: status, body: body, gauge: gauge, from: ask.from, to: ask.to) {
        case .levels(let readings, let attribution): return .readings(readings, attribution: attribution)
        case .none, .mismatch: return .none
        case .failed: return .failed
        }
    }
}

extension URLSession {
    /// No cookies, no stored responses: beyond what every request carries (the address it comes from, the app's
    /// user agent and language), it names only the gauge and the hours.
    static let tideObservations = observationSession(timeout: LiveReadingsStore.timeout)
    static let widgetTideObservations = observationSession(timeout: 4)

    private static func observationSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        // The request's own timeout only limits a silence; this limits the whole answer.
        configuration.timeoutIntervalForResource = timeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}

struct ChsObservationSource: LiveSource {
    private struct Station: Decodable {
        struct Series: Decodable {
            let code: String
            let id: String
        }
        let id: String
        let code: String
        let timeSeries: [Series]
    }

    private static let widgetPacer = IwlsPacer(interval: 0.5)
    let gauge: ChsObservationGauge
    var session: URLSession = .widgetTideObservations
    var pacer: IwlsPacer = ChsObservationSource.widgetPacer

    func ask(_ ask: LiveAsk) async -> LiveAnswer {
        var lookup = URLComponents(string: IwlsClient.base + "/stations")!
        lookup.queryItems = [URLQueryItem(name: "code", value: gauge.stationCode)]
        guard let lookupURL = lookup.url else { return .failed }
        do {
            let catalog = try await get(lookupURL)
            let stations = try JSONDecoder().decode([Station].self, from: catalog)
                .filter { $0.code == gauge.stationCode && $0.timeSeries.contains { $0.code == "wlo" } }
            // Older fits could use a nearby predictor. Its datum may differ from this gauge's.
            guard stations.count == 1, let station = stations.first, station.id == gauge.fittedStationID,
                  let series = station.timeSeries.first(where: { $0.code == "wlo" }) else { return .none }

            var url = URLComponents(string: IwlsClient.base + "/stations")!
            url.path += "/\(station.id)/data"
            url.queryItems = [
                URLQueryItem(name: "time-series-code", value: series.code),
                URLQueryItem(name: "from", value: ask.from.formatted(.iso8601)),
                URLQueryItem(name: "to", value: ask.to.formatted(.iso8601)),
            ]
            guard let endpoint = url.url else { return .failed }
            return Self.parse(try await get(endpoint), seriesID: series.id, ask: ask)
        } catch let failure as HTTPFailure {
            if failure.status == 404 { return .none }
            return retry(.success(failure.status), after: failure.retryAfter)
        } catch {
            return retry(.failure(error))
        }
    }

    private struct HTTPFailure: Error {
        let status: Int
        let retryAfter: TimeInterval?
    }

    // IWLS decides which failures are transient. The store counts attempts across refreshes.
    private func retry(_ outcome: Result<Int, Error>, after delay: TimeInterval? = nil) -> LiveAnswer {
        guard let wait = IwlsFetch.retryDelay(after: outcome, attempt: 1, retryAfter: delay) else { return .failed }
        return .retry(after: max(wait, LivePlan.retry))
    }

    private func get(_ url: URL) async throws -> Data {
        try await pacer.wait()
        let (body, response) = try await session.data(from: url)
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200 else {
            throw HTTPFailure(status: http?.statusCode ?? 0,
                              retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        }
        guard !body.isEmpty else { throw URLError(.zeroByteResource) }
        return body
    }

    private static func parse(_ body: Data, seriesID: String, ask: LiveAsk) -> LiveAnswer {
        guard let rows = (try? JSONSerialization.jsonObject(with: body)) as? [Any] else { return .failed }
        let readings: [LiveReading] = rows.compactMap { row in
            // IWLS quality flags 1 and 2 are good and unevaluated. Flag 3 is suspect.
            guard let row = row as? [String: Any], row["timeSeriesId"] as? String == seriesID,
                  let flag = row["qcFlagCode"] as? String, flag == "1" || flag == "2",
                  let value = row["value"] as? Double, value.isFinite,
                  let stamp = row["eventDate"] as? String, let time = readingTime(stamp),
                  (ask.from...ask.to).contains(time) else { return nil }
            return LiveReading(time: time, level: value)
        }
        return .readings(readings.sorted { $0.time < $1.time }, attribution: ["Canadian Hydrographic Service"])
    }
}

struct WidgetLiveTide {
    let readings: [LiveReading]
    let expiresAt: Date
    let showsMeasuredLevels: Bool

    static func gauge(for record: WidgetRecord?, premium: Bool) -> LiveGauge? {
        guard case .tide(let tide, _)? = record else { return nil }
        return liveGauge(for: tide, premium: premium, preview: false)
    }

    static func fetch(_ gauge: LiveGauge, at now: Date, source: (any LiveSource)? = nil) async -> Self? {
        let ask = LiveAsk(from: now - 2 * 3600, to: now)
        guard case .readings(let readings, let attribution) = await (source ?? gauge.widgetSource).ask(ask),
              !attribution.isEmpty else { return nil }
        let throughNow = readings.filter { $0.time <= now }
        guard let newest = throughNow.last else { return nil }
        let expiresAt = newest.time + stillwellReach
        guard now < expiresAt else { return nil }
        return Self(readings: throughNow, expiresAt: expiresAt, showsMeasuredLevels: gauge.isCHS)
    }

    func levels(at date: Date, predicted: (Date) -> Double?) -> LiveLevels? {
        guard date < expiresAt else { return nil }
        return LiveLevels(readings: readings, predicted: predicted, now: date, reach: stillwellReach)
    }
}

extension WidgetCard {
    static func build(_ record: WidgetRecord, now: Date, stationNamePrefix: String? = nil,
                      live: WidgetLiveTide?) -> WidgetCard {
        var card = build(record, now: now, stationNamePrefix: stationNamePrefix)
        guard let live, now < live.expiresAt, case .tide(_, let station) = record,
              var graph = card.graph else { return card }
        if live.showsMeasuredLevels, let latest = live.readings.last {
            card.liveHeight = latest.level
            return card
        }
        let predicted: (Date) -> Double? = { time in
            station.heights(from: time, to: time + 1, step: 1).first?.height
        }
        guard let levels = live.levels(at: now, predicted: predicted),
              let height = levels.level(at: now, predicted: predicted),
              let stretch = levels.stretches.last else { return card }
        graph.liveRun = levels.times(in: stretch, samples: graph.points.map(\.time)).compactMap { time in
            levels.level(at: time, predicted: predicted).map { .init(time: time, value: $0) }
        }
        card.graph = graph
        card.liveHeight = height
        return card
    }
}

// MARK: - On the detail

/// What the detail's reading task is keyed on: a new gauge, or the app coming back, starts it again.
struct LiveVisit: Equatable {
    let gauge: LiveGauge?
    let active: Bool
}

struct LiveLegend: View {
    var measurement: String? = nil

    var body: some View {
        HStack(spacing: 16) {
            let label = String(localized: "Live readings", comment: "The live gauge line in the chart legend and the heading for gauge credits in Settings.")
            if let measurement {
                HStack(spacing: 6) {
                    Text(label)
                    Text(measurement).monospacedDigit().fontWeight(.semibold)
                }
            } else {
                item(label, color: SN.paper)
            }
            item(String(localized: "Predictions", comment: "Legend under a tide station's chart: the predicted tide line."),
                 color: SN.graphLine)
        }
        .font(.caption)
        .foregroundStyle(SN.foam.opacity(0.7))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("detail-live-legend")
    }

    private func item(_ label: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(label)
        }
    }
}

// MARK: - Carrying the plan out

/// One tide station's live readings. `step` makes one request and says how long to wait before the next.
@MainActor @Observable final class LiveReadingsStore {
    /// The pause between one answer and the next request.
    nonisolated static let spacing: TimeInterval = 2
    /// How long one request may take.
    nonisolated static let timeout: TimeInterval = 20

    private let source: any LiveSource
    private let overlap: TimeInterval
    private let recentOnly: Bool
    private(set) var fetching = false
    /// Oldest first, one per instant, none older than `LivePlan.maxHours`.
    private(set) var readings: [LiveReading] = []
    /// Every credit line the answers in hand carried, each once, in the order they came.
    private(set) var attribution: [String] = []
    /// Bumped with every change to `readings`, so a drawing keyed on it redraws only then.
    private(set) var revision = 0
    /// Bumped when a request comes back, answered or not: the detail's clock moves on with it either way.
    private(set) var asked = 0
    private var ended = false
    private var have: LiveHave?
    private var nextRecentAsk: Date?
    private var failures = 0

    init(source: any LiveSource, overlap: TimeInterval = 0, recentOnly: Bool = false) {
        self.source = source
        self.overlap = overlap
        self.recentOnly = recentOnly
    }

    func freshHeight(at now: Date) -> Double? {
        freshReading(at: now)?.level
    }

    func freshReading(at now: Date) -> LiveReading? {
        readings.last { (0..<stillwellReach).contains(now.timeIntervalSince($0.time)) }
    }

    /// One request, if one is due. Returns the wait before the next step, or nil once there is nothing more to ask this visit.
    func step(now fixedTime: Date? = nil) async -> TimeInterval? {
        let now = fixedTime ?? appNow()
        guard !ended else { return nil }
        guard !fetching else { return Self.spacing }
        let next = recentOnly ? nextRecentAsk : have?.fetchedAt.addingTimeInterval(LivePlan.refresh)
        let due = next?.timeIntervalSince(now) ?? 0
        let ask = recentOnly
            ? (due <= 0 ? LiveAsk(from: now.addingTimeInterval(-2 * 3600), to: now) : nil)
            : nextLiveAsk(now: now, have: have, overlap: overlap)
        guard let ask else { return due > 0 ? max(due, Self.spacing) : LivePlan.refresh }
        fetching = true
        defer { fetching = false }
        let got = await source.ask(ask)
        // A request cut short by leaving says nothing about the gauge; the next visit asks afresh.
        guard !Task.isCancelled else { return nil }
        let answered = fixedTime ?? appNow()
        if recentOnly { nextRecentAsk = answered + LivePlan.refresh }
        asked += 1
        switch got {
        case .none:
            failures = 0
            ended = !recentOnly
            readings = []
            attribution = []
            revision += 1
            return recentOnly ? LivePlan.refresh : nil
        case .retry(let delay):
            failures += 1
            guard failures <= LivePlan.retries else { return LivePlan.refresh }
            nextRecentAsk = answered + delay
            return delay
        case .failed:
            // Only Stillwell detail backfills unanswered hours. CHS signals transient errors with a delay.
            failures += 1
            return !recentOnly && failures <= LivePlan.retries ? LivePlan.retry : LivePlan.refresh
        case .readings(let got, let lines):
            failures = 0
            let newest = ask.to == now
            have = LiveHave(from: min(have?.from ?? ask.from, ask.from),
                            to: newest || have == nil ? ask.to : have!.to,
                            fetchedAt: newest || have == nil ? now : have!.fetchedAt)
            // The answer stands for its whole span, so a reading the source no longer returns there is let go.
            let oldest = recentOnly ? ask.from : now.addingTimeInterval(-LivePlan.maxHours * 3600)
            let outside = readings.filter { $0.time >= oldest && ($0.time < ask.from || $0.time > ask.to) }
            var byTime: [Date: LiveReading] = [:]
            for r in outside + got where r.time >= oldest { byTime[r.time] = r }
            readings = byTime.values.sorted { $0.time < $1.time }
            for line in lines where !attribution.contains(line) { attribution.append(line) }
            revision += 1
            return recentOnly ? LivePlan.refresh : Self.spacing
        }
    }

    /// Steps until the visit has nothing more to ask or the calling task is cancelled: the detail runs it
    /// in a task tied to being on screen with the app active, so leaving either stops the requests.
    func run() async {
        while !Task.isCancelled, let wait = await step() {
            guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
        }
    }
}
