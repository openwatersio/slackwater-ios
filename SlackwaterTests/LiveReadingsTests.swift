// Slackwater — GPL v3. Live readings from Stillwell: the request, the checks on an answer, when to ask, and who asks.
import XCTest
import SlackwaterIWLS
@testable import Slackwater

/// A recorded answer for Friday Harbor's gauge (2026-12-06), trimmed to four rows.
private let recorded = """
{"station":{"id":"coops/9449880","name":"Friday Harbor","tide_station":"noaa/9449880"},
 "datum":"MLLW","datums":{"MLLW":0,"MSL":1.387},"frame":"gauge","status":"reporting",
 "as_of":"2026-12-06T21:30:00Z","updated":"2026-12-06T21:37:14.328Z",
 "levels":[{"time":"2026-12-06T21:30:00Z","level":2.349,"flag":"preliminary"},
           {"time":"2026-12-06T21:12:00Z","level":2.343,"flag":"preliminary"},
           {"time":"2026-12-06T21:18:00Z","level":2.35,"flag":"good"},
           {"time":"2026-12-06T21:24:00Z","level":2.352,"flag":"preliminary"}],
 "attribution":["NOAA National Ocean Service, CO-OPS","Slackwater database (https://github.com/openwatersio/slackwater-database)"],
 "notice":"Preliminary observations. Not for navigation."}
"""

private func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

final class StillwellAnswerTests: XCTestCase {
    private let gauge = StillwellGauge(gauge: "coops/9449880", tideStation: "noaa/9449880", chartDatum: "MLLW")
    private let from = iso("2026-12-06T21:00:00Z"), to = iso("2026-12-06T21:40:00Z")

    private func answer(_ body: String, status: Int = 200) -> StillwellAnswer {
        parseStillwellLevels(status: status, body: Data(body.utf8), gauge: gauge, from: from, to: to)
    }

    private func edited(_ edit: (inout [String: Any]) -> Void) -> String {
        var json = try! JSONSerialization.jsonObject(with: Data(recorded.utf8)) as! [String: Any]
        edit(&json)
        return String(data: try! JSONSerialization.data(withJSONObject: json), encoding: .utf8)!
    }

    func testAsksForTheGaugesOwnReadingsInMetresWithNoEndWhenTheSpanRunsToNow() {
        let url = stillwellLevelsURL(gauge, from: iso("2026-12-06T18:41:30Z"), to: to, now: to)
        XCTAssertEqual(url.absoluteString,
                       "https://api.openwaters.io/water-levels/stations/coops/9449880/levels?start=2026-12-06T18:41:00Z&units=meters&step=raw")
    }

    func testAnEarlierSpanNamesItsEndRoundedUpToTheMinute() {
        let url = stillwellLevelsURL(gauge, from: iso("2026-12-03T21:40:00Z"), to: iso("2026-12-06T09:40:10Z"), now: to)
        XCTAssertEqual(url.absoluteString,
                       "https://api.openwaters.io/water-levels/stations/coops/9449880/levels?start=2026-12-03T21:40:00Z&end=2026-12-06T09:41:00Z&units=meters&step=raw")
    }

    func testAGoodAnswerIsItsReadingsOldestFirstWithEveryCreditLine() {
        guard case .levels(let readings, let attribution) = answer(recorded) else { return XCTFail("expected levels") }
        XCTAssertEqual(readings.map(\.time), ["21:12", "21:18", "21:24", "21:30"].map { iso("2026-12-06T\($0):00Z") })
        XCTAssertEqual(readings.first?.level, 2.343)
        XCTAssertEqual(attribution, ["NOAA National Ocean Service, CO-OPS",
                                     "Slackwater database (https://github.com/openwatersio/slackwater-database)"])
    }

    func testKeepsOnlyGoodAndPreliminaryReadableRowsInsideTheSpan() {
        let body = edited { json in
            var rows = json["levels"] as! [[String: Any]]
            rows += [["time": "2026-12-06T21:01:00Z", "level": 9, "flag": "suspect"],
                     ["time": "2026-12-06T21:02:00Z", "level": 9, "flag": "interpolated"],
                     ["time": "2026-12-06T21:03:00Z", "level": 9, "flag": "bad"],
                     ["time": "2026-12-06T21:04:00Z", "level": NSNull(), "flag": "good"],
                     ["time": "not a time", "level": 9, "flag": "good"],
                     ["time": "2026-02-30T21:05:00Z", "level": 9, "flag": "good"],
                     ["time": "2026-12-06T20:00:00Z", "level": 9, "flag": "good"],
                     ["time": "2026-12-06T22:00:00Z", "level": 9, "flag": "good"]]
            json["levels"] = rows
        }
        guard case .levels(let readings, _) = answer(body) else { return XCTFail("expected levels") }
        XCTAssertEqual(readings.count, 4)
        XCTAssertFalse(readings.contains { $0.level == 9 })
    }

