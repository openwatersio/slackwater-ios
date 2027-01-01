import Almanac
import SwiftUI

struct SunDayFacts: Sendable {
    let interval: DateInterval
    let times: [SunMoment: Date]

    init(at: Date, tz: TimeZone, latitude: Double, longitude: Double) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        guard let interval = calendar.dateInterval(of: .day, for: at) else {
            throw AlmanacError.invalidArgument("Invalid calendar day")
        }
        let observer = try Observer(latitudeDeg: latitude, longitudeDeg: longitude)
        self.interval = interval
        var times: [SunMoment: Date] = [:]
        let events = try sunEvents(from: interval.start, to: interval.end, observer: observer)
        let edges = try sunWindowEdges(.goldenHour, from: interval.start, to: interval.end, observer: observer)
            + sunWindowEdges(.blueHour, from: interval.start, to: interval.end, observer: observer)
        for (time, moment) in events.map({ ($0.time, SunMoment($0.kind)) }) + edges where times[moment] == nil {
            times[moment] = time
        }
        self.times = times
    }

    func time(_ moment: SunMoment) -> Date? { times[moment] }

    /// Almanac's nine events always, a missing one reading "—"; a golden- or blue-hour
    /// edge only on a day it happens.
    var ordered: [SunMoment] {
        let nine = Set(SunEventKind.allCases.map(SunMoment.init))
        return SunMoment.allCases.filter { nine.contains($0) || times[$0] != nil }
            .sorted { (time($0) ?? interval.end) < (time($1) ?? interval.end) }
    }

    enum Row: Hashable {
        case event(SunMoment)
        case now
    }

    // Compare the minutes shown by chartTime, including both ten-minute boundaries.
    private func minute(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSince1970 / 60))
    }

    func rows(at now: Date) -> [Row] {
        let moments = ordered
        var rows = moments.map(Row.event)
        guard interval.start <= now, now < interval.end else { return rows }
        let next = moments.firstIndex { moment in
            guard let date = time(moment) else { return true }
            return minute(date) > minute(now)
        }
        rows.insert(.now, at: next ?? rows.endIndex)
        return rows
    }

    func isNear(_ moment: SunMoment, now: Date) -> Bool {
        guard interval.start <= now, now < interval.end, let date = time(moment) else { return false }
        return abs(minute(date) - minute(now)) <= 10
    }

    var daylight: TimeInterval? {
        guard let rise = time(.rise), let set = time(.set) else { return nil }
        let duration = set.timeIntervalSince(rise)
        return duration >= 0 ? duration : interval.duration + duration
    }
}

