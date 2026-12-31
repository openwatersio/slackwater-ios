// Slackwater — GPL v3. Opt-in Deception Pass comparison for iOS and private TestFlight builds.
#if STILLWELL_COMPARISON
import SwiftUI
import CryptoKit
import SlackwaterKit

struct ComparisonPeriod: Equatable {
    static let depth = String(localized: "Nominal depth 5.36 m")
    static let warning = String(localized: "Experimental · Not for navigation")
    static let axis = String(localized: "The graph and rankings use along-channel speed. The schedule shows full speed at those turns.")
    static let source = "NOAA CO-OPS · PUG1701 · " + String(localized: "Bin 33")
    let first: Date
    let last: Date

    static let reviewed = ComparisonPeriod(first: Date(timeIntervalSince1970: 1493227440),
                                            last: Date(timeIntervalSince1970: 1495907580))

    func label(at instant: Date) -> String {
        if first...last ~= instant { return String(localized: "Within observation period · Unvalidated") }
        return instant < first ? String(localized: "Before observation period")
                               : String(localized: "After observation period")
    }
}


enum ComparisonArchive {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// Events mark along-channel extrema. Sample the full vector at those times
// once per schedule, so scrolling doesn't run a week of harmonic evaluations.
final class ComparisonSchedule {
    private var cached: (revision: UInt64, id: String, unit: String, rows: [ScheduleEntry])?

    func entries(_ timeline: TimelineData, record: CurrentStationRecord, unit: String) -> [ScheduleEntry] {
        if let cached, cached.revision == timeline.revision, cached.id == record.id,
           cached.unit == unit { return cached.rows }
        let engine = try? record.checkedHarmonicStation()
        let rows = scheduleEntries(timeline, floodDeg: record.floodDirection,
                                   ebbDeg: record.ebbDirection, speedUnit: unit).compactMap { row -> ScheduleEntry? in
            if row.pill == .slack {
                return timeline.currentEvents.contains { $0.time == row.time && $0.verifiedZero } ? row : nil
            }
            guard let point = engine?.speeds(from: row.time, to: row.time.addingTimeInterval(1), step: 1).first,
                  point.magnitude.isFinite, point.magnitude >= 0 else { return nil }
            let value = formatSpeed(point.magnitude, unit: unit) + " " + speedUnitLabel(unit)
            let bearing = ComparisonReading.showsSet(at: point.magnitude) ? point.direction : nil
            return ScheduleEntry(time: row.time, pill: row.pill, value: value, arrowDeg: bearing)
        }
        cached = (timeline.revision, record.id, unit, rows)
        return rows
    }
}

// This compares predictions. No live measurement or accuracy estimate is implied.
struct ComparisonReading {
    // Use the unrounded vector speed for the lead, schedule and comparison sheet.
    static func showsSet(at knots: Double) -> Bool { knots.isFinite && knots > 0.5 }

    let knots: Double
    let bearing: Double?

    init?(_ record: CurrentStationRecord?, at time: Date) {
        guard let record, let station = try? record.checkedHarmonicStation(),
              let point = station.speeds(from: time, to: time.addingTimeInterval(1), step: 1).first,
              point.magnitude.isFinite, point.magnitude >= 0 else { return nil }
        knots = point.magnitude
        bearing = point.direction
    }

    var label: String {
        let speed = String(format: "%.2f kn", locale: .current, knots)
        guard knots > 0 else { return speed }
        guard Self.showsSet(at: knots), let bearing, bearing.isFinite else {
            return speed + " · " + String(localized: "Direction uncertain")
        }
        return speed + String(format: " · %03d°T", Int(bearing.rounded()) % 360)
    }
}

// Compare the same turn even if a fit puts its minimum on the other side of the cursor.
struct ComparisonMinimum {
    let time: Date
    let knots: Double

    static func nearest(_ record: CurrentStationRecord?, to cursor: Date, radius: Int) -> Self? {
        candidates(record, near: cursor, radius: radius).min {
            abs($0.time.timeIntervalSince(cursor)) < abs($1.time.timeIntervalSince(cursor))
        }
    }