    func testNoGaugeForThisVisit() {
        XCTAssertEqual(answer(#"{"message":"unknown station"}"#, status: 404), .none)
        XCTAssertEqual(answer(#"{"message":"not served"}"#, status: 451), .none)
        XCTAssertEqual(answer(edited { $0["status"] = "offline" }), .none)
        XCTAssertEqual(answer(edited { $0["status"] = "offline"; $0.removeValue(forKey: "levels") }), .none)
    }

    func testFailuresAreWorthAskingAgain() {
        XCTAssertEqual(answer("oops", status: 500), .failed)
        XCTAssertEqual(answer("not json"), .failed)
        XCTAssertEqual(answer("[]"), .failed)
        XCTAssertEqual(answer(edited { $0.removeValue(forKey: "levels") }), .failed)
        XCTAssertEqual(answer(edited { $0.removeValue(forKey: "station") }), .failed)
    }

    func testReadingsWithNoCreditCannotBeShown() {
        XCTAssertEqual(answer(edited { $0["attribution"] = [String]() }), .failed)
        XCTAssertEqual(answer(edited { $0["attribution"] = [""] }), .failed)
        XCTAssertEqual(answer(edited { $0["levels"] = [Any](); $0["attribution"] = [String]() }),
                       .levels(readings: [], attribution: []))
    }

    func testAnAnswerForOtherWaterIsAMismatch() {
        XCTAssertEqual(answer(edited { $0["station"] = ["id": "coops/9449880", "tide_station": "noaa/9449827"] }), .mismatch)
        XCTAssertEqual(answer(edited { $0["datum"] = "MSL" }), .mismatch)
        XCTAssertEqual(answer(edited { $0["frame"] = "source" }), .mismatch)
        XCTAssertEqual(answer(edited { $0.removeValue(forKey: "frame") }), .mismatch)
    }
}

final class LivePlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let hour: TimeInterval = 3600

    func testFirstTheLastTwelveHours() {
        XCTAssertEqual(nextLiveAsk(now: now, have: nil), LiveAsk(from: now.addingTimeInterval(-12 * hour), to: now))
    }

    func testSubminuteOpeningGapIsIncludedInTheFullBackfill() {
        let have = LiveHave(from: now - 12 * hour + 0.5, to: now, fetchedAt: now)
        XCTAssertEqual(nextLiveAsk(now: now, have: have), LiveAsk(from: now - 96 * hour, to: have.from))
    }

    func testThenBackToNinetySixHours() {
        let have = LiveHave(from: now.addingTimeInterval(-12 * hour), to: now, fetchedAt: now)
        XCTAssertEqual(nextLiveAsk(now: now.addingTimeInterval(5), have: have),
                       LiveAsk(from: now.addingTimeInterval(5 - 96 * hour), to: now.addingTimeInterval(-12 * hour)))
    }

    func testNothingUntilTheRefreshIsDue() {
        let have = LiveHave(from: now.addingTimeInterval(-96 * hour), to: now, fetchedAt: now)
        XCTAssertNil(nextLiveAsk(now: now.addingTimeInterval(9 * 60), have: have))
    }

    func testRefreshTheNewestHourLookingBackOverLateReadings() {
        let have = LiveHave(from: now.addingTimeInterval(-96 * hour), to: now, fetchedAt: now)
        let later = now.addingTimeInterval(11 * 60)
        XCTAssertEqual(nextLiveAsk(now: later, have: have), LiveAsk(from: later.addingTimeInterval(-hour), to: later))
        XCTAssertEqual(nextLiveAsk(now: later, have: have, overlap: hour),
                       LiveAsk(from: now.addingTimeInterval(-hour), to: later))
    }

    func testALongAbsenceReachesBackToTheLastAnswerButNeverPastNinetySixHours() {
        let have = LiveHave(from: now.addingTimeInterval(-96 * hour), to: now, fetchedAt: now)
        let later = now.addingTimeInterval(5 * hour)
        XCTAssertEqual(nextLiveAsk(now: later, have: have), LiveAsk(from: now, to: later))
        let muchLater = now.addingTimeInterval(200 * hour)
        XCTAssertEqual(nextLiveAsk(now: muchLater, have: have),
                       LiveAsk(from: muchLater.addingTimeInterval(-96 * hour), to: muchLater))
    }
}

final class LiveGateTests: XCTestCase {
    private func fridayHarbor() throws -> TideStationRecord {
        try XCTUnwrap(TideStationRecord.record(id: TideStationRecord.fridayHarborID))
    }

    func testTheBundledRecordNamesItsGauge() throws {
        XCTAssertEqual(try fridayHarbor().stillwellGauge, "coops/9449880")
    }

    func testBundledGaugeNetworksMatchTheCreditsInAbout() {
        let networks = TideStationRecord.all.compactMap { $0.stillwellGauge?.components(separatedBy: "/").first }
        XCTAssertEqual(Set(networks), ["coops", "kartverket"],
                       "Check the gauge credits in About and SettingsLayoutTests when the bundled networks change.")
    }

    func testAPremiumReaderAsksTheRecordsGaugeOnItsChartDatum() throws {
        XCTAssertEqual(liveGauge(for: try fridayHarbor(), premium: true, preview: false),
                       .stillwell(StillwellGauge(gauge: "coops/9449880", tideStation: "noaa/9449880", chartDatum: "MLLW")))
    }

    func testGaugeDiscoveryDoesNotRequireAPremiumRequest() throws {
        let record = try fridayHarbor()
        XCTAssertNotNil(linkedGauge(for: record))
        XCTAssertNil(liveGauge(for: record, premium: false, preview: false))

        for id in ["chs/07120", "chs/07735"] {
            let info = try XCTUnwrap(ChsStationInfo.all.first { $0.id == id })
            XCTAssertTrue(info.hasLiveGauge)
            let model = ChsModel(stationID: id, iwlsID: "fitted-id", iwlsName: info.name,
                                 fittedAt: .now, fitStartMs: 0, fitEndMs: 0, offset: 0, rms: 0, constituents: [])
            let fitted = info.record(with: model)
            let source = try XCTUnwrap(liveGauge(for: fitted, premium: true, preview: false)?.appSource as? ChsObservationSource)
            XCTAssertEqual(source.gauge.stationCode, info.stationCode)
            XCTAssertTrue(source.pacer === IwlsClient.pacer)
            XCTAssertTrue(source.session === URLSession.tideObservations)
            XCTAssertNil(liveGauge(for: fitted, premium: false, preview: false))
            XCTAssertNil(liveGauge(for: fitted, premium: true, preview: true))
        }
        var port = try XCTUnwrap(ChsStationInfo.all.first { $0.id == "chs/07120" })
        port.live = ChsLiveAvailability(available: false, checked_at: "2026-12-01")
        XCTAssertFalse(port.hasLiveGauge)
    }

    func testNobodyElseAsks() throws {
        let r = try fridayHarbor()
        XCTAssertNil(liveGauge(for: r, premium: false, preview: false))
        XCTAssertNil(liveGauge(for: r, premium: true, preview: true))
        var subordinate = r
        subordinate.reference = "noaa/9447130"
        XCTAssertNil(liveGauge(for: subordinate, premium: true, preview: false))
        var unlinked = r
        unlinked.stillwellGauge = nil
        XCTAssertNil(liveGauge(for: unlinked, premium: true, preview: false))
        let noDatum = TideStationRecord(id: r.id, name: r.name, region: r.region, aliases: [], latitude: r.latitude,
                                        longitude: r.longitude, timezone: r.timezone, chartDatum: "", datumOffset: 0,
                                        constituents: r.constituents, stillwellGauge: r.stillwellGauge)
        XCTAssertNil(liveGauge(for: noDatum, premium: true, preview: false))
    }

    /// The engine knows nothing of Stillwell, so it checks the units and datum the request and parser assume:
    /// feet, or heights above mean sea level, would sit metres from the prediction.
    func testARecordedReadingSitsNearThePredictionInMetresOnChartDatum() throws {
        let gauge = try XCTUnwrap(linkedGauge(for: try fridayHarbor()))
        let from = iso("2026-12-06T21:00:00Z"), to = iso("2026-12-06T21:40:00Z")
        guard case .levels(let readings, _) = parseStillwellLevels(status: 200, body: Data(recorded.utf8), gauge: gauge,
                                                                    from: from, to: to) else { return XCTFail("expected levels") }
        let station = try fridayHarbor().engineStation
        for r in readings {
            let predicted = try XCTUnwrap(station.heights(from: r.time, to: r.time.addingTimeInterval(1), step: 1).first?.height)
            XCTAssertEqual(r.level, predicted, accuracy: 0.75, "at \(r.time)")
        }
    }

    func testTheCreditSaysWhoseReadingsAndListsEveryLine() {
        XCTAssertEqual(liveCredit(attribution: []),
                       "Live readings are smoothed from gauge measurements served by Open Waters' water levels service; they are preliminary.")
        XCTAssertEqual(liveCredit(attribution: ["NOAA National Ocean Service, CO-OPS", "Slackwater database"]),
                       "Live readings are smoothed from gauge measurements served by Open Waters' water levels service; they are preliminary. Gauge data: NOAA National Ocean Service, CO-OPS · Slackwater database")
    }
}

/// Answers each ask from a script, and remembers what was asked.
/// Unchecked: only the main-actor store tests touch it, one step at a time.
private final class ScriptedSource: LiveSource, @unchecked Sendable {
    var answers: [LiveAnswer]
    var asked: [LiveAsk] = []
    init(_ answers: [LiveAnswer]) { self.answers = answers }
    func ask(_ ask: LiveAsk) async -> LiveAnswer {
        asked.append(ask)
        return answers.isEmpty ? .failed : answers.removeFirst()
    }
}


@MainActor final class WidgetLiveTideTests: XCTestCase {
    func testLosAngelesOuterHarborWidgetResolvesItsGauge() throws {
        let record = try XCTUnwrap(WidgetStationLoader.loadRecord(id: "noaa/9410660"))
        XCTAssertEqual(WidgetLiveTide.gauge(for: record, premium: true),
                       .stillwell(StillwellGauge(gauge: "coops/9410660", tideStation: "noaa/9410660", chartDatum: "MLLW")))
    }

    func testVictoriaUsesCHSObservationsForTheFittedStation() async throws {
        let info = try XCTUnwrap(ChsStationInfo.all.first { $0.id == "chs/07120" })
        let model = ChsModel(stationID: info.id, iwlsID: "5cebf1df3d0f4a073c4bbd1e", iwlsName: "Victoria Harbour",
                             fittedAt: .now, fitStartMs: 0, fitEndMs: 0, offset: 1.5, rms: 0,
                             constituents: [.init(name: "M2", amplitude: 1, phase: 0)])
        let record = info.record(with: model)
        let widget = WidgetRecord.tide(record, station: record.harmonicStation)
        let gauge = try XCTUnwrap(WidgetLiveTide.gauge(for: widget, premium: true))
        XCTAssertEqual(gauge, .chs(ChsObservationGauge(stationCode: "07120", fittedStationID: model.iwlsID)))
        XCTAssertNil(WidgetLiveTide.gauge(for: widget, premium: false))
        var noGauge = info
        noGauge.live = ChsLiveAvailability(available: false, checked_at: "2026-12-06T16:22:07Z")
        let silentGauge = noGauge.record(with: model)
        XCTAssertEqual(WidgetLiveTide.gauge(for: .tide(silentGauge, station: record.harmonicStation), premium: true), gauge)
        noGauge.live = nil
        let predictionsOnly = noGauge.record(with: model)
        XCTAssertNil(WidgetLiveTide.gauge(for: .tide(predictionsOnly, station: record.harmonicStation), premium: true))

        let now = iso("2026-12-11T05:20:00Z")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CannedProtocol.self]
        let session = URLSession(configuration: config)
        CannedProtocol.seen = []
        CannedProtocol.answer = { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if url.path == "/api/v1/stations", items.contains(URLQueryItem(name: "code", value: "07120")) {
                return (200, Data("""
                [{"id":"5cebf1df3d0f4a073c4bbd1e","code":"07120","timeSeries":[{"code":"wlo","id":"victoria-wlo"}]}]
                """.utf8))
            }
            if url.path == "/api/v1/stations/5cebf1df3d0f4a073c4bbd1e/data",
               items.contains(URLQueryItem(name: "time-series-code", value: "wlo")) {
                return (200, Data("""
                [{"eventDate":"2026-12-11T05:17:00Z","qcFlagCode":"1","value":0.641,"timeSeriesId":"victoria-wlo"},
                 {"eventDate":"2026-12-11T05:18:00Z","qcFlagCode":"2","value":0.637,"timeSeriesId":"victoria-wlo"},
                 {"eventDate":"2026-12-11T05:19:00Z","qcFlagCode":"3","value":9.0,"timeSeriesId":"victoria-wlo"},
                 {"eventDate":"2026-12-11T05:20:00Z","qcFlagCode":"1","value":8.0,"timeSeriesId":"other-wlo"}]
                """.utf8))
            }
            return (404, Data())
        }
        defer { CannedProtocol.answer = nil }
        guard case .chs(let chs) = gauge else { return XCTFail("Expected a CHS gauge") }
        var source = try XCTUnwrap(liveGauge(for: record, premium: true, preview: false)?.appSource as? ChsObservationSource)
        source.session = session
        let store = LiveReadingsStore(source: source, scope: .card)
        _ = await store.step(now: now)
        XCTAssertEqual(store.freshReading(at: now)?.level, 0.637)
        XCTAssertEqual(store.attribution, ["Canadian Hydrographic Service"])
        XCTAssertNil(store.freshReading(at: now.addingTimeInterval(45 * 60)))

        let loaded = await WidgetLiveTide.fetch(gauge, at: now, source: ChsObservationSource(gauge: chs, session: session))
        let live = try XCTUnwrap(loaded)
        let card = WidgetCard.build(widget, now: now, live: live)
        func prediction(_ time: Date) throws -> Double {
            try XCTUnwrap(record.harmonicStation.heights(from: time, to: time + 1, step: 1).first?.height)
        }
        let first = try 0.641 - prediction(iso("2026-12-11T05:17:00Z"))
        let last = try 0.637 - prediction(iso("2026-12-11T05:18:00Z"))
        let expected = try prediction(now) + (first * 44 + last * 45) / 89
        XCTAssertNotEqual(expected, try prediction(now) + last, accuracy: 0.00001)
        XCTAssertNotEqual(expected, 0.637, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(card.liveHeight), expected, accuracy: 0.00001)
        XCTAssertEqual(store.freshReading(at: now)?.time, iso("2026-12-11T05:18:00Z"))
        XCTAssertEqual(try XCTUnwrap(card.graph?.liveRun.last?.value), expected, accuracy: 0.00001)
        var graph = record.cardGraph(at: now, imperial: false, station: record.harmonicStation)
        graph.liveRun = graph.observationRun(store.readings, station: record.harmonicStation)
        let reading = store.freshReading(at: now)
        func displayed(_ enabled: Bool, _ time: Date) -> StationCardGraph {
            graph.displayedTideGraph(liveEnabled: enabled, store: store, reading: reading, at: time)
        }
        let revision = store.revision
        let visible = displayed(true, now)
        XCTAssertEqual(try XCTUnwrap(visible.liveRun.last?.value), expected, accuracy: 0.00001)
        XCTAssertTrue(displayed(false, now).liveRun.isEmpty)
        let refresh = now + LivePlan.refresh
        _ = await store.step(now: refresh)
        XCTAssertGreaterThan(store.revision, revision)
        XCTAssertEqual(displayed(true, refresh).liveRun.last?.value, visible.liveRun.last?.value)
        XCTAssertTrue(displayed(true, live.expiresAt).liveRun.isEmpty)
        XCTAssertFalse(displayed(true, live.expiresAt - 1).liveRun.isEmpty)
        let expired = WidgetCard.build(widget, now: live.expiresAt, live: live)
        XCTAssertNil(expired.liveHeight)

        CannedProtocol.seen = []
        let olderFit = ChsObservationGauge(stationCode: chs.stationCode, fittedStationID: "nearby-prediction-station")
        let legacy = await WidgetLiveTide.fetch(
            .chs(olderFit), at: now, source: ChsObservationSource(gauge: olderFit, session: session)
        )
        XCTAssertNil(legacy)
        XCTAssertEqual(CannedProtocol.seen.map(\.path), ["/api/v1/stations"])
    }

    func testWithdrawnReadingHidesTheLineBeforeRecalculation() async throws {
        let now = iso("2026-12-06T21:40:00Z")
        let record = try XCTUnwrap(TideStationRecord.record(id: TideStationRecord.fridayHarborID))
        let row = LiveReading(time: now - 60, level: 2)
        let source = ScriptedSource([.readings([row], attribution: ["Fixture gauge"]), .none])
        let store = LiveReadingsStore(source: source, scope: .card)
        _ = await store.step(now: now)
        var graph = record.cardGraph(at: now, imperial: false)
        graph.liveRun = graph.observationRun(store.readings, station: record.engineStation)
        XCTAssertFalse(graph.liveRun.isEmpty)
        let refresh = now + LivePlan.refresh
        _ = await store.step(now: refresh)
        XCTAssertTrue(store.readings.isEmpty)
        let displayed = graph.displayedTideGraph(liveEnabled: true, store: store, reading: row, at: refresh)
        XCTAssertTrue(displayed.liveRun.isEmpty)
    }

    func testStillwellWidgetAcceptsOneFreshReadingUntilExpiry() async throws {
        let now = iso("2026-12-06T21:40:00Z")
        let record = try XCTUnwrap(TideStationRecord.record(id: TideStationRecord.fridayHarborID))
        let gauge = try XCTUnwrap(linkedGauge(for: record))
        let row = LiveReading(time: now - 30 * 60, level: 2)
        let source = ScriptedSource([.readings([row], attribution: ["Fixture gauge"])])
        let fetched = await WidgetLiveTide.fetch(.stillwell(gauge), at: now, source: source)
        let live = try XCTUnwrap(fetched)
        let widget = WidgetRecord.tide(record, station: record.engineStation)
        func predicted(_ time: Date) throws -> Double {
            try XCTUnwrap(record.engineStation.heights(from: time, to: time + 1, step: 1).first?.height)
        }
        let expected = try row.level + predicted(now) - predicted(row.time)
        XCTAssertEqual(try XCTUnwrap(WidgetCard.build(widget, now: now, live: live).liveHeight),
                       expected, accuracy: 0.00001)
        XCTAssertNil(WidgetCard.build(widget, now: row.time + liveReadingLifetime, live: live).liveHeight)
    }

    func testPremiumHomeWidgetUsesStillwellLevelsUntilTheyExpire() async throws {
        let now = iso("2026-12-06T21:40:00Z")
        let record = try XCTUnwrap(TideStationRecord.record(id: TideStationRecord.fridayHarborID))
        let station = record.engineStation
        let widget = WidgetRecord.tide(record, station: station)
        guard case .stillwell(let gauge)? = WidgetLiveTide.gauge(for: widget, premium: true)
        else { return XCTFail("Expected a Stillwell gauge") }
        XCTAssertNil(WidgetLiveTide.gauge(for: widget, premium: false))

        let ask = LiveAsk(from: now - 7200, to: now)
        guard case let .levels(readings, credit) = parseStillwellLevels(
            status: 200, body: Data(recorded.utf8), gauge: gauge, from: ask.from, to: ask.to
        ) else { return XCTFail("Expected a valid gauge response") }
        let future = LiveReading(time: now + 20, level: 8)
        let source = ScriptedSource([.readings(readings + [future], attribution: credit), .failed])
        let fetched = await WidgetLiveTide.fetch(.stillwell(gauge), at: now, source: source)
        let live = try XCTUnwrap(fetched)
        XCTAssertEqual(source.asked, [ask])

        let predicted: (Date) -> Double? = { time in
            station.heights(from: time, to: time + 1, step: 1).first?.height
        }
        let levels = try XCTUnwrap(LiveLevels(readings: readings, predicted: predicted, now: now))
        let card = WidgetCard.build(widget, now: now, live: live)
        XCTAssertEqual(card.liveHeight, levels.level(at: now, predicted: predicted))
        XCTAssertNotNil(card.liveHeight)
        XCTAssertEqual(card.graph?.liveRun.last?.value, card.liveHeight)
        let list = record.cardGraph(at: now, imperial: true, station: station)
        let run = list.observationRun(readings, station: station)
        XCTAssertGreaterThan(run.count, 1)
        XCTAssertEqual(run.map(\.time), card.graph?.liveRun.map(\.time))
        XCTAssertEqual(run.map(\.value), card.graph?.liveRun.map(\.value))
        XCTAssertTrue(list.observationRun([future], station: station).isEmpty)
        let expired = [LiveReading(time: now - liveReadingLifetime - 60, level: 2),
                       LiveReading(time: now - liveReadingLifetime, level: 2)]
        XCTAssertTrue(list.observationRun(expired, station: station).isEmpty)

        let expiry = try XCTUnwrap(readings.last?.time) + liveReadingLifetime
        XCTAssertEqual(live.expiresAt, expiry)
        let later = now + 1800
        let expectedLater = LiveLevels(readings: readings, predicted: predicted, now: later)
        XCTAssertEqual(WidgetCard.build(widget, now: later, live: live).liveHeight,
                       expectedLater?.level(at: later, predicted: predicted))
        XCTAssertNil(WidgetCard.build(widget, now: expiry, live: live).liveHeight)
        XCTAssertTrue(WidgetCard.build(widget, now: expiry, live: live).graph?.liveRun.isEmpty == true)
        let failed = await WidgetLiveTide.fetch(.stillwell(gauge), at: now, source: source)
        XCTAssertNil(failed)
    }
}

@MainActor final class LiveReadingsStoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let hour: TimeInterval = 3600

    private func run(_ minutesAgo: [Double], from base: Date? = nil, level: Double = 1) -> [LiveReading] {
        minutesAgo.map { LiveReading(time: (base ?? now).addingTimeInterval(-$0 * 60), level: level) }
    }

    func testDetailUsesCardReadingsAndOnlyRequestsMissingHistory() async {
        let cache = LiveReadingsCache()
        let gauge = LiveGauge.stillwell(.init(gauge: "A", tideStation: "B", chartDatum: "MLLW"))
        let source = ScriptedSource([.readings(run([2]), attribution: ["A"]),
                                     .readings(run([710]), attribution: ["A"]), .readings([], attribution: ["A"])])
        let card = cache.store(for: gauge, source: source, card: true)
        _ = await card.step(now: now)
        let detail = cache.store(for: gauge, source: source)
        XCTAssertEqual(detail.readings, run([2]))
        XCTAssertEqual(detail.attribution, ["A"])
        _ = await detail.step(now: now + 5)
        XCTAssertEqual(source.asked, [LiveAsk(from: now - 2 * hour, to: now),
                                      LiveAsk(from: now + 5 - 12 * hour, to: now - 2 * hour)])
        _ = await card.step(now: now + 10)
        _ = await detail.step(now: now + 15)
        XCTAssertEqual(source.asked.last, LiveAsk(from: now + 15 - 96 * hour, to: now + 5 - 12 * hour))
        XCTAssertEqual(detail.readings, run([710, 2]))
    }

    func testCardFailureDoesNotBlockDetailAndOfflineDetailDoesNotEndCard() async {
        let cache = LiveReadingsCache()
        let gauge = LiveGauge.stillwell(.init(gauge: "A", tideStation: "B", chartDatum: "MLLW"))
        let source = ScriptedSource([.failed, .none, .readings(run([0]), attribution: ["A"])])
        let card = cache.store(for: gauge, source: source, card: true)
        let detail = cache.store(for: gauge, source: source)
        _ = await card.step(now: now)
        _ = await detail.step(now: now + 1)
        XCTAssertEqual(source.asked.count, 1)
        let ended = await detail.step(now: now + 2)
        XCTAssertNil(ended)
        _ = await card.step(now: now + 602)
        XCTAssertEqual(source.asked.count, 3)
        XCTAssertEqual(card.readings, run([0]))
    }

    func testDetailWaitsForInFlightCardRequest() async {
        struct PausedSource: LiveSource {
            let started = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            func ask(_ ask: LiveAsk) async -> LiveAnswer {
                started.continuation.finish()
                for await _ in release.stream {}
                return .readings([], attribution: ["A"])
            }
        }
        let cache = LiveReadingsCache()
        let gauge = LiveGauge.stillwell(.init(gauge: "A", tideStation: "B", chartDatum: "MLLW"))
        let paused = PausedSource()
        let other = ScriptedSource([])
        let card = cache.store(for: gauge, source: paused, card: true)
        let detail = cache.store(for: gauge, source: other)
        let request = Task { await card.step(now: self.now) }
        for await _ in paused.started.stream {}
        let delay = await detail.step(now: now)
        paused.release.continuation.finish()
        _ = await request.value
        XCTAssertEqual(delay, LiveReadingsStore.spacing)
        XCTAssertTrue(other.asked.isEmpty)
        XCTAssertEqual(detail.asked, 1)
    }

    func testPermanentCHSCardFailureAlsoDelaysDetail() async {
        let cache = LiveReadingsCache()
        let gauge = LiveGauge.chs(.init(stationCode: "07120", fittedStationID: "A"))
        let source = ScriptedSource([.failed])
        let card = cache.store(for: gauge, source: source, card: true)
        _ = await card.step(now: now)
        let detail = cache.store(for: gauge, source: source)
        let wait = await detail.step(now: now + 60)
        XCTAssertEqual(wait, LivePlan.refresh - 60)
        XCTAssertEqual(source.asked.count, 1)
    }

    func testActiveGaugeKeepsRetryDeadlineAcrossEviction() async {
        let cache = LiveReadingsCache()
        let gauge = LiveGauge.chs(.init(stationCode: "07120", fittedStationID: "A"))
        let source = ScriptedSource([.retry(after: 300)])
        let detail = cache.store(for: gauge, source: source)
        _ = await detail.step(now: now)
        for i in 0..<33 {
            _ = cache.store(for: .chs(.init(stationCode: "other", fittedStationID: String(i))), source: source)
        }
        let card = cache.store(for: gauge, source: source, card: true)
        let delay = await card.step(now: now + 60)
        XCTAssertEqual(delay, 240)
        XCTAssertEqual(source.asked.count, 1)
        XCTAssertEqual(detail.asked, 1)
    }

    func testDetailFailureDelaysCardAndGapRestartsCoverage() async {
        let cache = LiveReadingsCache()
        let gauge = LiveGauge.stillwell(.init(gauge: "A", tideStation: "B", chartDatum: "MLLW"))
        let source = ScriptedSource([.failed, .readings(run([2]), attribution: ["A"]),
                                     .readings(run([0], from: now + 3 * hour), attribution: ["A"])])
        let card = cache.store(for: gauge, source: source, card: true)
        let detail = cache.store(for: gauge, source: source)
        _ = await detail.step(now: now)
        let delay = await card.step(now: now + 5)
        XCTAssertEqual(delay, 55)
        _ = await card.step(now: now + 60)
        _ = await card.step(now: now + 3 * hour)
        XCTAssertEqual(detail.readings, run([0], from: now + 3 * hour))
        _ = await detail.step(now: now + 3 * hour + 2)
        XCTAssertEqual(source.asked.last?.to, now + hour)
    }

    func testCHSDetailBackfillsFourDaysAndRespectsRetryAfterAcrossResumes() async {
        let source = ScriptedSource([
            .readings(run([720, 2]), attribution: ["CHS"]),
            .retry(after: 300),
            .readings(run([5754, 720]), attribution: ["CHS"]),
            .readings(run([0]), attribution: ["CHS"])
        ])
        let store = LiveReadingsStore(source: source, overlap: liveRefreshOverlap, scope: .chsDetail)
        _ = await store.step(now: now)
        XCTAssertEqual(source.asked.first, LiveAsk(from: now - 12 * hour, to: now))
        _ = await store.step(now: now + 2)
        _ = await store.step(now: now + 60)
        XCTAssertEqual(source.asked.count, 2)
        XCTAssertEqual(store.readings, run([720, 2]))
        _ = await store.step(now: now + 302)
        XCTAssertEqual(source.asked.last, LiveAsk(from: now + 302 - 96 * hour, to: now - 12 * hour))
        XCTAssertEqual(store.readings, run([5754, 720, 2]))
        XCTAssertEqual(store.attribution, ["CHS"])
        _ = await store.step(now: now + LivePlan.refresh)
        XCTAssertEqual(source.asked.last?.to, now + LivePlan.refresh)
        XCTAssertEqual(store.readings.first?.time, now - 720 * 60)
    }

    func testCardStoreKeepsTheLatestFreshMeasurement() async {
        let source = ScriptedSource([.readings(run([8], level: 2) + run([2], level: 3) + run([-1], level: 4),
                                                attribution: ["A"])])
        let store = LiveReadingsStore(source: source, scope: .card)
        let wait = await store.step(now: now)
        _ = await store.step(now: now.addingTimeInterval(60))
        XCTAssertEqual(source.asked, [LiveAsk(from: now.addingTimeInterval(-2 * hour), to: now)])
        XCTAssertEqual(wait, LivePlan.refresh)
        XCTAssertEqual(store.freshReading(at: now)?.level, 3)
        XCTAssertNil(store.freshReading(at: now.addingTimeInterval(hour)))
    }

    private func cannedCHS() -> ChsObservationSource {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CannedProtocol.self]
        return ChsObservationSource(gauge: .init(stationCode: "07120", fittedStationID: "test"),
                                    session: URLSession(configuration: config), pacer: IwlsPacer(interval: 0))
    }