struct SunDetailSheet: View {
    let at: Date
    let latitude: Double
    let longitude: Double
    let tz: TimeZone
    /// Moves the timeline to a row's time; the sheet closes after.
    let onJump: (Date) -> Void
    var days: [TimelineDay] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth = 24
    @ScaledMetric(relativeTo: .subheadline) private var popoverWidth = 280
    @State private var facts: SunDayFacts?
    @State private var orbit: SunOrbitFacts?
    @State private var failed = false
    /// The row whose ⓘ popover is open.
    @State private var explaining: SunMoment?

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { _ in
                content(now: appNow())
            }
        }
    }

    private func content(now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(monthDayYear(at, tz))
                    .font(.headline)
                if let facts, facts.interval.start == dayLocal(at, tz) {
                    let navigation = SunSummaryState(days: days, at: at, tz: tz)
                    if navigation.previous != nil || navigation.next != nil {
                        let layout = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                        layout {
                            if let previous = navigation.previous { eventLink(previous, previous: true, now: now) }
                            if let next = navigation.next { eventLink(next, previous: false, now: now) }
                        }
                    }
                    if let orbit {
                        SunDistanceView(facts: orbit, tz: tz) { time in
                            onJump(time)
                            dismiss()
                        }
                    }
                    table(facts, now: now)
                } else if failed {
                    Text("Sun times unavailable.")
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(20)
        }
        .background(CanvasBackground())
        .navigationTitle("Sun activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        .task(id: dayLocal(at, tz)) {
            facts = nil
            orbit = nil
            failed = false
            let result = await Task.detached {
                (try? SunDayFacts(at: at, tz: tz, latitude: latitude, longitude: longitude),
                 try? SunOrbitFacts(at: at))
            }.value
            guard !Task.isCancelled else { return }
            facts = result.0
            orbit = result.1
            failed = result.0 == nil
        }
    }


    private func table(_ facts: SunDayFacts, now: Date) -> some View {
        VStack(spacing: 18) {
            ForEach(facts.rows(at: now), id: \.self) { row in
                switch row {
                case .event(let moment):
                    let near = facts.isNear(moment, now: now)
                    eventRow(moment, facts.time(moment))
                        .bold(near)
                        .accessibilityCustomContent(AccessibilityCustomContentKey("Now"), near ? Text(chartTime(now, tz)) : nil, importance: .high)
                case .now:
                    HStack(spacing: 8) {
                        Rectangle().frame(height: 1).accessibilityHidden(true)
                        Text(chartTime(now, tz)).layoutPriority(1)
                        Rectangle().frame(width: 18, height: 1).accessibilityHidden(true)
                    }
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(SN.sunNow)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Now")
                    .accessibilityValue(Text(chartTime(now, tz)))
                    .accessibilityIdentifier("sun-now")
                }
            }
            Divider()
            LabeledContent("Daylight", value: facts.daylight.map {
                Duration.seconds($0.rounded()).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
            } ?? "—")
            .fontWeight(.semibold)
            .accessibilityIdentifier("sun-daylight")
        }
        .font(.subheadline.monospacedDigit())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 18))
    }

    private func eventRow(_ moment: SunMoment, _ time: Date?) -> some View {
        let label: LocalizedStringKey
        let symbol: String
        let color: Color
        switch moment {
        case .astroDawn: (label, symbol, color) = ("Astronomical dawn", "sparkles", SN.sunrise)
        case .nauticalDawn: (label, symbol, color) = ("Nautical dawn", "moon.stars", SN.sunrise)
        case .morningBlueStart: (label, symbol, color) = ("Blue hour begins", "moon.haze", SN.graphLine)
        case .civilDawn: (label, symbol, color) = ("Civil dawn", "sun.horizon", SN.sunrise)
        case .morningBlueEnd: (label, symbol, color) = ("Blue hour ends", "moon.haze", SN.graphLine)
        case .rise: (label, symbol, color) = ("Sunrise", "sunrise", SN.sunrise)
        case .morningGoldenEnd: (label, symbol, color) = ("Golden hour ends", "sun.haze", SN.sun)
        case .transit: (label, symbol, color) = ("Solar noon", "sun.max", SN.sun)
        case .eveningGoldenStart: (label, symbol, color) = ("Golden hour begins", "sun.haze", SN.sun)
        case .set: (label, symbol, color) = ("Sunset", "sunset", SN.sunrise)
        case .eveningBlueStart: (label, symbol, color) = ("Blue hour begins", "moon.haze", SN.graphLine)
        case .civilDusk: (label, symbol, color) = ("Civil dusk", "sun.horizon", SN.sunrise)
        case .eveningBlueEnd: (label, symbol, color) = ("Blue hour ends", "moon.haze", SN.graphLine)
        case .nauticalDusk: (label, symbol, color) = ("Nautical dusk", "moon.stars", SN.sunrise)
        case .astroDusk: (label, symbol, color) = ("Astronomical dusk", "sparkles", SN.sunrise)
        }
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(color)
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
                Text(label).fixedSize(horizontal: false, vertical: true)
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            HStack(spacing: 8) {
                infoButton(moment, label)
                Text(time.map { chartTime($0, tz) } ?? "—").foregroundStyle(color).fixedSize()
                if time != nil {
                    Image(systemName: "chevron.right").font(.caption2)
                        .foregroundStyle(SN.foam.opacity(0.5))
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let time else { return }
            onJump(time)
            dismiss()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(time != nil ? .isButton : [])
        .accessibilityIdentifier("sun-event-\(moment.rawValue)")
    }

    /// Says what the moment means: a popover on the phone, a sheet on the watch, which
    /// has no popovers. Its own tap target, so a tap here never jumps the timeline.
    private func infoButton(_ moment: SunMoment, _ label: LocalizedStringKey) -> some View {
        let shown = Binding(get: { explaining == moment }, set: { if !$0 { explaining = nil } })
        let card = VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.headline)
            Text(explanation(moment)).font(.subheadline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sun-explanation")
        let button = Button { explaining = moment } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(SN.foam.opacity(0.5))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -6)
        .accessibilityLabel("Explain")
        .accessibilityIdentifier("sun-info-\(moment.rawValue)")
        #if os(iOS)
        return button.popover(isPresented: shown) {
            card
                .frame(width: popoverWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
                .presentationCompactAdaptation(.popover)
        }
        #else
        return button.sheet(isPresented: shown) { ScrollView { card } }
        #endif
    }

    private func explanation(_ moment: SunMoment) -> LocalizedStringKey {
        switch moment {
        case .astroDawn: "The Sun is 18° below the horizon and the first faint light reaches the sky. To the eye it still looks like night."
        case .nauticalDawn: "The Sun is 12° below the horizon. The horizon at sea becomes visible, so navigators can take star sights."
        case .civilDawn: "The Sun is 6° below the horizon. There is enough light to see clearly outside without lights."
        case .morningBlueStart, .morningBlueEnd, .eveningBlueStart, .eveningBlueEnd:
            "Blue hour is while the Sun is between 4° and 8° below the horizon, and the sky turns a deep, even blue."
        case .rise: "The top edge of the Sun appears above the horizon. The time allows for the atmosphere bending sunlight over the horizon."
        case .morningGoldenEnd, .eveningGoldenStart:
            "Golden hour is while the Sun is less than 6° above the horizon, giving low, warm, soft light."
        case .transit: "The Sun reaches its highest point of the day. Time zones and daylight saving time mean it is rarely noon on the clock."
        case .set: "The top edge of the Sun drops below the horizon. Like sunrise, the time allows for the atmosphere bending the light."
        case .civilDusk: "The Sun sinks 6° below the horizon. After this, you need lights to see clearly outside and the brightest stars appear."
        case .nauticalDusk: "The Sun sinks 12° below the horizon. The horizon at sea fades from view, ending the evening window for star sights."
        case .astroDusk: "The Sun sinks 18° below the horizon and the last trace of twilight leaves the sky. Full night begins."
        }
    }

    private func eventLink(_ event: SunSummaryState.Event, previous: Bool, now: Date) -> some View {
        let direction: LocalizedStringKey = previous ? "Previous event" : "Next event"
        let name: LocalizedStringKey = event.isRise ? "Sunrise" : "Sunset"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if previous { Image(systemName: "arrow.left") }
                Text(direction)
                if !previous { Image(systemName: "arrow.right") }
            }
            .font(.caption)
            .foregroundStyle(SN.foam.opacity(0.65))
            Label(name, systemImage: event.isRise ? "sunrise" : "sunset")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SN.sunrise)
            VStack(alignment: .leading, spacing: 2) {
                Text(relativeDayLabel(dayLocal(event.time, tz), tz, today: dayLocal(now, tz)))
                Text(chartTime(event.time, tz))
            }
            .font(.caption.monospacedDigit())
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
        .onTapGesture {
            onJump(event.time)
            dismiss()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(chartTime(event.time, tz))
        .accessibilityIdentifier(previous ? "sun-previous-event" : "sun-next-event")
    }
}