    // Require a 0.1 kn rise on each side before reaching lower water speed.
    static func isTurn(_ speeds: [Double], at i: Int) -> Bool {
        guard i > 0, i < speeds.count - 1, speeds[i] < speeds[i-1], speeds[i] <= speeds[i+1] else {
            return false
        }
        for step in [-1, 1] {
            var found = false
            for distance in 1...90 {
                let j = i + step * distance
                guard speeds.indices.contains(j), speeds[j] >= speeds[i] else { return false }
                if speeds[j] - speeds[i] >= 0.1 {
                    found = true
                    break
                }
            }
            if !found { return false }
        }
        return true
    }

    static func candidates(_ record: CurrentStationRecord?, near cursor: Date, radius: Int) -> [Self] {
        guard let station = try? record?.checkedHarmonicStation(), (1...360).contains(radius) else { return [] }
        let center = Date(timeIntervalSince1970: floor(cursor.timeIntervalSince1970 / 60) * 60)
        let start = center.addingTimeInterval(-Double(radius + 90) * 60)
        let end = center.addingTimeInterval(Double(radius + 91) * 60)
        let points = station.speeds(from: start, to: end, step: 60).filter { $0.time < end }
        guard points.count == 2 * radius + 181,
              points.enumerated().allSatisfy({ i, p in
                  p.time == start.addingTimeInterval(Double(i) * 60) && p.magnitude.isFinite
              }) else { return [] }
        let speeds = points.map(\.magnitude)
        let minima = (90..<(points.count - 90)).filter { i in
            isTurn(speeds, at: i) &&
                abs(points[i].time.timeIntervalSince(cursor)) <= Double(radius) * 60
        }
        return minima.map { Self(time: points[$0].time, knots: points[$0].magnitude) }
    }

    func simultaneousNOAA(_ record: CurrentStationRecord?, terms: Int) -> String {
        guard let reading = ComparisonReading(record, at: time) else {
            return String(localized: "Predictions unavailable")
        }
        let name = "Stillwell \(terms)"
        let speed = String(format: "%.2f kn", locale: .current, reading.knots)
        return String(localized: "NOAA at the \(name) minimum: \(speed)")
    }

    func label(zone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.month().day().hour().minute().timeZone(.specificName(.short))
        style.timeZone = zone
        return time.formatted(style) + String(format: " · %.2f kn", locale: .current, knots)
    }
}

enum ComparisonReference {
    static func clock(_ instant: Date, zone: TimeZone, locale: Locale = .autoupdatingCurrent) -> String {
        var suffix = Date.FormatStyle.dateTime.timeZone(.specificName(.short)).locale(locale)
        suffix.timeZone = zone
        return leadWhen(instant, zone, locale: locale) + " " + instant.formatted(suffix)
    }

    static func predictionDigest(_ record: CurrentStationRecord) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let model = record.predictionModel,
              let data = try? encoder.encode(model) else { return nil }
        return ComparisonArchive.digest(data)
    }

    static func matchesBin33(_ record: CurrentStationRecord) -> Bool {
        guard record.id == "noaa/PUG1701", !record.isSubordinate,
              record.azimuth == 101.5, record.floodDirection == 101.5, record.ebbDirection == 281.5,
              record.meanFlow == -0.618, record.minorMeanFlow == 0.282,
              predictionDigest(record) == "7afa23c6b64e502afe0c1b95eec23651e4a3dafc56a00ebdd9a2350ecffd853e", record.timezone == "America/Los_Angeles",
              let minor = record.minorConstituents else { return false }
        return fingerprint(record.constituents) == "b51b655f5bad794ba0f69c328d739a9e6234ad820d755846946cd7935765a163"
            && fingerprint(minor) == "cb052f8e9cb1b795c3be368b69d509ef9b2b34ac42c40468fe21f9c7e4eec38a"
    }