    func testCHSRetriesTimeoutAndEmptyResponseButNotMalformedData() async {
        let source = cannedCHS()
        let ask = LiveAsk(from: now - hour, to: now)
        CannedProtocol.transportError = URLError(.timedOut)
        defer { CannedProtocol.transportError = nil; CannedProtocol.answer = nil }
        guard case .retry(let timeout) = await source.ask(ask) else { return XCTFail("expected timeout retry") }
        XCTAssertEqual(timeout, LivePlan.retry)
        CannedProtocol.transportError = nil
        CannedProtocol.answer = { _ in (200, Data()) }
        guard case .retry(let empty) = await source.ask(ask) else { return XCTFail("expected empty body retry") }
        XCTAssertEqual(empty, LivePlan.retry)
        CannedProtocol.answer = { _ in (200, Data("invalid".utf8)) }
        guard case .failed = await source.ask(ask) else { return XCTFail("malformed data should wait for refresh") }
    }

    func testCHSMeasuresTheCappedRetryDelayFromTheResponse() async {
        let store = LiveReadingsStore(source: cannedCHS(), scope: .card, isCHS: true)
        var responded = Date.distantPast
        CannedProtocol.retryAfter = "1200"
        CannedProtocol.answer = { _ in
            responded = appNow()
            return (429, Data())
        }
        defer { CannedProtocol.retryAfter = nil; CannedProtocol.answer = nil }
        let wait = await store.step()
        XCTAssertEqual(wait, IwlsFetch.maxRetryAfter)
        let remaining = await store.step(now: responded)
        XCTAssertGreaterThanOrEqual(remaining ?? 0, IwlsFetch.maxRetryAfter)
    }

