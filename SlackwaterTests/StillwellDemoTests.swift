#if STILLWELL_COMPARISON
import XCTest
@testable import Slackwater

@MainActor
final class StillwellDemoTests: XCTestCase {
    func testStationClockDistinguishesRepeatedHour() throws {
        let zone = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/PUG1701")).tz
        let locale = Locale(identifier: "en_US")
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T08:30:00Z"))
        let second = first.addingTimeInterval(3600)
        XCTAssertEqual(leadWhen(first, zone, locale: locale), leadWhen(second, zone, locale: locale))
        XCTAssertEqual(ComparisonReference.clock(first, zone: zone, locale: locale),
                       leadWhen(first, zone, locale: locale) + " PDT")
        XCTAssertEqual(ComparisonReference.clock(second, zone: zone, locale: locale),
                       leadWhen(second, zone, locale: locale) + " PST")
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T07:30:00Z"))
        XCTAssertTrue(ComparisonReference.clock(midnight, zone: zone, locale: locale).hasPrefix("Dec 21"))
    }


    func testOnlyCompletePinnedPairIsAvailable() throws {
        let pair = try XCTUnwrap(StillwellDemo.models)
        XCTAssertEqual(pair.month.constituents.count, 23)
        XCTAssertEqual(pair.sidebands.constituents.count, 25)
        XCTAssertEqual(pair.month.minorConstituents?.count, 23)
        XCTAssertEqual(pair.sidebands.minorConstituents?.count, 25)
        XCTAssertEqual(pair.check(for: pair.month)?.refit.prefix(12), "d852ecee5a6c")
        XCTAssertEqual(pair.check(for: pair.sidebands)?.refit.prefix(12), "4f1f52368e10")
        XCTAssertNil(pair.check(for: CurrentStationRecord.record(id: "noaa/PUG1701")))
        // Cross-language parity with the one-second lookup. Stillwell engine 2.0.0
        // at 2027-01-03 15:00 UTC on the two full fits.
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-03T15:00:00Z"))
        XCTAssertEqual(try XCTUnwrap(ComparisonReading(pair.month, at: date)).knots, 0.491657066074, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ComparisonReading(pair.sidebands, at: date)).knots, 0.320953988578, accuracy: 1e-9)
        for name in StillwellBundle.files.keys {
            var files = StillwellBundle.files
            let original = try XCTUnwrap(files.removeValue(forKey: name))
            XCTAssertNil(StillwellDemo.ReviewedPair(files: files))
            files[name] = original + Data([0])
            XCTAssertNil(StillwellDemo.ReviewedPair(files: files))
        }
    }

    func testSelectedInstantComparedWithInclusiveObservationBounds() throws {
        let period = ComparisonPeriod.reviewed
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        XCTAssertEqual(period.first, try format.parse("2017-04-26T17:24:00.000Z"))
        XCTAssertEqual(period.last, try format.parse("2017-05-27T17:53:00.000Z"))
        for t in [period.first, period.last] {
            XCTAssertEqual(period.label(at: t), "Within observation period · Unvalidated")
        }
        XCTAssertEqual(period.label(at: period.first.addingTimeInterval(-1)), "Before observation period")
        XCTAssertEqual(period.label(at: period.last.addingTimeInterval(1)), "After observation period")
        XCTAssertEqual(period.label(at: period.last.addingTimeInterval(86400)), "After observation period")
        XCTAssertEqual(period.label(at: period.first.addingTimeInterval(-172800)), "Before observation period")
    }

    func testExperimentalDetailSuppressesWindowsAndKeepsCurve() throws {
        let pair = try XCTUnwrap(StillwellDemo.models)
        let start = Date(timeIntervalSince1970: 1790838000)
        let end = start.addingTimeInterval(7 * 86400)
        let catalog = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/PUG1701"))
        for record in [pair.month, pair.sidebands] {
            let source = currentDetailSource(record, experimental: true, windowSpeed: 0.5)
            let chunk = TimelineChunk.build(source, index: 0, start: start, end: end)
            XCTAssertEqual(source.threshold, 0)
            XCTAssertTrue(chunk.slackWindows.isEmpty)
            XCTAssertTrue(chunk.slackCores.isEmpty)
            XCTAssertFalse(chunk.currentEvents.contains { $0.kind == .slack }, record.id)
            XCTAssertFalse(chunk.currentPoints.isEmpty)
            XCTAssertTrue(chunk.currentEvents.contains { $0.kind.isMaximum })
        }
        let restored = currentDetailSource(catalog, experimental: false, windowSpeed: 0.5)
        XCTAssertEqual(restored.threshold, 0.5)
        XCTAssertFalse(TimelineChunk.build(restored, index: 0, start: start, end: end).slackWindows.isEmpty)
        XCTAssertEqual(currentDetailSource(catalog, experimental: false, windowSpeed: 0).threshold, 0)
    }

    func testTogetherOnNOAAAxis() throws {
        let pair = try XCTUnwrap(StillwellDemo.models)
        let noaa = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/PUG1701"))
        let source = currentDetailSource(noaa, experimental: true, windowSpeed: 0.5)
        let start = Date(timeIntervalSince1970: 1790838000)
        let end = start.addingTimeInterval(86400)
        let original = TimelineChunk.build(source, index: 0, start: start, end: end)
        XCTAssertTrue(original.comparisonLines.isEmpty)
        let chunks = (0...1).map { i in
            TimelineChunk.build(source, index: i, start: start.addingTimeInterval(Double(i * 86400)),
                                end: end.addingTimeInterval(Double(i * 86400)), comparisons: [pair.month, pair.sidebands])
        }
        XCTAssertEqual(original.currentPoints.map(\.speed), chunks[0].currentPoints.map(\.speed))
        let data = TimelineData.merged(chunks, source: source, anchor: start, today: start)
        XCTAssertTrue(data.slackWindows.isEmpty)
        XCTAssertTrue(data.slackCores.isEmpty)
        XCTAssertFalse(data.currentEvents.contains { $0.kind == .slack })
        XCTAssertEqual(data.comparisonLines.count, 2)
        let axis = try XCTUnwrap(noaa.azimuth)
        let scale = TimelineScale.fitting(data)
        for series in data.comparisonLines {
            XCTAssertEqual(series.map(\.time), data.currentPoints.map(\.time))
            for p in series {
                let angle = try XCTUnwrap(p.direction)
                XCTAssertEqual(p.speed, p.magnitude * cos((angle - axis) * .pi / 180), accuracy: 1e-10)
                XCTAssertGreaterThanOrEqual(scale.maxAbsCur, abs(p.speed))
            }
        }
        let cursor = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-01T00:00:00Z"))
        let turns = ComparisonTurns(at: cursor, noaa: noaa, month: pair.month, sidebands: pair.sidebands)
        let reference = try XCTUnwrap(turns.reference)
        XCTAssertEqual(reference.time.timeIntervalSince(cursor), 79 * 60)
        XCTAssertEqual(try XCTUnwrap(turns.month).time.timeIntervalSince(reference.time), -7 * 60)
        XCTAssertEqual(try XCTUnwrap(turns.sidebands).time.timeIntervalSince(reference.time), 60)
        XCTAssertTrue(turns.offset(turns.month).hasPrefix("−"))
        XCTAssertTrue(turns.offset(turns.sidebands).hasPrefix("+"))
        XCTAssertEqual(turns.offset(nil), "—")
    }

    func testComparisonPublishesAfterJumpWithoutChangingReference() async throws {
        let pair = try XCTUnwrap(StillwellDemo.models)
        let noaa = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/PUG1701"))
        let source = currentDetailSource(noaa, experimental: true, windowSpeed: 0.5)
        let start = Date(timeIntervalSince1970: 1790838000)
        let store = TimelineWindowStore(source: source, comparisons: [pair.month, pair.sidebands])
        store.start(anchor: start, now: start)
        let initial = try XCTUnwrap(store.timeline)
        XCTAssertFalse(initial.currentPoints.isEmpty)
        XCTAssertTrue(initial.comparisonLines.isEmpty)
        let jump = start.addingTimeInterval(70 * 86400)
        store.jump(to: jump, anchor: jump)
        let points = try XCTUnwrap(store.timeline).currentPoints
        XCTAssertFalse(points.isEmpty)
        for _ in 0..<250 {
            if store.timeline?.comparisonLines.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let loaded = try XCTUnwrap(store.timeline)
        XCTAssertEqual(loaded.comparisonLines.count, 2)
        XCTAssertTrue(loaded.currentPoints.contains { $0.time == jump })
        let span = try XCTUnwrap(points.first).time...XCTUnwrap(points.last).time
        let reference = loaded.currentPoints.filter { span.contains($0.time) }
        XCTAssertEqual(reference.map(\.speed), points.map(\.speed))
        for series in loaded.comparisonLines {
            XCTAssertEqual(series.map(\.time), loaded.currentPoints.map(\.time))
        }
    }

    func testComparisonSchedule() throws {
        let pair = try XCTUnwrap(StillwellDemo.models)
        let cache = ComparisonSchedule()
        // Synthetic event at a real instant when only the 25-term vector is weak.
        // Reuse the same timeline and unit to check the model identity in the cache.
        let weak = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-07T20:54:00Z"))
        let sample = TimelineData(tz: TimeZone(secondsFromGMT: 0)!, anchor: weak, today: weak,
                                  start: weak, end: weak.addingTimeInterval(3600), days: [],
                                  tidePoints: [], tideRates: [], tideExtremes: [], currentPoints: [],
                                  currentEvents: [.init(time: weak, speed: 0.1, kind: .minFlood),
                                                  .init(time: weak.addingTimeInterval(60), speed: 0, kind: .slack),
                                                  .init(time: weak.addingTimeInterval(120), speed: 0, kind: .slack, verifiedZero: true)],
                                  snapTimes: [], slackWindows: [])
        for record in [pair.month, pair.sidebands, pair.month] {
            let rows = cache.entries(sample, record: record, unit: "kn")
            XCTAssertEqual(rows.count, 2)
            XCTAssertEqual(rows.last?.pill, .slack)
            XCTAssertEqual(rows.last?.time, weak.addingTimeInterval(120))
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.pill, .minFlood)
            XCTAssertEqual(row.arrowDeg == nil, record == pair.sidebands)
        }
    }

    func testMinimumRequiresProminence() {
        XCTAssertFalse(ComparisonMinimum.isTurn([6.01, 6, 6.01], at: 1))
        XCTAssertFalse(ComparisonMinimum.isTurn([1, 0.3, 0.31, 0.2, 1], at: 1))
        XCTAssertTrue(ComparisonMinimum.isTurn([1, 0.3, 0.3, 0.6], at: 1))
        XCTAssertFalse(ComparisonMinimum.isTurn([1, 0.3, 0.3, 0.6], at: 2))
        XCTAssertTrue(ComparisonMinimum.isTurn([2, 1.5, 2], at: 1))
    }

    func testComparisonMinimumUsesFullSpeed() throws {
        let pair = try XCTUnwrap(StillwellDemo.models)
        let cursor = Date(timeIntervalSince1970: 1790812800)
        let noaa = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/PUG1701"))
        XCTAssertNil(ComparisonMinimum.nearest(nil, to: cursor, radius: 90))
        let anchor = try XCTUnwrap(ComparisonMinimum.nearest(noaa, to: cursor, radius: 360))
        for record in [noaa, pair.month, pair.sidebands] {
            let result = try XCTUnwrap(ComparisonMinimum.nearest(record, to: anchor.time, radius: 90))
            let station = try record.checkedHarmonicStation()
            let check = station.speeds(from: anchor.time.addingTimeInterval(-5400),
                                       to: anchor.time.addingTimeInterval(5400), step: 60)
            let minimum = try XCTUnwrap(check.min { $0.magnitude < $1.magnitude })
            XCTAssertEqual(result.time, minimum.time)
            XCTAssertEqual(result.knots, minimum.magnitude, accuracy: 0.0001)
            XCTAssertGreaterThan(result.knots, 0)
            XCTAssertNil(ComparisonMinimum.nearest(record, to: result.time.addingTimeInterval(600), radius: 2))
        }
    }

    func testComparisonReadingsAtOneInstant() throws {
        let pair = try XCTUnwrap(StillwellDemo.models)
        let start = Date(timeIntervalSince1970: 1790812800)
        XCTAssertNil(ComparisonReading(nil, at: start))
        let catalog = CurrentStationRecord.record(id: "noaa/PUG1701")
        let noaa = try XCTUnwrap(ComparisonReading(catalog, at: start))
        XCTAssertEqual(noaa.knots, 2.9, accuracy: 0.05)
        XCTAssertTrue(noaa.label.contains("°T"))
        let minimum = ComparisonMinimum(time: start, knots: 0.1)
        XCTAssertEqual(minimum.simultaneousNOAA(catalog, terms: 25),
                       "NOAA at the Stillwell 25 minimum: " + String(format: "%.2f kn", locale: .current, noaa.knots))
        XCTAssertEqual(minimum.simultaneousNOAA(nil, terms: 23), "Predictions unavailable")
        let weak = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-07T20:54:00Z"))
        let short = try XCTUnwrap(ComparisonReading(pair.month, at: weak))
        let long = try XCTUnwrap(ComparisonReading(pair.sidebands, at: weak))
        XCTAssertTrue(short.label.contains("°T"))
        XCTAssertTrue(long.label.contains("Direction uncertain"))
        XCTAssertFalse(long.label.contains("°T"))
    }

    func testDeceptionComparisonUsesNOAABin33() throws {
        // PUG1701 is a station id. The primary meter cell can change independently.
        let station = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/PUG1701"))
        XCTAssertEqual(ComparisonReference.predictionDigest(station), "7afa23c6b64e502afe0c1b95eec23651e4a3dafc56a00ebdd9a2350ecffd853e")
        let pair = try XCTUnwrap(StillwellDemo.models)
        XCTAssertTrue(ComparisonReference.matchesBin33(station))
        var changed = station
        for metadata in [
            #"{"corrections":"schureman","definitions":[]}"#,
            #"{"corrections":"iho","definitions":[{"name":"M2","speed":28.98,"aliases":[],"members":[]}]}"#
        ] {
            changed.predictionModel = try JSONDecoder().decode(StationPredictionModel.self, from: Data(metadata.utf8))
            XCTAssertFalse(ComparisonReference.matchesBin33(changed))
        }
        changed = station
        changed.minorConstituents = station.minorConstituents?.map {
            Con(name: $0.name, amplitude: $0.amplitude, phase: $0.phase + ($0.name == "M2" ? 0.04 : 0))
        }
        XCTAssertFalse(ComparisonReference.matchesBin33(changed))
        changed.minorConstituents = station.constituents
        XCTAssertFalse(ComparisonReference.matchesBin33(changed))
        changed.minorConstituents = nil
        XCTAssertFalse(ComparisonReference.matchesBin33(changed))
        changed = station
        changed.minorMeanFlow = 0
        XCTAssertFalse(ComparisonReference.matchesBin33(changed))
        changed = station
        changed.azimuth = 100
        XCTAssertFalse(ComparisonReference.matchesBin33(changed))
        changed = station
        changed.reference = station.id
        XCTAssertFalse(ComparisonReference.matchesBin33(changed))
        XCTAssertFalse(ComparisonReference.matchesBin33(pair.month))
    }
}
#endif