    private static func fingerprint(_ terms: [Con]) -> String? {
        guard terms.count == 24 else { return nil }
        var lines = ""
        for term in terms.sorted(by: { $0.name < $1.name }) {
            guard let speed = Int(exactly: (term.amplitude * 1000).rounded()),
                  let phase = Int(exactly: (term.phase * 1000).rounded()),
                  Double(speed) / 1000 == term.amplitude, Double(phase) / 1000 == term.phase else { return nil }
            lines += "\(term.name),\(speed),\(phase)\n"
        }
        return ComparisonArchive.digest(Data(lines.utf8))
    }
}

struct ComparisonTurns {
    let instant: Date
    let reference: ComparisonMinimum?
    let month: ComparisonMinimum?
    let sidebands: ComparisonMinimum?

    init(at instant: Date, noaa: CurrentStationRecord, month: CurrentStationRecord, sidebands: CurrentStationRecord) {
        self.instant = instant
        let anchor = ComparisonMinimum.nearest(noaa, to: instant, radius: 360)
        reference = anchor
        self.month = anchor.flatMap { ComparisonMinimum.nearest(month, to: $0.time, radius: 90) }
        self.sidebands = anchor.flatMap { ComparisonMinimum.nearest(sidebands, to: $0.time, radius: 90) }
    }

    func offset(_ turn: ComparisonMinimum?) -> String {
        guard let turn, let reference else { return "—" }
        let minutes = Int((turn.time.timeIntervalSince(reference.time) / 60).rounded())
        let value = Measurement(value: Double(abs(minutes)), unit: UnitDuration.minutes)
        return (minutes < 0 ? "−" : minutes > 0 ? "+" : "") +
            value.formatted(.measurement(width: .abbreviated, usage: .asProvided))
    }
}

struct StillwellDemo: View {
    let referenceStation: CurrentStationRecord
    let pair: ReviewedPair
    @Binding var comparing: Bool
    let unit: String
    let instant: Date

    let primary: String
    let spoken: String
    @Environment(\.dynamicTypeSize) private var typeSize
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var leadSize: CGFloat = 44
    @State private var showingEvidence = false
    @State private var result: ComparisonTurns?
    private var turns: ComparisonTurns? { result?.instant == instant ? result : nil }

    // The comparison build embeds the three files. Fail closed if even one changes.
    static let models = ReviewedPair(files: StillwellBundle.files)

    struct ReviewedPair {
        let month: CurrentStationRecord
        let sidebands: CurrentStationRecord
        let engines: [CurrentStation]

        // The full-fit file identifies which shorter refit was evaluated.
        // See docs/testflight.md for the observation split and reproduction.
        struct Check {
            let fileHash, refit, speed, direction, faster, meanError, peakError: String
        }
        let shortCheck = Check(
            fileHash: "4ff39feb4a5c0989117e6e775f0bcaea2f9e20a376b0403690aa8ed084a13c26",
            refit: "d852ecee5a6cc320c388d933a106d15af74c511c1eac03c36903a2c5605fac3c",
            speed: "5/17", direction: "8/17", faster: "42/478", meanError: "0.53 kn", peakError: "0.29 kn")
        let longCheck = Check(
            fileHash: "16cf01cd511a54e1f7c2022d5c7976f78baf6c55232253a37946058bb3b27569",
            refit: "4f1f52368e10ea5f95a379fc5ba063e1ecdb24d3844b1572bb230e6f49bf3333",
            speed: "7/14", direction: "7/14", faster: "34/478", meanError: "0.48 kn", peakError: "0.34 kn")