    func testCHSRespectsRetryAfterAndOnlyRetriesTransientFailures() async {
        let store = LiveReadingsStore(source: cannedCHS(), scope: .card, isCHS: true)
        CannedProtocol.seen = []
        CannedProtocol.retryAfter = "300"
        CannedProtocol.status = 429
        defer { CannedProtocol.retryAfter = nil; CannedProtocol.status = 200 }
        let limited = await store.step(now: now)
        XCTAssertEqual(limited, 300)
        let resumed = await store.step(now: now + 60)
        XCTAssertEqual(resumed, 240)
        XCTAssertEqual(CannedProtocol.seen.count, 1)
        CannedProtocol.retryAfter = nil
        CannedProtocol.status = 503
        let transient = await store.step(now: now + 300)
        XCTAssertEqual(transient, LivePlan.retry)
        CannedProtocol.status = 400
        let permanent = await store.step(now: now + 300 + LivePlan.retry)
        XCTAssertEqual(permanent, LivePlan.refresh)
        XCTAssertEqual(CannedProtocol.seen.count, 3)
    }

    func testCHSRecoversAfterATransientFailureWithoutRetryingOnEveryAppearance() async {
        let source = ScriptedSource([.retry(after: LivePlan.retry), .readings(run([0], level: 2), attribution: ["CHS"])])
        let store = LiveReadingsStore(source: source, scope: .card)
        let wait = await store.step(now: now)
        XCTAssertEqual(wait, LivePlan.retry)
        _ = await store.step(now: now + 10)
        XCTAssertEqual(source.asked.count, 1)
        let next = await store.step(now: now + LivePlan.retry)
        XCTAssertEqual(store.freshReading(at: now + LivePlan.retry)?.level, 2)
        XCTAssertNil(store.freshReading(at: now + liveReadingLifetime))
        XCTAssertEqual(next, LivePlan.refresh)
        XCTAssertEqual(source.asked.last?.from, now + LivePlan.retry - 2 * hour)
    }

