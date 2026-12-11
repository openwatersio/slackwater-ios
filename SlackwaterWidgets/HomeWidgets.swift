// Slackwater — GPL v3. Free home-screen widgets: next event (small) and
// today's curve (medium). The 3-second test: station, curve, next slack —
// answered before the app opens.
import Almanac
import SwiftUI
import WidgetKit

struct NextEventWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "NextEvent", intent: StationConfigIntent.self,
                               provider: StationProvider()) { entry in
            NextEventView(entry: entry)
                .containerBackground(for: .widget) {
                    HomeWidgetBackdrop(sky: entry.sky)
                }
        }
        .configurationDisplayName("Next Event")
        .description("Now, which way it's going, and the next turn.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

/// The small widget IS the card's reading (current-charts §15.5): the same
/// shell the medium widget draws, one row shorter. No chrome — the widget's
/// container clips.
struct NextEventView: View {
    let entry: SlackwaterEntry
    var body: some View {
        ZStack(alignment: .topLeading) {
            if entry.isPlaceholder {
                Image(systemName: "water.waves").font(.title).unredacted()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let card = entry.card {
                VStack(spacing: 0) {
                    NextEventContentView(card: card, mark: card.locationMark ? .location : nil)
                    GaugeCredit(card: card)
                }
            } else {
                // Content margins are off, so the empty state pads itself.
                Text("Open Slackwater to download this station")
                    .font(.caption).foregroundStyle(SN.foam.opacity(0.85)).padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.isPlaceholder ? nil : deepLink(entry))
    }
}

struct DayCurveWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "DayCurve", intent: StationConfigIntent.self,
                               provider: StationProvider()) { entry in
            DayCurveView(entry: entry)
                .containerBackground(for: .widget) {
                    HomeWidgetBackdrop(sky: entry.sky)
                }
        }
        .configurationDisplayName("Today's Curve")
        .description("Today's tide or current curve, with the next event.")
        .supportedFamilies([.systemMedium])
        // The card IS the widget: no system inset between the container and the card's own 20/16pt padding.
        .contentMarginsDisabled()
    }
}

struct DayCurveView: View {
    let entry: SlackwaterEntry
    var body: some View {
        ZStack(alignment: .topLeading) {
            if entry.isPlaceholder {
                Image(systemName: "water.waves").font(.title).unredacted()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let card = entry.card {
                VStack(spacing: 0) {
                    DayCurveContentView(card: card, sky: entry.sky)
                    GaugeCredit(card: card)
                }
            } else {
                Text("Open Slackwater to download this station")
                    .font(.caption).foregroundStyle(SN.foam.opacity(0.85)).padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.isPlaceholder ? nil : deepLink(entry))
    }
}

private struct GaugeCredit: View {
    let card: WidgetCard

    var body: some View {
        if !card.liveAttribution.isEmpty {
            let time = card.liveObservationTime.map { cardTime($0, card.graph?.tz ?? .current) }
            Text((card.liveAttribution + [time].compactMap { $0 }).joined(separator: " · "))
                .font(.system(size: 8).monospacedDigit())
                .foregroundStyle(SN.foam.opacity(0.85))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.bottom, 3)
        }
    }
}

private struct HomeWidgetBackdrop: View {
    let sky: HomeWidgetSky?

    var body: some View {
        ZStack {
            SN.canvas
            if let altitude = sky?.sunAltitude {
                skyPaint(sunAltitude: altitude).gradient()
                    .opacity(skyOpacity(sunAltitude: altitude))
                // The curve, its labels and the countdown sit in the brightest band.
                LinearGradient(colors: [.clear, SN.canvas.opacity(0.80)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

extension HomeWidgetSky {
    static func build(_ record: WidgetRecord, at date: Date, showsBodies: Bool) -> Self? {
        let coordinates: (latitude: Double, longitude: Double)
        switch record {
        case .tide(let place, _): coordinates = (place.latitude, place.longitude)
        case .current(let place, _): coordinates = (place.latitude, place.longitude)
        case .derived(let place): coordinates = (place.gate.latitude, place.gate.longitude)
        }
        guard let observer = try? Observer(latitudeDeg: coordinates.latitude, longitudeDeg: coordinates.longitude),
              let sun = try? sunAltAz(date, observer: observer) else { return nil }
        var sky = Self(sunAltitude: sun.altDeg)
        guard showsBodies else { return sky }
        sky.showsSun = sun.altDeg >= 0
        if let moon = try? moonAltAz(date, observer: observer), moon.altDeg >= 0,
           let illumination = try? moonIllumination(date) {
            sky.moon = Moon(fraction: illumination.fraction, waxing: illumination.waxing)
        }
        return sky
    }
}