        @MainActor init?(files: [String: Data]) {
            struct Export: Decodable { let c: Fit }
            guard files.count == 3,
                  let manifest = files["manifest.json"],
                  let first = files["month-fit.json"],
                  let second = files["sidebands-fit.json"],
                  ComparisonArchive.digest(manifest) == "06102b1bfec1b996194a24c93378f6b8b9483db0742ec0ce0a0a03d308cb96d8",
                  ComparisonArchive.digest(first) == shortCheck.fileHash,
                  ComparisonArchive.digest(second) == longCheck.fileHash,
                  let reference = CurrentStationRecord.record(id: "noaa/PUG1701"),
                  ComparisonReference.matchesBin33(reference),
                  let short = try? JSONDecoder().decode(Export.self, from: first),
                  let long = try? JSONDecoder().decode(Export.self, from: second) else { return nil }
            month = StillwellDemo.station(short.c, reference: reference)
            sidebands = StillwellDemo.station(long.c, reference: reference)
            guard let engines = try? [month.checkedHarmonicStation(), sidebands.checkedHarmonicStation()] else { return nil }
            self.engines = engines
        }

        func check(for record: CurrentStationRecord?) -> Check? {
            guard let record else { return nil }
            if record == month { return shortCheck }
            if record == sidebands { return longCheck }
            return nil
        }
    }

    private var comparisonTime: String {
        var style = Date.FormatStyle.dateTime.month().day().year().hour().minute().timeZone(.specificName(.short))
        style.timeZone = referenceStation.tz
        return instant.formatted(style)
    }

    private func comparisonRow(_ name: String, _ record: CurrentStationRecord?) -> some View {
        LabeledContent(name, value: ComparisonReading(record, at: instant)?.label ?? String(localized: "Predictions unavailable"))
            .monospacedDigit()
            .accessibilityIdentifier("stillwell-reading-" + name)
    }

    private func minimumRow(_ name: String, _ minimum: ComparisonMinimum?) -> some View {
        LabeledContent(name, value: minimum?.label(zone: referenceStation.tz) ?? String(localized: "No minimum found within 90 minutes."))
            .monospacedDigit()
            .accessibilityIdentifier("stillwell-minimum-" + name)
    }

    @ViewBuilder private var minimumComparison: some View {
        let noaa = referenceStation
        if turns == nil {
            ProgressView()
        } else if let turns, let reference = turns.reference {
            let month = turns.month
            let sidebands = turns.sidebands
            minimumRow("NOAA", reference)
            minimumRow("Stillwell 23", month)
            minimumRow("Stillwell 25", sidebands)
            if let month {
                Text(month.simultaneousNOAA(noaa, terms: 23))
                    .accessibilityIdentifier("stillwell-same-minute-23")
            }
            if let sidebands {
                Text(sidebands.simultaneousNOAA(noaa, terms: 25))
                    .accessibilityIdentifier("stillwell-same-minute-25")
            }
            Text("Nearest NOAA minimum within six hours and each model’s nearest minimum within 90 minutes of it. One-minute steps.")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("No NOAA minimum within six hours.")
        }
    }

