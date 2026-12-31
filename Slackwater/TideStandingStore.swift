// Slackwater — GPL v3. One fortnight-either-side scan per station, held for the
// tile and its sheet to read.
//
// The summary tiles recompute as the scrubber moves and this cannot move with
// them: a ±6-month scan measures ~0.2 s on a Mac, so a ±15-day one is cheaper
// but still far too much for a frame. It also cannot run on the main actor,
// where SwiftUI's `.task` lands inside UIKit's first-commit block and
// synchronous work there delays the first frame — `StationIndexInfo
// .resolveTideRecord` hops off for the same reason.
import Foundation
import SlackwaterKit

@MainActor @Observable final class TideStandingStore {
    private(set) var extremes: [TideExtreme] = []
    /// The window `extremes` came from, so a consumer can tell a whole local
    /// day from the fragment after its last midnight.
    private(set) var window: (start: Date, end: Date) = (.distantPast, .distantPast)
    /// The station already scanned. Keyed by the record rather than by window:
    /// the window moves with the scrub and the ranking deliberately does not,
    /// so re-anchoring it per scrub would reintroduce the per-frame cost. Not
    /// by id alone: a CHS port's preview identity shares its fitted record's
    /// id but has no constituents, and the same view receives both.
    private var loaded: TideStationRecord?
    /// The record last asked for. A refit replaces it, and the older fit's scan can finish last.
    private var wanted: TideStationRecord?
    /// The page asks for a record's year only after its fortnight, so `wanted` answers for both.
    private func isLatest(_ record: TideStationRecord) -> Bool { wanted == nil || wanted == record }

    func load(record: TideStationRecord, around date: Date) async {
        wanted = record
        guard loaded != record else { return }
        let w = TideStanding.window(around: date, tz: record.tz)
        let station = record.engineStation
        let scanned = await Task.detached(priority: .userInitiated) {
            station.extremes(from: w.start, to: w.end)
        }.value
        guard wanted == record else { return }
        extremes = scanned
        window = w
        loaded = record
    }

    /// The year, scanned only when the sheet that shows it opens.
    ///
    /// Twelve months of `extremes()` is the most expensive thing this feature
    /// does — #217's engine note measures ~0.2 s on a Mac, so budget about a
    /// second on a phone. The tile never pays for it: nothing on the tile reads
    /// a month, and a reader who does not open the sheet never asks the
    /// question this answers.
    private(set) var months: [YearFigure.Month] = []
    private var loadedYear: TideStationRecord?

    /// Not gated on the station's astronomical bounds, deliberately.
    ///
    /// It was, on the reading that a seasonal claim needs an annual
    /// constituent. That rule holds for an ABSOLUTE claim — the gap to LAT or
    /// HAT, "the lowest low of the year" — because those depend on where the
    /// season puts mean level. It does not hold for this one. Sa and Ssa move
    /// mean level, and inside a month that offset lifts the month's highest
    /// high and its lowest low together, so it cancels out of the span. What
    /// widens the range across a year is the solar and declinational
    /// structure, which every constituent set carries.
    ///
    /// Measured over this bundle: Chignik, which has no bounds, varies 1.24×
    /// across the year; Portland, which has them, varies 1.16×. The gate was
    /// hiding the stronger signal and showing the weaker one.
    func loadYear(record: TideStationRecord, around date: Date) async {
        // The page asks once `load` returns, by when a refit's record can have replaced this one.
        guard isLatest(record), loadedYear != record else { return }
        let w = TideStanding.yearWindow(around: date, tz: record.tz)
        let station = record.engineStation, tz = record.tz
        let scanned = await Task.detached(priority: .userInitiated) {
            YearFigure.months(station.extremes(from: w.start, to: w.end)
                .map { Peak(time: $0.time, magnitude: $0.height) }, tz: tz, window: w)
        }.value
        guard isLatest(record) else { return }
        months = scanned
        loadedYear = record
    }

    func standing(at extreme: TideExtreme) -> TideStanding? {
        TideStanding.at(extreme, among: extremes)
    }

    func swing(_ height: Double, time: Date) -> PeakStanding? {
        PeakStanding.at(height, time: time, among: PeakStanding.swings(extremes), window: window)
    }
}