    func testCHSBacksOffAfterRepeatedFailuresAndSkipsRetriesForMissingGauges() async {
        let retry = LiveAnswer.retry(after: LivePlan.retry)
        let source = ScriptedSource([retry, .none] + Array(repeating: retry, count: LivePlan.retries + 1))
        let store = LiveReadingsStore(source: source, scope: .card)
        _ = await store.step(now: now - LivePlan.retry)
        let missing = await store.step(now: now)
        XCTAssertEqual(missing, LivePlan.refresh)
        for i in 0...LivePlan.retries {
            let wait = await store.step(now: now + LivePlan.refresh + Double(i) * LivePlan.retry)
            XCTAssertEqual(wait, i < LivePlan.retries ? LivePlan.retry : LivePlan.refresh)
        }
    }

    func testRestartingACardDoesNotRetryAFailedRequestEarly() async {
        let source = ScriptedSource([.failed])
        let store = LiveReadingsStore(source: source, scope: .card)
        _ = await store.step(now: now)
        let delay = await store.step(now: now.addingTimeInterval(60))
        XCTAssertEqual(source.asked.count, 1)
        XCTAssertEqual(delay, LivePlan.refresh - 60)
    }

    func testTheFirstAnswerIsShownBeforeTheBackfillIsAsked() async {
        let source = ScriptedSource([.readings(run([10, 5]), attribution: ["A"]),
                                     .readings(run([800, 795]), attribution: ["B", "A"])])
        let store = LiveReadingsStore(source: source)
        let wait = await store.step(now: now)
        XCTAssertEqual(source.asked, [LiveAsk(from: now.addingTimeInterval(-12 * hour), to: now)])
        XCTAssertEqual(store.readings.count, 2)
        XCTAssertEqual(store.attribution, ["A"])
        XCTAssertEqual(wait, LiveReadingsStore.spacing)

        // The fixture clock can stay fixed while the polling loop sleeps.
        _ = await store.step(now: now)
        XCTAssertEqual(source.asked.last?.to, now.addingTimeInterval(-12 * hour))
        XCTAssertEqual(store.readings.map(\.time), run([800, 795, 10, 5]).map(\.time))
        XCTAssertEqual(store.attribution, ["A", "B"])
    }

