// Slackwater — GPL v3. Widget bundle + shared timeline provider. Entries are
// precomputed half-hourly for 24h, with a shorter reload for live tides.
import SwiftUI
import WidgetKit

struct StationProvider: AppIntentTimelineProvider {
    /// The lock-screen families, which render from `snapshot`. Everything else
    /// this bundle ships is a home-screen family and renders from `card`
    /// (HomeWidgets.swift). Must match the `supportedFamilies` of the three
    /// widgets in AccessoryWidgets.swift — `WidgetFamilyCoverageTests` checks it.
    private static let accessoryFamilies: Set<WidgetFamily> =
        [.accessoryInline, .accessoryCircular, .accessoryRectangular]

    /// Whether this family draws a station now: a locked accessory does not.
    private static func drawsStation(_ family: WidgetFamily) -> Bool {
        !accessoryFamilies.contains(family) || AppGroup.defaults.bool(forKey: AppGroup.premiumKey)
            || freeDayRunning(storedFreeDay(AppGroup.defaults), at: .now)
    }

    /// Build only what this family draws. A locked accessory needs no station
    /// record, and inline needs no graph. Circular and rectangular build
    /// event labels and readings alongside a full card-span graph.
    private func entryBuilder(_ intent: StationConfigIntent, for family: WidgetFamily,
                              at now: Date, fetchLive: Bool = false) async
        -> (entry: (Date) -> SlackwaterEntry, liveExpiry: Date?, liveReload: TimeInterval?) {
        let purchased = AppGroup.defaults.bool(forKey: AppGroup.premiumKey)
        let freeDay = storedFreeDay(AppGroup.defaults)
        let accessory = Self.accessoryFamilies.contains(family)
        let (id, prefix) = WidgetStationLoader.configured(intent.station?.id)
        let source: (Date) -> WidgetRecord? = Self.drawsStation(family)
            ? WidgetStationLoader.recordSource(id: id) : { _ in nil }
        let showsBodies = family == .systemMedium && showsSkyBodies()
        var gauge: WidgetLiveTide.Gauge?
        #if PREMIUM_ENABLED
        if fetchLive, !accessory, !CommandLine.arguments.contains("-networkKillSwitch"),
           premiumActive(purchased: purchased, freeDay: freeDay, at: now) {
            gauge = WidgetLiveTide.gauge(for: source(now), premium: true)
        }
        #endif
        let live: WidgetLiveTide?
        if let gauge {
            live = await WidgetLiveTide.fetch(gauge, at: now)
        } else {
            live = nil
        }
        let entry: (Date) -> SlackwaterEntry = { date in
            let premium = premiumActive(purchased: purchased, freeDay: freeDay, at: date)
            // An entry past the free day's end is the locked view: no station data.
            let record = accessory && !premium ? nil : source(date)
            let snapshot = accessory
                ? record.map { WidgetSnapshot.build(WidgetStationLoader.station(from: $0), now: date, stationNamePrefix: prefix) }
                : nil
            let card = accessory ? nil : record.map {
                WidgetCard.build($0, now: date, stationNamePrefix: prefix, live: premium ? live : nil)
            }
            let graph = accessory && family != .accessoryInline
                ? record.map { $0.accessoryGraph(at: date) } : nil
            let sky = accessory ? nil : record.flatMap { HomeWidgetSky.build($0, at: date, showsBodies: showsBodies) }
            return SlackwaterEntry(date: date, snapshot: snapshot, card: card,
                                   premium: premium, stationID: id, accessoryGraph: graph, sky: sky)
        }
        return (entry, live?.expiresAt, gauge.map { _ in live == nil ? Self.quietGaugeReload : Self.liveReload })
    }
    func placeholder(in context: Context) -> SlackwaterEntry {
        SlackwaterEntry(date: .now, snapshot: nil, card: nil,
                        premium: premiumActive(purchased: AppGroup.defaults.bool(forKey: AppGroup.premiumKey),
                                               freeDay: storedFreeDay(AppGroup.defaults), at: .now),
                        stationID: nil, isPlaceholder: true)
    }
    func snapshot(for intent: StationConfigIntent, in context: Context) async -> SlackwaterEntry {
        let now = Date()
        let built = await entryBuilder(intent, for: context.family, at: now)
        return built.entry(now)
    }
    func timeline(for intent: StationConfigIntent, in context: Context) async -> Timeline<SlackwaterEntry> {
        let follows = WidgetStationLoader.followsLocation(intent.station?.id)
            && Self.drawsStation(context.family) && WidgetLocation.authorized
        // A fix of the widget's own re-ranks the nearest stations before the
        // entries resolve them. Without one, the last cached pick stands, and
        // a nearest station with nothing to show here (a CHS model not yet
        // downloaded) does not replace it. Other following widgets catch up.
        if follows, let fix = await WidgetLocation.fix(), let items = await WidgetCatalog.shared.items(),
           cacheNearestWidgetStations(
               lat: fix.coordinate.latitude, lon: fix.coordinate.longitude, fixedAt: fix.timestamp,
               items: items, accepts: { WidgetStationLoader.loadRecord(id: $0) != nil }) {
            WidgetCenter.shared.reloadAllTimelines()
        }
        let now = Date()
        let built = await entryBuilder(intent, for: context.family, at: now, fetchLive: true)
        var dates = widgetEntryDates(now: now, freeDayEnd: storedFreeDay(AppGroup.defaults)?.end)
        if let expiry = built.liveExpiry, !dates.contains(expiry) {
            dates.append(expiry)
            dates.sort()
        }
        let policy: TimelineReloadPolicy
        if let interval = built.liveReload {
            policy = .after(now.addingTimeInterval(interval))
        } else {
            policy = follows ? .after(now.addingTimeInterval(Self.followReload)) : .atEnd
        }
        return Timeline(entries: dates.map(built.entry), policy: policy)
    }

    /// How soon a following widget asks for its next timeline. Within
    /// WidgetKit's daily reload budget, and only reloads that land while the
    /// widget was recently on screen get a fix.
    static let followReload: TimeInterval = 3_600
    static let liveReload: TimeInterval = 1_800
    static let quietGaugeReload: TimeInterval = 3_600
}

@main
struct SlackwaterWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NextEventWidget()
        DayCurveWidget()
        AlertLiveActivity()
        #if PREMIUM_ENABLED
        SlackInlineWidget()
        SlackCircularWidget()
        SlackRectangularWidget()
        #endif
    }
}
