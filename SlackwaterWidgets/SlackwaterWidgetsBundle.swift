// Slackwater — GPL v3. Widget bundle + shared timeline provider. Entries are
// precomputed half-hourly for 24h — predictions are deterministic, so the
// timeline never needs network, background refresh, or luck.
import SwiftUI
import WidgetKit

struct StationProvider: AppIntentTimelineProvider {
    /// The lock-screen families, which render from `snapshot`. Everything else
    /// this bundle ships is a home-screen family and renders from `card`
    /// (HomeWidgets.swift). Must match the `supportedFamilies` of the three
    /// widgets in AccessoryWidgets.swift — `WidgetFamilyCoverageTests` checks it.
    private static let accessoryFamilies: Set<WidgetFamily> =
        [.accessoryInline, .accessoryCircular, .accessoryRectangular]

    /// Build only what this family draws. A locked accessory needs no station
    /// record, and inline needs no graph. Circular and rectangular build
    /// event labels and readings alongside a full card-span graph.
    private func entryBuilder(_ intent: StationConfigIntent,
                              for family: WidgetFamily) -> (Date) -> SlackwaterEntry {
        let purchased = AppGroup.defaults.bool(forKey: AppGroup.premiumKey)
        let freeDay = storedFreeDay(AppGroup.defaults)
        let accessory = Self.accessoryFamilies.contains(family)
        let (id, prefix) = WidgetStationLoader.configured(intent.station?.id)
        let source: (Date) -> WidgetRecord? = accessory && !purchased && !freeDayRunning(freeDay, at: .now)
            ? { _ in nil } : WidgetStationLoader.recordSource(id: id)
        let showsBodies = family == .systemMedium && showsSkyBodies()
        return { date in
            let premium = premiumActive(purchased: purchased, freeDay: freeDay, at: date)
            // An entry past the free day's end is the locked view: no station data.
            let record = accessory && !premium ? nil : source(date)
            let snapshot = accessory
                ? record.map { WidgetSnapshot.build(WidgetStationLoader.station(from: $0), now: date, stationNamePrefix: prefix) }
                : nil
            let card = accessory ? nil : record.map { WidgetCard.build($0, now: date, stationNamePrefix: prefix) }
            let graph = accessory && family != .accessoryInline
                ? record.map { $0.accessoryGraph(at: date) } : nil
            let sky = accessory ? nil : record.flatMap { HomeWidgetSky.build($0, at: date, showsBodies: showsBodies) }
            return SlackwaterEntry(date: date, snapshot: snapshot, card: card,
                                   premium: premium, stationID: id, accessoryGraph: graph, sky: sky)
        }
    }
    func placeholder(in context: Context) -> SlackwaterEntry {
        SlackwaterEntry(date: .now, snapshot: nil, card: nil,
                        premium: premiumActive(purchased: AppGroup.defaults.bool(forKey: AppGroup.premiumKey),
                                               freeDay: storedFreeDay(AppGroup.defaults), at: .now),
                        stationID: nil, isPlaceholder: true)
    }
    func snapshot(for intent: StationConfigIntent, in context: Context) async -> SlackwaterEntry {
        entryBuilder(intent, for: context.family)(.now)
    }
    func timeline(for intent: StationConfigIntent, in context: Context) async -> Timeline<SlackwaterEntry> {
        let follows = WidgetStationLoader.followsLocation(intent.station?.id)
        // A fix of the widget's own re-ranks the nearest stations before the
        // entries resolve them. Without one, the app's last cached pick stands.
        if follows, let fix = await WidgetLocation.fix() {
            _ = cacheNearestWidgetStations(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude)
        }
        let now = Date()
        let entry = entryBuilder(intent, for: context.family)
        let entries = widgetEntryDates(now: now, freeDayEnd: storedFreeDay(AppGroup.defaults)?.end).map(entry)
        // Predictions last the whole timeline, but a widget that follows the
        // nearest station asks back sooner, so a move shows on a later reload.
        return Timeline(entries: entries,
                        policy: follows ? .after(now.addingTimeInterval(Self.followReload)) : .atEnd)
    }

    /// How soon a following widget asks for its next timeline. Within
    /// WidgetKit's daily reload budget, and only reloads that land while the
    /// widget was recently on screen get a fix.
    static let followReload: TimeInterval = 3_600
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