    func testWaitsForTheRefreshWhenThereIsNothingToAsk() async {
        let source = ScriptedSource([.readings(run([10]), attribution: ["A"]), .readings([], attribution: [])])
        let store = LiveReadingsStore(source: source)
        _ = await store.step(now: now)
        _ = await store.step(now: now + 2)
        let wait = await store.step(now: now.addingTimeInterval(60))
        XCTAssertEqual(source.asked.count, 2)
        XCTAssertEqual(wait, LivePlan.refresh - 60)
    }

    func testARefreshReplacesTheReadingsOfItsSpan() async {
        let source = ScriptedSource([.readings(run([30, 20, 10]), attribution: ["A"]),
                                     .readings([], attribution: []),
                                     .readings(run([20, 0], level: 2), attribution: ["A"])])
        let store = LiveReadingsStore(source: source, overlap: hour)
        _ = await store.step(now: now)
        _ = await store.step(now: now + 2)
        _ = await store.step(now: now.addingTimeInterval(11 * 60))
        XCTAssertEqual(source.asked.last, LiveAsk(from: now.addingTimeInterval(-hour), to: now.addingTimeInterval(11 * 60)))
        XCTAssertEqual(store.readings, run([20, 0], level: 2))
    }

    func testNoGaugeEndsTheVisitAndClearsTheStrip() async {
        let source = ScriptedSource([.readings(run([10, 5]), attribution: ["A"]), .none])
        let store = LiveReadingsStore(source: source)
        _ = await store.step(now: now)
        let wait = await store.step(now: now + 2)
        XCTAssertNil(wait)
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertTrue(store.attribution.isEmpty)
        let again = await store.step(now: now.addingTimeInterval(hour))
        XCTAssertNil(again)
        XCTAssertEqual(source.asked.count, 2)
    }

