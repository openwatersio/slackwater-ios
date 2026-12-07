// Slackwater — GPL v3. What the tide lead says at an instant, pinned as plain values (#901).
//
// `TideLead.reading` is a plain value, so this target can read what the lead
// renders without drawing it (RenderProbes.swift). The literals below are
// baselines: a change to the lead's rule fails here.
import XCTest
@testable import Slackwater
import SlackwaterKit

@MainActor final class TideLeadTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_790_000_000)
    private let utc = TimeZone(identifier: "UTC")!

    private func tide() throws -> TimelineData {
        let r = try XCTUnwrap(TideStationRecord.record(id: TideStationRecord.fridayHarborID))
        return TimelineData.build(tide: r, current: nil, now: at, anchor: at)
    }

    /// The test feeds the interpolated height; the view feeds the exact one. Both are inputs, the rule under test is the state.
    private func lead(_ t: Date, in tl: TimelineData) -> TideLead {
        TideLead(timeline: tl, scrubTime: t,
                 height: tl.heightAt(t), rate: tl.rateAt(t),
                 imperial: true, tz: utc)
    }

    /// Hourly samples over `at(-3600)...at(18_000)` at a steady `rate` in metres per hour, with no turn anywhere.
    private func steady(rate: Double) -> TimelineData {
        let hours = Array(-1...5)
        return TimelineData(
            tz: utc, anchor: at, today: at,
            start: at.addingTimeInterval(-3600), end: at.addingTimeInterval(18_000),
            days: [],
            tidePoints: hours.map { TidePoint(time: at.addingTimeInterval(Double($0) * 3600), height: 1 + rate * Double($0)) },
            tideRates: hours.map { TideRatePoint(time: at.addingTimeInterval(Double($0) * 3600), rate: rate) },
            tideExtremes: [],
            currentPoints: [], currentEvents: [], snapTimes: [], slackWindows: [])
    }

    func testMidRiseReadsRising() throws {
        let tl = try tide()
        let pair = try XCTUnwrap(zip(tl.tideExtremes, tl.tideExtremes.dropFirst())
            .first { $0.0.kind == .low && $0.0.time > at })
        let mid = pair.0.time.addingTimeInterval(pair.1.time.timeIntervalSince(pair.0.time) / 2)
        let r = lead(mid, in: tl).reading
        XCTAssertEqual(r.state, "Rising")
        XCTAssertEqual(r.word, "Rising")
        XCTAssertEqual(r.glyph, "arrow.up.right")
        XCTAssertTrue(r.rising)
        XCTAssertFalse(r.atTurn)
        XCTAssertEqual(r.value, "4.1")
        XCTAssertEqual(r.spoken, "Rising 4.1 feet")
        XCTAssertEqual(r.spoken, spokenReading("Rising", r.value, unit: "ft"))
    }

    func testALiveLevelSaysSoAndOnlyInWords() throws {
        let tl = try tide()
        let t = at.addingTimeInterval(3 * 3600)
        var shown = lead(t, in: tl)
        shown.live = true
        XCTAssertEqual(shown.reading.spoken, lead(t, in: tl).reading.spoken + ", live reading")
        XCTAssertEqual(shown.reading.state, lead(t, in: tl).reading.state)
    }

    func testMidFallReadsFalling() throws {
        let tl = try tide()
        let pair = try XCTUnwrap(zip(tl.tideExtremes, tl.tideExtremes.dropFirst())
            .first { $0.0.kind == .high && $0.0.time > at })
        let mid = pair.0.time.addingTimeInterval(pair.1.time.timeIntervalSince(pair.0.time) / 2)
        let r = lead(mid, in: tl).reading
        XCTAssertEqual(r.state, "Falling")
        XCTAssertEqual(r.word, "Falling")
        XCTAssertEqual(r.glyph, "arrow.down.right")
        XCTAssertFalse(r.rising)
        XCTAssertFalse(r.atTurn)
        XCTAssertEqual(r.value, "6.2")
        XCTAssertEqual(r.spoken, "Falling 6.2 feet")
    }

    func testAtAHighReadsHigh() throws {
        let tl = try tide()
        let high = try XCTUnwrap(tl.tideExtremes.first { $0.kind == .high && $0.time > at })
        let r = lead(high.time, in: tl).reading
        XCTAssertEqual(r.state, "High")
        XCTAssertEqual(r.word, "High")
        XCTAssertEqual(r.glyph, "arrow.up.to.line")
        XCTAssertTrue(r.rising)
        XCTAssertTrue(r.atTurn)
        XCTAssertEqual(r.value, "7.2")
        XCTAssertEqual(r.spoken, "High 7.2 feet")
    }

    func testAtALowReadsLow() throws {
        let tl = try tide()
        let low = try XCTUnwrap(tl.tideExtremes.first { $0.kind == .low && $0.time > at })
        let r = lead(low.time, in: tl).reading
        XCTAssertEqual(r.state, "Low")
        XCTAssertEqual(r.word, "Low")
        XCTAssertEqual(r.glyph, "arrow.down.to.line")
        XCTAssertFalse(r.rising)
        XCTAssertTrue(r.atTurn)
        XCTAssertEqual(r.value, "0.7")
        XCTAssertEqual(r.spoken, "Low 0.7 feet")
    }

    /// Snap targets land exactly on the extreme; the 1 s window forgives the rest.
    func testHalfASecondFromATurnStillReadsTheTurn() throws {
        let tl = try tide()
        let high = try XCTUnwrap(tl.tideExtremes.first { $0.kind == .high && $0.time > at })
        let r = lead(high.time.addingTimeInterval(-0.5), in: tl).reading
        XCTAssertEqual(r.state, "High")
        XCTAssertTrue(r.atTurn)
    }

    func testFastWaterNamesTheRate() {
        let tl = steady(rate: 0.8)
        let t = at.addingTimeInterval(3600)
        let r = lead(t, in: tl).reading
        XCTAssertEqual(r.state, tideRateReading(rate: 0.8, imperial: true))
        XCTAssertEqual(r.state, "Rising 2.6 ft/hr")
        XCTAssertEqual(r.word, "Rising")
        XCTAssertEqual(r.glyph, "arrow.up.right")
        XCTAssertTrue(r.rising)
        XCTAssertFalse(r.atTurn)
        XCTAssertEqual(r.value, "5.9")
        XCTAssertEqual(r.spoken, spokenTideRate(after: spokenReading("Rising", r.value, unit: "ft"), rate: 0.8, imperial: true))
        XCTAssertEqual(r.spoken, "Rising 5.9 feet, 2.6 feet per hour")
    }

    /// With no turn ahead the direction is the sampled rate's sign.
    func testNoLaterTurnReadsByTheRatesSign() {
        let falling = lead(at.addingTimeInterval(3600), in: steady(rate: -0.2)).reading
        XCTAssertEqual(falling.state, "Falling")
        XCTAssertEqual(falling.glyph, "arrow.down.right")
        XCTAssertFalse(falling.rising)
        let rising = lead(at.addingTimeInterval(3600), in: steady(rate: 0.2)).reading
        XCTAssertEqual(rising.state, "Rising")
        XCTAssertEqual(rising.glyph, "arrow.up.right")
        XCTAssertTrue(rising.rising)
    }

    /// A CHS preview's high is a flat run of centimetre-rounded samples whose rate is zero: the water rises to the run's midpoint and falls after it, as the list card reads it. The trailing low is what the fall heads for.
    func testAPreviewPlateauTurnsAtItsMidpoint() throws {
        let info = try XCTUnwrap(ChsStationInfo.all.first)
        let heights = [1.0, 1.2, 1.3, 1.3, 1.3, 1.2, 1.0, 0.8, 0.7, 0.8]
        let start = at.addingTimeInterval(-3600)
        let preview = ChsTidePreview(stationID: info.id, fetchedAt: at, samples: heights.enumerated().map {
            .init(time: start.addingTimeInterval(Double($0.offset) * ChsGrid.tideSeconds), height: $0.element)
        })
        let tl = try XCTUnwrap(TimelineData.build(preview: preview, tide: info.previewIdentity, now: at, anchor: at))
        let midpoint = start.addingTimeInterval(3 * ChsGrid.tideSeconds)
        XCTAssertEqual(tl.tideExtremes.first?.time, midpoint)
        XCTAssertEqual(tl.tideExtremes.first?.kind, .high)
        let beforeTime = midpoint.addingTimeInterval(-300), afterTime = midpoint.addingTimeInterval(300)
        let before = lead(beforeTime, in: tl).reading
        XCTAssertEqual(before.state, "Rising")
        XCTAssertTrue(before.rising)
        let after = lead(afterTime, in: tl).reading
        XCTAssertEqual(after.state, "Falling")
        XCTAssertFalse(after.rising)
        // The list card for the same preview agrees with the lead.
        XCTAssertEqual(info.previewIdentity.cardState(at: beforeTime, station: preview).rising, before.rising)
        XCTAssertEqual(info.previewIdentity.cardState(at: afterTime, station: preview).rising, after.rising)
    }

    /// A selection past the loaded week keeps the end's phase rather than dropping out.
    func testPastTheSeriesEndTheLeadKeepsTheEndsPhase() throws {
        let tl = try tide()
        let end = try XCTUnwrap(tl.tidePoints.last).time
        let atEnd = lead(end, in: tl).reading
        let past = lead(end.addingTimeInterval(3600), in: tl).reading
        XCTAssertEqual(past.state, atEnd.state)
        XCTAssertEqual(past.glyph, atEnd.glyph)
        XCTAssertEqual(past.rising, atEnd.rising)
        XCTAssertEqual(past.atTurn, atEnd.atTurn)
    }

    /// The tide's direction is the kit's (#901). A `?? true` on a line naming
    /// rising, or a `{ $0.kind == .high } ?? true` read off the next turn, is
    /// a copy of the old rule that called an unknown direction rising. Scans
    /// every app source, so a copy in a file nobody thought to check still
    /// fails. A `.map { $0.kind == .high } ?? predictor.rates(...)` falls back
    /// to the rate's sign, not to true, and does not match.
    func testNoAppSourceDecidesATideDirectionItself() throws {
        let rule = try NSRegularExpression(
            pattern: #"(rising|Rising)[^\n]*\?\? true|\$0\.kind == \.high \} \?\? true"#)
        for (name, source) in try appSources() {
            let range = NSRange(source.startIndex..., in: source)
            XCTAssertNil(rule.firstMatch(in: source, range: range), "\(name) decides a tide direction itself")
        }
    }
}