    private func column(_ name: String, _ index: Int, _ time: String) -> some View {
        let ink = ComparisonInk.style(index)
        // One exact point per cursor frame, just like the reference lead.
        let knots = pair.engines[index].speeds(from: instant, to: instant.addingTimeInterval(1), step: 1)
            .first.flatMap { $0.magnitude.isFinite ? $0.magnitude : nil }
        let speed = knots.map {
            formatSpeed($0, unit: unit) + " " + speedUnitLabel(unit)
        } ?? "—"
        let speedLabel = Text(verbatim: speed).font(.headline).monospacedDigit()
        return VStack(spacing: 3) {
            HStack(spacing: 4) {
                Canvas { context, size in
                    var line = Path()
                    line.move(to: CGPoint(x: 1, y: size.height / 2))
                    line.addLine(to: CGPoint(x: size.width - 1, y: size.height / 2))
                    context.stroke(line, with: .color(ink.color), style: ink.stroke)
                }
                .frame(width: 21, height: 8)
                Text(verbatim: name).font(.caption.weight(.semibold))
            }
            speedLabel
            Text(verbatim: time).font(.caption).foregroundStyle(.white.opacity(0.92))
        }
        .monospacedDigit().multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: name + ", " + speed + ", " + String(localized: "Minimum timing relative to NOAA") + " " + time))
        .foregroundStyle(.white)
        .allowsHitTesting(false)
        .accessibilityIdentifier("comparison-" + name)
    }

    private var referenceTime: String {
        guard let time = turns?.reference?.time else { return turns == nil ? "…" : "—" }
        var style = Date.FormatStyle.dateTime.hour().minute().timeZone(.specificName(.short))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = referenceStation.tz
        if !calendar.isDate(time, inSameDayAs: instant) { style = style.month().day() }
        style.timeZone = referenceStation.tz
        return time.formatted(style)
    }

    private var primaryReading: some View {
        (Text(verbatim: primary).font(ReadoutType.lead(leadSize).monospacedDigit())
            + Text(verbatim: " " + speedUnitLabel(unit)).font(ReadoutType.leadUnit))
            .foregroundStyle(comparing ? .white : ink)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityValue(ComparisonReference.clock(instant, zone: referenceStation.tz)
                .replacingOccurrences(of: "\u{2007}", with: ""))
            .accessibilityIdentifier("detail-reading")
            .padding(.horizontal, 41)
            .frame(minHeight: 44)
            .overlay {
                HStack {
                    if comparing {
                        Button { showingEvidence = true } label: {
                            Image(systemName: "info.circle").font(.body)
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("About these predictions")
                        .accessibilityIdentifier("stillwell-fit-period")
                    }
                    Spacer(minLength: 0)
                    Button { comparing.toggle() } label: {
                        Image(systemName: comparing ? "chevron.left" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(comparing ? .white : ink)
                            .frame(width: 28, height: 28)
                            .glassEffect(.regular.interactive(), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Compare predictions")
                    .accessibilityIdentifier("compare-predictions")
                    .accessibilityAddTraits(comparing ? .isSelected : [])
                }
                .buttonStyle(.plain)
            }
    }

    private var reference: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Capsule().fill(SN.graphLine).frame(width: 18, height: 2)
                Text(verbatim: "NOAA").font(.caption.weight(.semibold))
            }
            .opacity(comparing ? 1 : 0)
            .accessibilityHidden(true)
            primaryReading
            Text("Minimum \(referenceTime)", comment: "Time of the nearest NOAA minimum current speed. Flow can continue.")
                .font(.caption.monospacedDigit())
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 2, reservesSpace: comparing && typeSize > .large)
                .accessibilityLabel(Text(verbatim: "NOAA, " + String(localized: "Minimum timing relative to NOAA") + " " + referenceTime))
                .accessibilityIdentifier("comparison-NOAA")
                .opacity(comparing ? 1 : 0)
                .accessibilityHidden(!comparing)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .reservesPlanetSpace()
    }

    private var left: some View {
        column("Stillwell 23", 0, turns?.offset(turns?.month) ?? "…")
            .transition(.offset(x: 90).combined(with: .opacity))
    }

    private var right: some View {
        column("Stillwell 25", 1, turns?.offset(turns?.sidebands) ?? "…")
            .transition(.offset(x: -90).combined(with: .opacity))
    }

    var body: some View {
        VStack(spacing: 8) {
            if typeSize <= .large {
                HStack(spacing: 0) {
                    if comparing { left }
                    reference.layoutPriority(1)
                    if comparing { right }
                }
            } else {
                reference
                if comparing {
                    if typeSize.isAccessibilitySize {
                        left
                        right
                    } else {
                        HStack { left; right }
                    }
                }
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: 440)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.black.opacity(0.42))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.14)))
                .scaleEffect(x: comparing ? 1 : 0.42, anchor: .center)
                .opacity(comparing ? 1 : 0)
                .allowsHitTesting(false)
        }
        .reservesPlanetSpace(when: comparing)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: comparing)
        .padding(.horizontal, 10)
        .onChange(of: comparing) { _, open in
            if !open { showingEvidence = false }
        }
        .task(id: comparing ? instant : nil) {
            guard comparing else { return }
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            let value = await Task.detached { [instant, referenceStation, pair] in
                ComparisonTurns(at: instant, noaa: referenceStation, month: pair.month, sidebands: pair.sidebands)
            }.value
            if !Task.isCancelled { result = value }
        }
        .sheet(isPresented: $showingEvidence) { evidence }
    }

    private var evidence: some View {
        NavigationStack {
            List {
                Section {
                    comparisonRow("NOAA", referenceStation)
                    comparisonRow("Stillwell 23", pair.month)
                    comparisonRow("Stillwell 25", pair.sidebands)
                } header: {
                    Text(comparisonTime + " · " + footerSpeedUnit("kn") + " · °T")
                }
                Section {
                    Text(ComparisonPeriod.source + " · " + ComparisonPeriod.depth)
                    Text("7,435 observations")
                        .accessibilityIdentifier("stillwell-observation-count")
                    Text(verbatim: "2017-04-26 17:24 – 2017-05-27 17:53 UTC")
                    Text(ComparisonPeriod.axis)
                }
                Section {
                    minimumComparison
                } header: {
                    Text("Compare minimum speeds")
                }
                ForEach([pair.month, pair.sidebands], id: \.id) { record in
                    if let check = pair.check(for: record) {
                        let count = record.constituents.count
                        let (speed, direction, faster) = (check.speed, check.direction, check.faster)
                        Section("Two-day check · May 2017") {
                            Text("We refitted each model without the last two days. The displayed curves use all 31 days.")
                            Text(verbatim: "Stillwell \(count) · \(check.refit.prefix(12))")
                                .accessibilityIdentifier("stillwell-tested-refit-\(count)")
                            Text("At two of five predicted minima, measured speed exceeded 1 kn. Median timing error and sampling interval were both six minutes.")
                            Text("When predicted speed was at most 0.5 kn, measured speed exceeded 1 kn in \(speed) readings. Direction missed by over 90° in \(direction) readings.")
                            Text("Measured speed exceeded the prediction by over 1 kn in \(faster) readings.")
                        }
                        Section("Mean absolute error") {
                            LabeledContent("Speed · 478 readings", value: check.meanError)
                                .accessibilityIdentifier("stillwell-speed-error-\(count)")
                            LabeledContent("Peak speed · 6 peaks", value: check.peakError)
                                .accessibilityIdentifier("stillwell-peak-error-\(count)")
                        }
                    }
                }
                Section {
                    Text(ComparisonPeriod.reviewed.label(at: instant))
                    Text(ComparisonPeriod.depth + " · " + String(localized: "Slack windows hidden"))
                        .accessibilityIdentifier("stillwell-windows-hidden")
                    Text("The current can keep flowing at minimum speed. Other depths and times between readings may have faster currents.")
                    Text("No independent deployment has validated these predictions. Accuracy outside the observation period is unknown.")
                    Text("Timing and depth are uncertain. The record is too short to separate the S2 and L2 tides.")
                } header: {
                    Text(ComparisonPeriod.warning).accessibilityIdentifier("stillwell-warning")
                }
            }
            .navigationTitle("About these predictions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingEvidence = false }
                }
            }
        }
    }

    // The detail keeps the catalogue station for user actions. Each reviewed
    // fit has its own local identity, matching the offline comparison database.
    struct Fit: Decodable {
        let floodDirection, ebbDirection, meanFlow, minorMeanFlow, azimuth: Double
        let constituents, minorConstituents: [Con]
    }

    private static func station(_ model: Fit, reference station: CurrentStationRecord) -> CurrentStationRecord {
        return CurrentStationRecord(
            id: "stillwell/PUG1701-\(model.constituents.count)",
            name: "Deception Pass · SW\(model.constituents.count)", region: station.region, aliases: [],
            latitude: station.latitude, longitude: station.longitude, timezone: station.timezone,
            floodDirection: model.floodDirection, ebbDirection: model.ebbDirection,
            meanFlow: model.meanFlow, tideReference: station.tideReference, constituents: model.constituents,
            minorConstituents: model.minorConstituents, minorMeanFlow: model.minorMeanFlow,
            azimuth: model.azimuth, rotary: station.rotary)
    }
}
#endif