    func testAFailureIsRetriedAMinuteLaterThreeTimesThenAtTheRefreshPace() async {
        let source = ScriptedSource([.failed, .failed, .failed, .failed])
        let store = LiveReadingsStore(source: source)
        var waits: [TimeInterval?] = []
        for i in 0..<4 { waits.append(await store.step(now: now + Double(i) * LivePlan.retry)) }
        XCTAssertEqual(waits, [LivePlan.retry, LivePlan.retry, LivePlan.retry, LivePlan.refresh])
        XCTAssertEqual(source.asked.map { $0.to.timeIntervalSince($0.from) }, Array(repeating: 12 * hour, count: 4))
    }

    func testEveryRequestThatComesBackIsCountedAnsweredOrNot() async {
        let store = LiveReadingsStore(source: ScriptedSource([.failed, .readings(run([10, 5]), attribution: ["A"])]))
        _ = await store.step(now: now)
        XCTAssertEqual(store.asked, 1)
        XCTAssertEqual(store.revision, 0)
        _ = await store.step(now: now + LivePlan.retry)
        XCTAssertEqual(store.asked, 2)
        XCTAssertEqual(store.revision, 1)
    }

    func testARequestCutShortByLeavingChangesNothing() async {
        let source = ScriptedSource([.none, .readings(run([10, 5]), attribution: ["A"])])
        let store = LiveReadingsStore(source: source)
        let left = Task { @MainActor in await store.step(now: now) }
        left.cancel()
        let wait = await left.value
        XCTAssertNil(wait)
        XCTAssertEqual(store.asked, 0)
        XCTAssertEqual(store.revision, 0)
        // The visit has not ended: coming back asks again and is answered.
        _ = await store.step(now: now)
        XCTAssertEqual(store.readings.count, 2)
    }

