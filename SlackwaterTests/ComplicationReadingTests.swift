// Slackwater — GPL v3. What the watch's inline, circular and corner
// complications draw (#524).
import XCTest
import SlackwaterKit
@testable import Slackwater

final class ComplicationReadingTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = Date(timeIntervalSince1970: 1_755_800_000)

    private var tide: WidgetStation {
        .tide(Station(constituents: [HarmonicConstituent(name: "M2", amplitude: 1, phase: 0)], offset: 1.5),
              tz: utc, name: "Test Tide")
    }
    private var current: WidgetStation {
        WidgetStationLoader.load(id: "current:" + CurrentStationRecord.all.first!.id)!
    }

    func testTideWordFollowsTheNextSample() throws {
        let r = try XCTUnwrap(ComplicationReading.build(tide, now: now))
        let i = try XCTUnwrap(r.samples.firstIndex { $0.hours >= 0 })
        let rising = r.samples[i + 1].value > r.samples[i].value
        XCTAssertEqual(r.word, rising ? "Rising" : "Falling")
        XCTAssertEqual(r.symbol, rising ? "arrow.up" : "arrow.down")
        XCTAssertEqual(try XCTUnwrap(r.gauge).towardEnd, rising)
    }

    /// A tide with no later turn reads by its rate, as the kit's reading does.
    func testATideWithNoLaterTurnReadsByItsRate() throws {
        let r = try XCTUnwrap(ComplicationReading.build(.tide(FallingTide(), tz: utc, name: "Falling"), now: now))
        XCTAssertEqual(r.word, "Falling")
        XCTAssertEqual(r.symbol, "arrow.down")
    }

    func testSamplesCoverTheSpanEveryTenMinutes() throws {
        let r = try XCTUnwrap(ComplicationReading.build(tide, now: now))
        // The engine aligns samples to a ten-minute grid, so the ends land
        // within one step of the span's.
        let step = 1.0 / 6
        XCTAssert((-3 ... -3 + step).contains(try XCTUnwrap(r.samples.first).hours))
        XCTAssert((3 - step ... 3).contains(try XCTUnwrap(r.samples.last).hours))
        for (a, b) in zip(r.samples, r.samples.dropFirst()) {
            XCTAssertEqual(b.hours - a.hours, step, accuracy: 1e-6)
        }
    }

    func testTideGaugeSitsBetweenItsTurns() throws {
        let g = try XCTUnwrap(ComplicationReading.build(tide, now: now)?.gauge)
        XCTAssert((0...1).contains(g.fraction))
        XCTAssertNil(g.windowStart)
        let lo = try XCTUnwrap(Double(try XCTUnwrap(g.startText)))
        let hi = try XCTUnwrap(Double(try XCTUnwrap(g.endText)))
        XCTAssertLessThan(lo, hi)
    }

    /// At Kemi Ajos, a micro-tidal gauge, at 2026-07-06 22:00 UTC the last
    /// turn was a low and the next is a high about 27 hours out. The
    /// complication still draws its gauge between them, and its word follows
    /// the card. Two turns of one kind draw none
    /// (`testGaugeBoundsNeedALowAndAHighAgreeingWithTheDirection`).
    func testAMicroTidalGaugeSpansAFarTurnAndTheWordFollowsTheCard() throws {
        let record = try XCTUnwrap(TideStationRecord.all.first { $0.id == "ticon/kemi_ajos-100539-fin-fmi" })
        let now = Date(timeIntervalSince1970: 1_783_375_200)
        let station = WidgetStation.tide(record.engineStation, tz: utc, name: record.name)
        let r = try XCTUnwrap(ComplicationReading.build(station, now: now))
        let next = try XCTUnwrap(record.cardState(at: now).next)
        XCTAssertEqual(next.kind, .high, "the next turn is a high")
        XCTAssertTrue(record.cardState(at: now).rising, "rising from the last low")
        XCTAssertGreaterThan(next.time.timeIntervalSince(now), 24 * 3600, "the next turn is more than a day out")
        XCTAssertNotNil(r.gauge)
        XCTAssertEqual(r.word, record.cardState(at: now).rising ? "Rising" : "Falling")
    }

    /// The map pin draws the same far-turn gauge as the complication, not a
    /// dot (#751).
    func testAMicroTidalPinDrawsItsGaugeToAFarTurn() throws {
        let record = try XCTUnwrap(TideStationRecord.all.first { $0.id == "ticon/kemi_ajos-100539-fin-fmi" })
        let now = Date(timeIntervalSince1970: 1_783_375_200)
        let turns = try XCTUnwrap(tideGaugeTurns(record.engineStation, at: now))
        XCTAssertGreaterThan(turns.next.time.timeIntervalSince(now), 15 * 3600, "past the ±15h search")
        let pin = tidePinState(record, at: now, imperial: false, detailed: true)
        XCTAssertEqual(pin.state, "rising")
        XCTAssertNotNil(pin.gauge)

        // 20h after that low, before the high, the low is past the ±15h search.
        let late = turns.prev.time.addingTimeInterval(20 * 3600)
        XCTAssertLessThan(late, turns.next.time)
        let lateTurns = try XCTUnwrap(tideGaugeTurns(record.engineStation, at: late))
        XCTAssertEqual(lateTurns.prev.time, turns.prev.time)
        XCTAssertEqual(lateTurns.next.time, turns.next.time)
        XCTAssertNotNil(tidePinState(record, at: late, imperial: false, detailed: true).gauge)
        let station = WidgetStation.tide(record.engineStation, tz: utc, name: record.name)
        XCTAssertNotNil(try XCTUnwrap(ComplicationReading.build(station, now: late)).gauge)
    }

    /// Turns just past `TIDE_NEXT_TURN_REACH` stay out, though the engine's
    /// search returns them by rounding its ends outward.
    func testGaugeTurnsStopAtTheReach() {
        struct Turns: TidePredicting {
            let turns: [TideExtreme]
            func heights(from: Date, to: Date, step: TimeInterval) -> [TidePoint] { [] }
            func rates(from: Date, to: Date, step: TimeInterval) -> [TideRatePoint] { [] }
            func extremes(from: Date, to: Date) -> [TideExtreme] {
                turns.filter { $0.time >= from.addingTimeInterval(-600) && $0.time <= to.addingTimeInterval(600) }
            }
        }
        let now = Date(timeIntervalSince1970: 0)
        let low = TideExtreme(time: now.addingTimeInterval(-TIDE_NEXT_TURN_REACH - 30), height: 0, kind: .low)
        let high = TideExtreme(time: now.addingTimeInterval(TIDE_NEXT_TURN_REACH + 30), height: 1, kind: .high)
        let insideLow = TideExtreme(time: now.addingTimeInterval(-TIDE_NEXT_TURN_REACH), height: 0, kind: .low)
        let insideHigh = TideExtreme(time: now.addingTimeInterval(TIDE_NEXT_TURN_REACH), height: 1, kind: .high)
        XCTAssertNil(tideGaugeTurns(Turns(turns: [insideLow, high]), at: now), "next past the reach")
        XCTAssertNil(tideGaugeTurns(Turns(turns: [low, insideHigh]), at: now), "previous past the reach")
        XCTAssertNil(tideGaugeTurns(Turns(turns: [insideLow, high]), at: now, ahead: [high]), "a caller's next past the reach")
        let turns = tideGaugeTurns(Turns(turns: [insideLow, insideHigh]), at: now)
        XCTAssertEqual(turns?.prev.time, insideLow.time, "a turn at the reach is in it")
        XCTAssertEqual(turns?.next.time, insideHigh.time)
        XCTAssertEqual(tideGaugeTurns(Turns(turns: [insideLow, insideHigh]), at: now, ahead: [insideHigh])?.next.time,
                       insideHigh.time)
    }

    func testGaugeBoundsNeedALowAndAHighAgreeingWithTheDirection() {
        let t = Date(timeIntervalSince1970: 0)
        let low = TideExtreme(time: t, height: 0.1, kind: .low)
        let high = TideExtreme(time: t.addingTimeInterval(6 * 3600), height: 0.9, kind: .high)
        let otherHigh = TideExtreme(time: t.addingTimeInterval(-6 * 3600), height: 0.8, kind: .high)
        XCTAssertNil(tideGaugeBounds(prev: otherHigh, next: high, rising: true), "two highs")
        XCTAssertNil(tideGaugeBounds(prev: low, next: high, rising: false), "next is a high but the direction says falling")
        let bounds = tideGaugeBounds(prev: low, next: high, rising: true)
        XCTAssertEqual(bounds?.lo, 0.1)
        XCTAssertEqual(bounds?.hi, 0.9)
    }

    /// 2026-08-10 12:00 UTC, the day the detail lead's Kodiak and Pollock Rip tests read.
    private let day = Date(timeIntervalSince1970: 1_786_363_200)

    /// Pollock Rip has no cross-flow constants, so its complication reads exactly as before vectors: the unsigned major-axis speed, every third hour and at each of the day's events.
    func testAOneAxisCurrentReadsAsItAlwaysHas() throws {
        let pollock = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/ACT1616"))
        XCTAssertNil(pollock.minorConstituents, "the fixture is one-axis")
        let station = WidgetStation.current(pollock.engineStation, tz: utc, name: pollock.name)
        let events = pollock.engineStation.events(from: day, to: day.addingTimeInterval(86_400))
        let instants = (0..<8).map { day.addingTimeInterval(Double($0) * 3 * 3600 + 7) } + events.map(\.time)
        let readings = try instants.map { t in
            let r = try XCTUnwrap(ComplicationReading.build(station, now: t))
            return [r.valueText, r.word, r.symbol]
        }
        XCTAssertEqual(readings, [
            ["0.1", "Ebbing", "arrow.down.right"], ["1.4", "Ebbing", "arrow.down.right"],
            ["0.2", "Flooding", "arrow.up.right"], ["1.6", "Flooding", "arrow.up.right"],
            ["0.1", "Flooding", "arrow.up.right"], ["1.6", "Ebbing", "arrow.down.right"],
            ["0.1", "Ebbing", "arrow.down.right"], ["2.0", "Flooding", "arrow.up.right"],
            ["1.4", "Ebbing", "arrow.down.right"], ["0.0", "Slack", "arrow.left.arrow.right"],
            ["1.6", "Flooding", "arrow.up.right"], ["0.0", "Slack", "arrow.left.arrow.right"],
            ["1.6", "Ebbing", "arrow.down.right"], ["0.0", "Slack", "arrow.left.arrow.right"],
            ["2.1", "Flooding", "arrow.up.right"],
        ])
    }

    /// Kodiak's complication prints the water's full speed, at its events as anywhere else; away from them its word and symbol keep following the signed speed.
    func testARotaryCurrentShowsTheWatersFullSpeed() throws {
        let kodiak = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/KOD0901"))
        XCTAssertNotNil(kodiak.minorConstituents, "the fixture is rotary")
        let engine = kodiak.engineStation
        let station = WidgetStation.current(engine, tz: utc, name: kodiak.name)
        let hours = (0..<24).map { day.addingTimeInterval(Double($0) * 3600 + 7) }
        let events = engine.events(from: day, to: day.addingTimeInterval(86_400)).map(\.time)
        var departs = 0
        for t in hours + events {
            let p = try XCTUnwrap(engine.speeds(from: t, to: t.addingTimeInterval(1), step: 1).first)
            let r = try XCTUnwrap(ComplicationReading.build(station, now: t))
            XCTAssertEqual(r.valueText, formatSpeed(p.magnitude, unit: "kn"), "\(t)")
            if hours.contains(t) {
                XCTAssertEqual([r.word, r.symbol], p.speed >= 0 ? ["Flooding", "arrow.up.right"] : ["Ebbing", "arrow.down.right"], "\(t)")
            }
            if r.valueText != formatSpeed(abs(p.speed), unit: "kn") { departs += 1 }
        }
        XCTAssertGreaterThan(departs, 0, "the day's water leaves the major axis")
    }

    func testValueTextCarriesNoUnit() throws {
        let saved = AppGroup.defaults.string(forKey: unitsKey)
        defer { AppGroup.defaults.set(saved, forKey: unitsKey) }
        for units in ["metric", "imperial"] {
            AppGroup.defaults.set(units, forKey: unitsKey)
            let t = try XCTUnwrap(ComplicationReading.build(tide, now: now))
            let c = try XCTUnwrap(ComplicationReading.build(current, now: now))
            for text in [t.valueText, c.valueText] {
                XCTAssertNil(text.rangeOfCharacter(from: .letters), "\(units): \(text)")
            }
        }
    }

    /// The card's windows for `current` around `at`, over the reading's
    /// range (-3 h to +26 h), built straight from the station.
    private func cardRuns(at t: Date) throws -> [WindowRun] {
        guard case .current(let s, _, _) = current else { throw XCTSkip("fixture is not a current") }
        let from = t.addingTimeInterval(-3 * 3600), to = t.addingTimeInterval(26 * 3600)
        return cardWindows(points: s.speeds(from: from, to: to, step: 600),
                           slacks: s.events(from: from, to: to).filter { $0.kind == .slack }.map(\.time))
    }

    func testCurrentSlackRunsAreTheCardWindows() throws {
        let r = try XCTUnwrap(ComplicationReading.build(current, now: now))
        XCTAssertEqual(r.kind, .current)
        let hours = { (t: Date) in t.timeIntervalSince(self.now) / 3600 }
        let expected = try cardRuns(at: now).map { hours($0.start)...hours($0.end) }
            .filter { $0.overlaps(ComplicationReading.span) }
        XCTAssertFalse(expected.isEmpty, "the fixture has a window within ±3 h")
        XCTAssertEqual(r.slackRuns, expected)
    }

    func testComfortOffKeepsOnlyZeroInstantMarks() throws {
        let saved = AppGroup.defaults.object(forKey: AppGroup.slackWindowSpeedKey)
        defer { AppGroup.defaults.set(saved, forKey: AppGroup.slackWindowSpeedKey) }
        AppGroup.defaults.set(0, forKey: AppGroup.slackWindowSpeedKey)
        let zero = now.addingTimeInterval(600)
        let station = WidgetStation.current(GivenCurrent(points: [
            CurrentPoint(time: now, speed: -1), CurrentPoint(time: zero, speed: 0),
            CurrentPoint(time: now.addingTimeInterval(1200), speed: 1)
        ], slacks: [zero]), tz: utc, name: "Given")
        let reading = try XCTUnwrap(ComplicationReading.build(station, now: now))
        XCTAssertTrue(reading.runsAreSlack)
        XCTAssertEqual(reading.slackRuns, [(1.0 / 6)...(1.0 / 6)])
        XCTAssertNil(reading.gauge)
        XCTAssertEqual(ComplicationReading.build(station, now: zero)?.word, "Slack")
        XCTAssertEqual(ComplicationReading.build(station, now: now)?.word, "Ebbing")
    }

    func testInsideAWindowTheDotSitsInTheWindow() throws {
        guard case .current(let s, let tz, _) = current else { return XCTFail() }
        let ahead = try XCTUnwrap(try cardRuns(at: now).first { $0.start > now })
        let t = ahead.start.addingTimeInterval(ahead.end.timeIntervalSince(ahead.start) / 2)
        let signed = s.speeds(from: t, to: t.addingTimeInterval(1), step: 1).first!.speed
        let r = try XCTUnwrap(ComplicationReading.build(current, now: t))
        let g = try XCTUnwrap(r.gauge)
        XCTAssertGreaterThanOrEqual(g.fraction, try XCTUnwrap(g.windowStart))
        XCTAssertLessThanOrEqual(g.fraction, 1)
        let slacks = s.events(from: t.addingTimeInterval(-600), to: t.addingTimeInterval(600))
            .filter { $0.kind == .slack }.map(\.time)
        XCTAssertEqual(r.word, currentPhase(signed: signed,
            inWindow: readsSlack(at: t, runs: [], slacks: slacks)).word)
        // The label is when the window closes, never a time already past.
        let window = try XCTUnwrap(try cardRuns(at: t).first { $0.contains(t) })
        XCTAssertGreaterThan(window.end, t)
        XCTAssertEqual(g.endText, cardTime(window.end, tz))
    }

    func testWordIsThePhaseInsideAWindowAboveTheSlackSpeed() throws {
        // A moment inside the card's slack window whose speed is still above
        // zero: the water is moving, and the word says so (#821).
        guard case .current(let s, _, _) = current else { return XCTFail() }
        // The App Group's comfort current is shared state; at or under 0.01 kn there is no such moment.
        try XCTSkipUnless(slackThresholdKn > 0.01, "comfort current \(slackThresholdKn) kn leaves no moving water in the window")
        let runs = try cardRuns(at: now)
        let p = try XCTUnwrap(s.speeds(from: now, to: now.addingTimeInterval(48 * 3600), step: 600).first { p in
            (0.01..<slackThresholdKn).contains(abs(p.speed)) && runs.contains { $0.contains(p.time) }
        })
        let phase = currentPhase(signed: p.speed, inWindow: false)
        XCTAssertNotEqual(phase, .slack)
        let r = try XCTUnwrap(ComplicationReading.build(current, now: p.time))
        XCTAssertEqual(r.word, phase.word)
        XCTAssertEqual(r.symbol, phase == .flood ? "arrow.up.right" : "arrow.down.right")
    }

    func testWordIsNotSlackOutsideAWindowBelowTheFixedThreshold() throws {
        // A weak flood has a comfort window but remains flooding without a zero event.
        let weak = SteadyCurrent(station: Station(constituents: [HarmonicConstituent(name: "M2", amplitude: 0.5, phase: 0)],
                                                  offset: 0.6))
        let p = try XCTUnwrap(weak.speeds(from: now, to: now.addingTimeInterval(13 * 3600), step: 600)
            .first { abs($0.speed) < 0.15 })
        let r = try XCTUnwrap(ComplicationReading.build(.current(weak, tz: utc, name: "Weak"), now: p.time))
        XCTAssertFalse(r.slackRuns.isEmpty)
        XCTAssertEqual(r.word, "Flooding", "a comfort window is not a slack event")
        XCTAssertEqual(r.symbol, "arrow.up.right")
    }

    /// The complication's Slack is the phone lead's: up to but not at a window's closing, and on a windowless slack's own second.
    func testWordIsSlackOnTheLeadsSlackMarks() throws {
        // The comfort current is shared App Group state; Off would leave no windows to test.
        let saved = AppGroup.defaults.object(forKey: AppGroup.slackWindowSpeedKey)
        defer { AppGroup.defaults.set(saved, forKey: AppGroup.slackWindowSpeedKey) }
        AppGroup.defaults.set(0.5, forKey: AppGroup.slackWindowSpeedKey)
        let bare = now.addingTimeInterval(3 * 3600)
        let points = stride(from: -720, through: 1440, by: 10).map { minute in
            CurrentPoint(time: now.addingTimeInterval(Double(minute) * 60), speed: minute == 0 ? 0 : 1)
        }
        let station = WidgetStation.current(GivenCurrent(points: points, slacks: [now, bare]), tz: utc, name: "Given")
        let window = try XCTUnwrap(cardWindows(points: points, slacks: [now]).first)
        let word = { (t: Date) in ComplicationReading.build(station, now: t)?.word }
        XCTAssertEqual(word(now), CurrentPhase.slack.word)
        XCTAssertEqual(word(window.end), "Flooding", "the closing is already leaving slack")
        XCTAssertEqual(word(bare), CurrentPhase.slack.word, "a windowless slack's dot")
        XCTAssertEqual(word(bare.addingTimeInterval(2)), "Flooding")
    }

    func testCurrentGaugeEndsAtTheWindow() throws {
        let g = try XCTUnwrap(ComplicationReading.build(current, now: now)?.gauge)
        let start = try XCTUnwrap(g.windowStart)
        XCTAssert((0..<1).contains(start))
        XCTAssertNotNil(g.endText)
        XCTAssertTrue(g.towardEnd)
    }

    func testCurrentWithoutAWindowHasNoGauge() throws {
        // A current that never drops under the threshold: a steady 2 kn flood.
        let steady = Station(constituents: [HarmonicConstituent(name: "M2", amplitude: 0.5, phase: 0)], offset: 2)
        let r = try XCTUnwrap(ComplicationReading.build(
            .current(SteadyCurrent(station: steady), tz: utc, name: "Steady"), now: now))
        XCTAssertNil(r.gauge)
        XCTAssertTrue(r.slackRuns.isEmpty)
        XCTAssertEqual(r.word, "Flooding")
    }

    func testDerivedGateHasNoReading() {
        let reference = Station(constituents: [HarmonicConstituent(name: "M2", amplitude: 1.5, phase: 0)], offset: 3)
        let gate = DerivedSlackStation(reference: reference, hwLagMinutes: 25, lwLagMinutes: 35)
        XCTAssertNil(ComplicationReading.build(.derived(gate, tz: utc, name: "Gate"), now: now))
    }

    func testDeterministic() {
        XCTAssertEqual(ComplicationReading.build(tide, now: now), ComplicationReading.build(tide, now: now))
    }
}

/// A current whose speed is a tide curve read as knots: always flooding when
/// the curve stays above zero.
private struct SteadyCurrent: CurrentPredicting {
    let station: Station
    func speeds(from: Date, to: Date, step: TimeInterval) -> [CurrentPoint] {
        station.heights(from: from, to: to, step: step).map { CurrentPoint(time: $0.time, speed: $0.height) }
    }
    func events(from: Date, to: Date) -> [CurrentEvent] { [] }
}

/// A current whose samples and slacks are given, clipped to the range asked for.
private struct GivenCurrent: CurrentPredicting {
    let points: [CurrentPoint]
    let slacks: [Date]
    func speeds(from: Date, to: Date, step: TimeInterval) -> [CurrentPoint] {
        points.filter { $0.time >= from && $0.time <= to }
    }
    func events(from: Date, to: Date) -> [CurrentEvent] {
        slacks.filter { $0 >= from && $0 <= to }.map { CurrentEvent(time: $0, speed: 0, kind: .slack) }
    }
}
