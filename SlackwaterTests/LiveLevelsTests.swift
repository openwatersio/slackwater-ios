// Slackwater — GPL v3. Gauge readings as the prediction plus a smoothed gap.
import XCTest
@testable import Slackwater

final class LiveLevelsTests: XCTestCase {
    func testSmoothedCurveAndScrubberAgreeAcrossASpike() throws {
        let readings = [LiveReading(time: at(0), level: 2), LiveReading(time: at(2), level: 4),
                        LiveReading(time: at(4), level: 1)]
        let flat: (Date) -> Double? = { _ in 0 }
        let levels = try XCTUnwrap(LiveLevels(readings: readings, predicted: flat, now: at(6)))
        let drawing = LiveDrawing(levels: levels, predicted: flat, samples: [at(1)], revision: 1)
        let expected = (2.0 * 43 + 4.0 * 45 + 1.0 * 43) / 131.0
        XCTAssertEqual(try XCTUnwrap(drawing.level(at: at(2))), expected, accuracy: 1e-9)
        for m in [2.0, 3, 6] {
            XCTAssertEqual(try XCTUnwrap(drawing.level(at: at(m))),
                           try XCTUnwrap(levels.level(at: at(m), predicted: flat)), accuracy: 1e-9)
        }
        XCTAssertNil(drawing.level(at: at(7)))
        XCTAssertFalse(try XCTUnwrap(drawing.runs.first).heat.isEmpty)
    }

    func testDelayedCHSReadingDoesNotInventHeatOnARisingTide() throws {
        let rising: (Date) -> Double? = { $0.timeIntervalSince(self.start) / 3000 }
        let readings = [LiveReading(time: at(0), level: 0), LiveReading(time: at(10), level: 0.2)]
        let levels = try XCTUnwrap(LiveLevels(readings: readings, predicted: rising, now: at(54)))
        let drawing = LiveDrawing(levels: levels, predicted: rising, samples: [at(20), at(30)], revision: 1)
        XCTAssertTrue(try XCTUnwrap(drawing.runs.first).heat.isEmpty)
        XCTAssertEqual(drawing.level(at: at(54)), rising(at(54)))
        XCTAssertEqual(levels.level(at: at(54), predicted: rising), rising(at(54)))
        let expired = try XCTUnwrap(LiveLevels(readings: readings, predicted: rising, now: at(55)))
        XCTAssertNil(expired.level(at: at(55), predicted: rising))
        XCTAssertEqual(expired.level(at: at(10), predicted: rising), 0.2)
    }

    func testOneFreshReadingStartsANewStretchAfterAnOutage() throws {
        let readings = [LiveReading(time: at(0), level: 2), LiveReading(time: at(2), level: 2),
                        LiveReading(time: at(40), level: 3)]
        let levels = try XCTUnwrap(LiveLevels(readings: readings, predicted: predicted, now: at(42)))
        XCTAssertNil(levels.level(at: at(23), predicted: predicted))
        XCTAssertEqual(levels.level(at: at(40), predicted: predicted), 3)
        XCTAssertEqual(levels.gap(at: at(42)), levels.gap(at: at(40)))
    }

    func testGapHeatStartsAtOneFootAndCapsAtThree() {
        typealias Heat = LiveDrawing.HeatStop
        XCTAssertTrue(Heat.stops([(at(0), -0.30479), (at(1), 0.30479)]).isEmpty)
        for sign in [-1.0, 1.0] {
            let stops = Heat.stops([(at(0), sign * 0.3048), (at(1), sign * 0.6096), (at(2), sign * 1.5)])
            XCTAssertEqual(stops.map { $0.ramp }, [1.0 / 3, 2.0 / 3, 1])
            let crossing = Heat.stops([(at(0), sign * 0.6096), (at(4), -sign * 0.6096)])
            XCTAssertEqual(crossing.map { $0.time }, [at(0), at(1), at(1), at(3), at(3), at(4)])
            XCTAssertEqual(crossing.map { $0.ramp }, [2.0 / 3, 1.0 / 3, nil, nil, 1.0 / 3, 2.0 / 3])
        }
    }

    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private let minute: TimeInterval = 60