    func testNothingOlderThanTheSpanIsKept() async {
        let source = ScriptedSource([.readings(run([10, 5]), attribution: ["A"])])
        let store = LiveReadingsStore(source: source)
        _ = await store.step(now: now)
        let gone = LiveReadingsStore(source: ScriptedSource([.readings(run([97 * 60, 10]), attribution: ["A"])]))
        _ = await gone.step(now: now)
        XCTAssertEqual(gone.readings.map(\.time), [now.addingTimeInterval(-600)])
    }
}

/// Serves one canned answer to whatever the session asks, and records the URL.
/// Unchecked, with unguarded statics: one test sets them and awaits each request before changing them.
private final class CannedProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var retryAfter: String?
    nonisolated(unsafe) static var transportError: URLError?
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var seen: [URL] = []
    nonisolated(unsafe) static var answer: ((URL) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.append(request.url!)
        if let error = Self.transportError {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let (status, body) = Self.answer?(request.url!) ?? (Self.status, Self.body)
        let headers = Self.retryAfter.map { ["Retry-After": $0] }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class StillwellSourceTests: XCTestCase {
    private let gauge = StillwellGauge(gauge: "coops/9449880", tideStation: "noaa/9449880", chartDatum: "MLLW")

    private func source() -> StillwellSource {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CannedProtocol.self]
        return StillwellSource(gauge: gauge, session: URLSession(configuration: config))
    }

    func testAGoodAnswerIsReadingsAndAnAnswerForOtherWaterIsNoGauge() async {
        let ask = LiveAsk(from: iso("2026-12-06T21:00:00Z"), to: iso("2026-12-06T21:40:00Z"))
        CannedProtocol.status = 200
        CannedProtocol.body = Data(recorded.utf8)
        CannedProtocol.seen = []
        guard case .readings(let readings, let attribution) = await source().ask(ask) else { return XCTFail("expected readings") }
        XCTAssertEqual(readings.count, 4)
        XCTAssertEqual(attribution.count, 2)
        XCTAssertEqual(CannedProtocol.seen.first?.path, "/water-levels/stations/coops/9449880/levels")

        CannedProtocol.body = Data(recorded.replacingOccurrences(of: #""frame":"gauge""#, with: #""frame":"source""#).utf8)
        guard case .none = await source().ask(ask) else { return XCTFail("a mismatch is no gauge") }
        CannedProtocol.status = 503
        guard case .failed = await source().ask(ask) else { return XCTFail("a 503 is worth asking again") }
    }
}