    /// A semidiurnal-looking prediction over two days from `start`, nil outside them.
    private func predicted(_ t: Date) -> Double? {
        let s = t.timeIntervalSince(start)
        guard s >= 0, s <= 48 * 3600 else { return nil }
        return 0.5 + sin(2 * .pi * s / (12.42 * 3600))
    }

    /// Readings every `step` minutes from `from` to `to` minutes after `start`, each the prediction plus `offset(i)`.
    private func readings(from: Int, to: Int, step: Int = 5, offset: (Int) -> Double) -> [LiveReading] {
        stride(from: from, through: to, by: step).enumerated().map { i, m in
            let t = start.addingTimeInterval(Double(m) * minute)
            return LiveReading(time: t, level: predicted(t)! + offset(i))
        }
    }

    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * minute) }

    func testMinuteReadingsStayContinuousAcrossARejectedSample() throws {
        let rows = readings(from: 0, to: 180, step: 1) { $0.isMultiple(of: 2) ? 0.12 : 0.08 }
            .filter { $0.time != at(90) }
        let levels = try XCTUnwrap(LiveLevels(readings: rows, predicted: predicted, now: at(182)))
        let drawing = LiveDrawing(levels: levels, predicted: predicted, samples: [at(90)], revision: 1)
        XCTAssertEqual(drawing.runs.count, 1)
        for minute in 60...120 {
            let time = at(Double(minute))
            XCTAssertEqual(try XCTUnwrap(drawing.level(at: time)), try XCTUnwrap(predicted(time)) + 0.1,
                           accuracy: 0.001)
        }
    }

    func testNewestEstimateLagsALinearRiseInTheGaugeOffset() throws {
        let rows = readings(from: 0, to: 45, step: 1) { Double($0) * 0.30 / 45 }
        let live = try XCTUnwrap(LiveLevels(readings: rows, predicted: predicted, now: at(45)))
        // The centroid of the final 45 one-minute samples is 44/3 minutes behind the newest one.
        let expected = 0.30 * (45 - 44.0 / 3) / 45
        XCTAssertEqual(try XCTUnwrap(live.gap(at: at(45))), expected, accuracy: 1e-9)
    }

    func testAConstantOffsetSurvivesSmoothing() throws {
        let live = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 360) { _ in 0.4 },
                                            predicted: predicted, now: at(400)))
        for m in [60.0, 200, 360] {
            XCTAssertEqual(try XCTUnwrap(live.gap(at: at(m))), 0.4, accuracy: 1e-9)
            XCTAssertEqual(try XCTUnwrap(live.level(at: at(m), predicted: predicted)), predicted(at(m))! + 0.4, accuracy: 1e-9)
        }
    }

    func testJitterIsRemoved() throws {
        let live = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 360) { $0 % 2 == 0 ? 0.45 : 0.35 },
                                            predicted: predicted, now: at(400)))
        for m in stride(from: 60.0, through: 360, by: 5) {
            XCTAssertEqual(try XCTUnwrap(live.gap(at: at(m))), 0.4, accuracy: 0.02, "at \(m)")
        }
    }

    func testExpiredLineEndsAtTheLastReading() throws {
        let rows = readings(from: 60, to: 360) { _ in 0.4 }
        let fresh = try XCTUnwrap(LiveLevels(readings: rows, predicted: predicted, now: at(405) - 0.001))
        XCTAssertNotNil(fresh.gap(at: at(405) - 0.001))
        let expired = try XCTUnwrap(LiveLevels(readings: rows, predicted: predicted, now: at(405)))
        let drawing = LiveDrawing(levels: expired, predicted: predicted, samples: [at(375)], revision: 1)
        XCTAssertEqual(drawing.runs.last?.to, at(360))
        XCTAssertNil(expired.gap(at: at(361)))
        XCTAssertNil(drawing.level(at: at(375)))
    }

    func testOnlyTheFreshNewestRunReachesNow() throws {
        let early = readings(from: 60, to: 120) { _ in 0.2 }
        let late = readings(from: 200, to: 300) { _ in 0.2 }
        let live = try XCTUnwrap(LiveLevels(readings: early + late, predicted: predicted, now: at(340)))
        XCTAssertEqual(live.stretches.map(\.to), [at(120), at(340)])
    }

    func testNeverReadsPastNow() throws {
        let live = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 360) { _ in 0.4 },
                                            predicted: predicted, now: at(365)))
        XCTAssertEqual(live.stretches.last?.to, at(365))
        XCTAssertNil(live.gap(at: at(366)))

        let early = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 360) { _ in 0.4 },
                                             predicted: predicted, now: at(200)))
        XCTAssertEqual(early.stretches.last?.newest, at(200))
    }

    func testAThirtyOneMinuteHoleSplitsTheStretchAndIsNotSmoothedAcross() throws {
        let first = readings(from: 60, to: 180) { _ in 0.2 }
        let second = readings(from: 211, to: 360) { _ in 0.6 }
        let live = try XCTUnwrap(LiveLevels(readings: first + second, predicted: predicted, now: at(400)))
        XCTAssertEqual(live.stretches.count, 2)
        XCTAssertEqual(live.stretches[0].to, at(180))
        XCTAssertNil(live.gap(at: at(205)))
        XCTAssertEqual(try XCTUnwrap(live.gap(at: at(180))), 0.2, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(live.gap(at: at(211))), 0.6, accuracy: 0.01)
    }

    func testThirtyMinuteHoleKeepsTheDrawnLineContinuous() throws {
        let before = readings(from: 60, to: 120, step: 6) { _ in 0.2 }
        let after = readings(from: 150, to: 210, step: 6) { _ in 0.6 }
        let levels = try XCTUnwrap(LiveLevels(readings: before + after, predicted: predicted, now: at(240)))
        let drawing = LiveDrawing(levels: levels, predicted: predicted, samples: [at(135), at(142)], revision: 1)

        XCTAssertEqual(drawing.runs.count, 1)
        XCTAssertEqual(try XCTUnwrap(levels.gap(at: at(135))), 0.4, accuracy: 1e-9)
        let left = try XCTUnwrap(levels.level(at: at(135), predicted: predicted))
        let right = try XCTUnwrap(levels.level(at: at(142), predicted: predicted))
        XCTAssertEqual(try XCTUnwrap(drawing.level(at: at(138.5))), (left + right) / 2, accuracy: 1e-9)

        let leftGap = try XCTUnwrap(levels.gap(at: at(135)))
        let rightGap = try XCTUnwrap(levels.gap(at: at(142)))
        let exact = try XCTUnwrap(predicted(at(138.5))) + (leftGap + rightGap) / 2
        XCTAssertEqual(try XCTUnwrap(levels.level(at: at(138.5), predicted: predicted)), exact, accuracy: 1e-9)
    }

    func testFifteenMinuteReadingsAreOneStretch() throws {
        let live = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 360, step: 15) { _ in 0.4 },
                                            predicted: predicted, now: at(400)))
        XCTAssertEqual(live.stretches.count, 1)
    }

    func testSortsAndKeepsTheLaterOfTwoReadingsAtOneInstant() throws {
        let clean = readings(from: 60, to: 360) { _ in 0.4 }
        var messy = clean.shuffled()
        messy.insert(LiveReading(time: clean[10].time, level: 99), at: 0)
        let a = try XCTUnwrap(LiveLevels(readings: clean, predicted: predicted, now: at(400)))
        let b = try XCTUnwrap(LiveLevels(readings: messy, predicted: predicted, now: at(400)))
        XCTAssertEqual(a.stretches, b.stretches)
        XCTAssertEqual(try XCTUnwrap(b.gap(at: at(200))), 0.4, accuracy: 1e-9)
    }

    func testIgnoresReadingsWithNoPredictionBesideThem() throws {
        let before = (1...6).map { LiveReading(time: start.addingTimeInterval(-Double($0) * 5 * minute), level: 3) }
        let live = try XCTUnwrap(LiveLevels(readings: before + readings(from: 0, to: 120) { _ in 0.4 },
                                            predicted: predicted, now: at(400)))
        XCTAssertEqual(live.stretches.first?.from, start)
    }

    func testDropsAnIsolatedStaleReading() {
        XCTAssertNil(LiveLevels(readings: [], predicted: predicted, now: at(400)))
        XCTAssertNil(LiveLevels(readings: readings(from: 60, to: 60) { _ in 0.4 }, predicted: predicted, now: at(400)))
    }

    func testANegativeGapReadsBelowDatum() throws {
        let t = at(100)
        let p = try XCTUnwrap(predicted(t))
        let live = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 140) { _ in -1.7 },
                                            predicted: predicted, now: at(400)))
        XCTAssertEqual(try XCTUnwrap(live.level(at: t, predicted: predicted)), p - 1.7, accuracy: 1e-9)
        XCTAssertLessThan(try XCTUnwrap(live.level(at: t, predicted: predicted)), p)
    }

    func testTheDrawingReadsTheSameLevelsAndOnlyItsStretches() throws {
        let levels = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 180) { _ in 0.2 }
                                                + readings(from: 220, to: 360) { _ in 0.6 },
                                              predicted: predicted, now: at(370)))
        let samples = stride(from: 0.0, through: 600, by: 10).map(at)
        let drawing = LiveDrawing(levels: levels, predicted: predicted, samples: samples, revision: 1)
        XCTAssertEqual(drawing.runs.count, 2)
        XCTAssertEqual(drawing.runs[1].to, at(370), "the newest run reaches now")
        for m in [60.0, 125, 180, 230, 365] {
            let exact = try XCTUnwrap(levels.level(at: at(m), predicted: predicted))
            XCTAssertEqual(try XCTUnwrap(drawing.level(at: at(m))), exact, accuracy: 0.01, "at \(m)")
        }
        XCTAssertNil(drawing.level(at: at(210)))
        XCTAssertNil(drawing.level(at: at(380)))
        XCTAssertEqual(try XCTUnwrap(drawing.predictedAtEnd), try XCTUnwrap(predicted(at(370))), accuracy: 1e-9)
        let range = try XCTUnwrap(drawing.range(from: at(0), to: at(600)))
        XCTAssertLessThanOrEqual(range.lowerBound, try XCTUnwrap(drawing.level(at: at(125))))
        XCTAssertNil(drawing.range(from: at(400), to: at(600)))
    }

    func testADrawingKeysOnItsRevisionAndWhichLineLeads() throws {
        let levels = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 180) { _ in 0.2 },
                                              predicted: predicted, now: at(400)))
        let a = LiveDrawing(levels: levels, predicted: predicted, samples: [], revision: 1)
        var b = a
        XCTAssertEqual(a, b)
        b.front = false
        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(a, LiveDrawing(levels: levels, predicted: predicted, samples: [], revision: 2))
    }

    func testTimesWhereTheLineBendsIncludeReadingsSamplesAndEnds() throws {
        let live = try XCTUnwrap(LiveLevels(readings: readings(from: 60, to: 120, step: 15) { _ in 0.4 },
                                            predicted: predicted, now: at(400)))
        let samples = stride(from: 0.0, through: 600, by: 10).map(at)
        let times = live.times(in: live.stretches[0], samples: samples)
        XCTAssertEqual(times.first, at(60))
        XCTAssertEqual(times.last, at(120))
        XCTAssertTrue(times.contains(at(75)))
        XCTAssertTrue(times.contains(at(110)))
        XCTAssertEqual(times, times.sorted())
    }
}
