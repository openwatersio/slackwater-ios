// Slackwater — GPL v3. The download queue's behaviour, mirroring the web's
// offlineSync.test.ts (proximity ordering, claim-the-head, retry) plus the two
// rules iOS adds: promotion is sticky against a later re-sort, and opening a
// failed station re-queues it.
import XCTest
import Combine
import SlackwaterIWLS
import SlackwaterKit
@testable import Slackwater

final class ChsQueueTests: XCTestCase {
    private func key(_ legacyID: String) -> String { StationSuccessors.resolve(legacyID) }

    private final class Reachability {
        @Published var online = false
    }

    @MainActor
    func testReconnectingRequestsTheDeferredGateAndKeepsTheTerminalFailure() async throws {
        let transient = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id) == nil && ChsModelStore.loadLegacyOnline($0.id) == nil
        })
        let terminal = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && $0.id != transient.id })
        let markers = savedDownloadMarkers()
        let cooldowns = UserDefaults.standard.object(forKey: ChsFitService.incompleteRetryKey)
        let reachability = Reachability()
        let service = ChsFitService(onlineStatus: reachability.$online)
        service.resetOnlineStateForTesting()
        defer {
            service.resetOnlineStateForTesting()
            restoreDownloadMarkers(markers)
            UserDefaults.standard.set(cooldowns, forKey: ChsFitService.incompleteRetryKey)
        }
        var requested: [String] { AppGroup.defaults.stringArray(forKey: AppGroup.requestedDownloadsKey) ?? [] }
        service.captureCohort(ids: [transient.id, terminal.id], heroID: transient.id)
        // Finishing a request for another week releases it while today's predictions are still missing.
        service.finishOnlineFetch(transient.id)
        service.beginOnlineFetch(transient)
        let failedAt = appNow()
        service.noteOnlineFailure(transient.id, error: "lost signal", permanent: false, at: failedAt)
        service.noteOnlineFailure(terminal.id, error: "no predictions", permanent: true, at: failedAt)
        XCTAssertEqual(service.onlineStates[transient.id], .deferred(failedAt.addingTimeInterval(ChsQueue.backoff(attempts: 1))))
        XCTAssertFalse(requested.contains(transient.id))

        let reconnected = expectation(description: "reconnection releases the retry backoff")
        let observation = service.$onlineStates.first { $0[transient.id] == .idle }
            .sink { _ in reconnected.fulfill() }
        defer { observation.cancel() }
        reachability.online = true
        await fulfillment(of: [reconnected], timeout: 2)
        XCTAssertTrue(requested.contains(transient.id), "the uncovered gate needs a new download request")
        XCTAssertEqual(service.onlineStates[terminal.id], .failed("no predictions"))
        XCTAssertFalse(requested.contains(terminal.id))
    }

    @MainActor
    func testLocationUpdatesDoNotRememberAPermanentlyFailedAutomaticGate() throws {
        let markers = savedDownloadMarkers()
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting(); restoreDownloadMarkers(markers) }
        service.setAllCurrents(false)
        service.accept(.inView)
        service.prioritize(lat: 48.4235, lon: -123.3705, favorites: [])
        service.captureCohort(ids: [key("chs-tillicum-bridge")], heroID: "failed-automatic")
        service.noteOnlineFailure(key("chs-tillicum-bridge"), error: "no predictions", permanent: true)
        service.prioritize(lat: 48.4235, lon: -123.3705, favorites: [])
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.requestedDownloadsKey)?.contains(key("chs-tillicum-bridge")) == true,
                       "a location tick must not remember a terminal failure for relaunch")
    }

    @MainActor
    func testBulkSelectionDoesNotTakeOwnershipOfEarlierAutomaticDownloads() {
        let markers = savedDownloadMarkers()
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting(); restoreDownloadMarkers(markers) }
        service.accept(.inView)
        service.setAllCurrents(false)
        service.prioritize(lat: 49.1344, lon: -123.8171, favorites: [])
        service.captureCohort(ids: [key("chs-johnstone-strait-central")], heroID: "earlier-automatic")
        service.prioritize(lat: 44.65, lon: -63.57, favorites: [])
        service.captureCohort(ids: [key("chs-halifax")], heroID: "later-automatic")
        XCTAssertNotNil(service.queue.job(key("chs-johnstone-strait-central")))
        service.setAllCurrents(true)
        service.setAllCurrents(false)
        XCTAssertNotNil(service.queue.job(key("chs-johnstone-strait-central")), "unchecking bulk work must keep the earlier automatic download")
    }

    private func storedPort(recipe: String?) throws -> ChsStationInfo {
        let port = try XCTUnwrap(ChsStationInfo.all.first {
            ChsModelStore.load($0.id) == nil && ChsModelStore.loadTidePreview($0.id) == nil
        })
        try ChsModelStore.save(ChsModel(
            stationID: port.id, iwlsID: "test", iwlsName: "Test", fittedAt: t0, fitStartMs: 0, fitEndMs: 1,
            recipe: recipe, offset: 1, rms: 0.01, constituents: [Con(name: "M2", amplitude: 1, phase: 0)]))
        return port
    }

    @MainActor
    func testAnOutdatedTideFitKeepsShowingWhileItWaitsForAnother() throws {
        for recipe in [nil, "bb3c78ac6991"] {
            let markers = savedDownloadMarkers()
            let port = try storedPort(recipe: recipe)
            defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: ChsModelStore.url(port.id)) }
            let service = ChsFitService()
            defer { service.resetOnlineStateForTesting() }
            guard case .fitted = service.state(port.id) else { return XCTFail("the old fit must stay on screen") }
            XCTAssertEqual(service.queue.status(port.id), .ready, "a working port must not read as waiting for a download")
            XCTAssertTrue(service.queue.job(port.id)?.outdated == true, "the port must be fitted again")
        }
    }

    @MainActor
    func testAnOutdatedGateFitKeepsShowingWhileItWaitsForAnother() throws {
        let markers = savedDownloadMarkers()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isBounded })
        try? FileManager.default.removeItem(at: ChsModelStore.url(gate.id, suffix: "-current"))
        try ChsModelStore.saveCurrent(ChsModel(
            stationID: gate.id, iwlsID: "test", iwlsName: "Test", fittedAt: t0, fitStartMs: 0, fitEndMs: 1,
            fitDays: gate.fitDays, recipe: "bb3c78ac6991", floodDirection: 45, ebbDirection: 225,
            offset: 0, rms: 0.01, constituents: [Con(name: "M2", amplitude: 1, phase: 0)]))
        defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: ChsModelStore.url(gate.id, suffix: "-current")) }
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        guard case .fitted = service.currentState(gate.id) else { return XCTFail("the old fit must stay on screen") }
        XCTAssertEqual(service.queue.status(gate.id), .ready)
        XCTAssertTrue(service.queue.job(gate.id)?.outdated == true, "the gate must be fitted again")
        XCTAssertEqual(service.slackBound(gate), gate.slackBoundMinutes.map { $0 + 5 })
        let other = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isBounded && $0.id != gate.id })
        XCTAssertEqual(service.slackBound(other), other.slackBoundMinutes)
        XCTAssertFalse(service.isProvisional(gate.id))
    }

    private func samples(from start: Date, days: Int, without gap: Range<Int> = 0..<0, value: (Double) -> Double) -> [ChsSample] {
        (0...days * 96).filter { !gap.contains($0 / 96) }.map {
            let t = start.timeIntervalSince1970 + Double($0) * 900
            return ChsSample(t: t * 1000, v: value(t))
        }
    }

    func testOnlyAWholeWindowCounts() {
        let end = t0.addingTimeInterval(60 * 86_400)
        func covers(_ s: [ChsSample]) -> Bool { ChsFitService.coversWindow(s, start: t0, end: end, sampleMinutes: 15) }
        let all = samples(from: t0, days: 60) { _ in 1 }
        XCTAssertTrue(covers(all))
        XCTAssertTrue(covers(all.enumerated().filter { $0.offset % 20 != 7 }.map(\.element)), "scattered gaps don't matter")
        XCTAssertFalse(covers(samples(from: t0, days: 60, without: 0..<2) { _ in 1 }), "missing at the start")
        XCTAssertFalse(covers(samples(from: t0, days: 60, without: 30..<32) { _ in 1 }), "missing in the middle")
        XCTAssertFalse(covers(samples(from: t0, days: 60, without: 58..<61) { _ in 1 }), "missing at the end")
        XCTAssertFalse(covers(all.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)), "thin throughout")
        XCTAssertFalse(covers([]))
    }

    @MainActor
    func testARefitFromMissingWeeksNeverReplacesAWorkingFit() async throws {
        let markers = savedDownloadMarkers()
        let port = try storedPort(recipe: "bb3c78ac6991")
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isBounded })
        try ChsModelStore.saveCurrent(ChsModel(
            stationID: gate.id, iwlsID: "test", iwlsName: "Test", fittedAt: t0, fitStartMs: 0, fitEndMs: 1,
            fitDays: gate.fitDays, recipe: "bb3c78ac6991", floodDirection: 45, ebbDirection: 225,
            offset: 0, rms: 0.01, constituents: [Con(name: "M2", amplitude: 1, phase: 0)]))
        defer {
            restoreDownloadMarkers(markers)
            try? FileManager.default.removeItem(at: ChsModelStore.url(port.id))
            try? FileManager.default.removeItem(at: ChsModelStore.url(gate.id, suffix: "-current"))
        }
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        func assertWaits(_ message: String, _ work: () async throws -> Void) async {
            do { try await work(); XCTFail(message) } catch { XCTAssertFalse(ChsError.isPermanent(error), "it must be tried again: \(error)") }
        }

        let tideEnd = t0.addingTimeInterval(ChsFitService.tideFitDays * 86_400)
        let days = Int(ChsFitService.tideFitDays)
        let height: (Double) -> Double = { 3 + sin($0 / 7_115) }
        await assertWaits("a port") {
            try service.requireFullWindow(self.samples(from: self.t0, days: days, without: 14..<28, value: height),
                                          for: port.id, name: port.name, start: self.t0, end: tideEnd, sampleMinutes: 15)
        }
        try service.requireFullWindow(samples(from: t0, days: days, value: height),
                                      for: port.id, name: port.name, start: t0, end: tideEnd, sampleMinutes: 15)

        let gateEnd = t0.addingTimeInterval(210 * 86_400)
        let station = IwlsStation(id: "test", officialName: "Test", latitude: 0, longitude: 0, timeSeries: [], code: nil)
        let speeds = samples(from: t0, days: 210) { 2 * abs(sin($0 / 7_115)) }
        let bearing: (Double) -> Double = { sin($0 / 7_115) >= 0 ? 45 : 225 }
        func fit(_ dirs: [ChsSample], for gate: ChsCurrentGateInfo) async throws -> ChsModel {
            try await service.model(gate: gate, station: station, flood: 45, ebb: 225, start: self.t0, end: gateEnd,
                                    fitDays: gate.fitDays, speeds: speeds, dirs: dirs, fitter: ChsFitter())
        }
        let partial = samples(from: t0, days: 210, without: 70..<84, value: bearing)
        await assertWaits("a gate whose directions are missing") { _ = try await fit(partial, for: gate) }
        let full = try await fit(samples(from: t0, days: 210, value: bearing), for: gate)
        XCTAssertEqual(full.recipe, ChsCurrentFit.stamp)
        let other = try XCTUnwrap(ChsCurrentGateInfo.all.first { !$0.isOnline && $0.id != gate.id && service.currentRecords[$0.id] == nil })
        _ = try await fit(partial, for: other)
    }

    @MainActor
    func testAWatchTakesAnEarlierFullFitOverA60DayAnswerOnly() throws {
        let markers = savedDownloadMarkers()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.offersProvisional))
        let job = ChsJob(id: gate.id, name: gate.name, region: gate.region, isCurrent: true,
                         latitude: gate.latitude, longitude: gate.longitude, fitDays: gate.fitDays)
        let url = ChsModelStore.url(gate.id, suffix: "-current")
        defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: url) }
        func model(days: Double, recipe: String = ChsCurrentFit.stamp) -> ChsModel {
            ChsModel(stationID: gate.id, iwlsID: "test", iwlsName: "Test", fittedAt: t0, fitStartMs: 0, fitEndMs: 1,
                     fitDays: days, recipe: recipe, floodDirection: 45, ebbDirection: 225,
                     offset: 0, rms: 0.01, constituents: [Con(name: "M2", amplitude: 1, phase: 0)])
        }
        let earlier = model(days: gate.fitDays, recipe: "bb3c78ac6991")
        for (days, taken) in [(60.0, true), (gate.fitDays, false)] {
            try ChsModelStore.saveCurrent(model(days: days))
            let service = ChsFitService()
            defer { service.resetOnlineStateForTesting() }
            XCTAssertEqual(service.improves(earlier, for: job), taken, "holding \(days) days")
            XCTAssertTrue(service.improves(model(days: gate.fitDays), for: job))
        }
        try FileManager.default.removeItem(at: url)
        let empty = ChsFitService()
        defer { empty.resetOnlineStateForTesting() }
        XCTAssertTrue(empty.improves(earlier, for: job))
    }

    @MainActor
    func testACurrentTideFitIsNotDownloadedAgain() throws {
        let markers = savedDownloadMarkers()
        let port = try storedPort(recipe: ChsModel.tideRecipe)
        defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: ChsModelStore.url(port.id)) }
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        XCTAssertEqual(service.queue.status(port.id), .ready)
        XCTAssertTrue(service.queue.job(port.id)?.outdated == false)
    }

    func testRefitsWaitForEveryDownloadAndSurviveNarrowing() {
        func job(_ id: String, _ status: ChsJobStatus, outdated: Bool = false) -> ChsJob {
            var job = ChsJob(id: id, name: id, region: "", isCurrent: false, latitude: 48, longitude: -123, fitDays: 60)
            job.status = status; job.outdated = outdated
            return job
        }
        var queue = ChsQueue([job("old", .ready, outdated: true), job("new", .pending), job("done", .ready)])
        XCTAssertEqual(queue.nextPending(previewedIDs: [])?.id, "new", "an outdated port must not pass a port with nothing")
        XCTAssertEqual(queue.nextRefit()?.id, "old")
        XCTAssertEqual(queue.ready, 2)
        XCTAssertFalse(queue.retainDownloads([]))
        XCTAssertEqual(queue.jobs.map(\.id), ["old", "done"], "narrowing keeps completed downloads, outdated or not")
        queue.setOutdated("old", false)
        XCTAssertNil(queue.nextRefit())
    }

    func testAnInterruptedRefitGoesBackToReadyNotToDownloading() {
        func job(_ id: String, outdated: Bool) -> ChsJob {
            var job = ChsJob(id: id, name: id, region: "", isCurrent: false, latitude: 48, longitude: -123, fitDays: 60)
            job.status = .downloading; job.outdated = outdated
            return job
        }
        var queue = ChsQueue([job("refit", outdated: true), job("new", outdated: false)])
        XCTAssertTrue(queue.interrupt("refit"))
        XCTAssertEqual(queue.status("refit"), .ready)
        XCTAssertEqual(queue.nextRefit()?.id, "refit", "it must be tried again")
        XCTAssertFalse(queue.interrupt("new"))
        XCTAssertEqual(queue.status("new"), .pending)
    }

    func testAFailedRefitWaitsAloneAndStaysReady() {
        func job(_ id: String) -> ChsJob {
            var job = ChsJob(id: id, name: id, region: "", isCurrent: false, latitude: 48, longitude: -123, fitDays: 60)
            job.status = .ready; job.outdated = true
            return job
        }
        var queue = ChsQueue([job("a"), job("b")])
        queue.deferRefit("a", at: t0)
        XCTAssertEqual(queue.status("a"), .ready)
        XCTAssertEqual(queue.nextRefit(at: t0)?.id, "b", "one station's failure must not stop the others")
        queue.setOutdated("b", false)
        XCTAssertNil(queue.nextRefit(at: t0))
        XCTAssertEqual(queue.earliestRetry(after: t0), t0.addingTimeInterval(ChsQueue.backoff(attempts: 1)))
        queue.clearBackoffs()
        XCTAssertEqual(queue.nextRefit(at: t0)?.id, "a", "a reconnection tries again at once")
    }

    @MainActor
    func testAnOnlineGateDownloadHoldsRefits() throws {
        let markers = savedDownloadMarkers()
        let port = try storedPort(recipe: nil)
        defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: ChsModelStore.url(port.id)) }
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        let fetch = Task<ChsOnlineWindow, Error> { throw CancellationError() }
        service.setOnlineFetch(fetch, for: "chs-test")
        XCTAssertNil(service.nextRefit(constrained: false))
        XCTAssertThrowsError(try service.yieldRefit(port.id, constrained: false))
        service.setOnlineFetch(nil, for: "chs-test")
        XCTAssertNotNil(service.nextRefit(constrained: false))
    }

    @MainActor
    func testARefitYieldsToAWaitingDownload() throws {
        let markers = savedDownloadMarkers()
        let port = try storedPort(recipe: nil)
        defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: ChsModelStore.url(port.id)) }
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        XCTAssertNoThrow(try service.yieldRefit(port.id, constrained: false))
        XCTAssertThrowsError(try service.yieldRefit(port.id, constrained: true), "Low Data Mode stops a running refit")
        let empty = try XCTUnwrap(ChsStationInfo.all.first { service.queue.job($0.id) == nil && ChsModelStore.load($0.id) == nil })
        service.promote(empty.id)
        XCTAssertThrowsError(try service.yieldRefit(port.id, constrained: false), "a waiting download comes first")
        XCTAssertNoThrow(try service.yieldRefit(empty.id, constrained: true), "a first download never yields")
    }

    @MainActor
    func testLowDataModeSkipsRefits() throws {
        let markers = savedDownloadMarkers()
        let port = try storedPort(recipe: nil)
        defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: ChsModelStore.url(port.id)) }
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        XCTAssertNil(service.nextRefit(constrained: true))
        XCTAssertNotNil(service.nextRefit(constrained: false))
    }

    @MainActor
    func testACancelledPortKeepsItsOutdatedFitWithoutDownloading() throws {
        let markers = savedDownloadMarkers()
        let port = try storedPort(recipe: nil)
        defer { restoreDownloadMarkers(markers); try? FileManager.default.removeItem(at: ChsModelStore.url(port.id)) }
        AppGroup.defaults.set([port.id], forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.removeObject(forKey: AppGroup.requestedDownloadsKey)
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        guard case .fitted = service.state(port.id) else { return XCTFail("cancelling must not hide a usable fit") }
        XCTAssertTrue(service.queue.job(port.id)?.outdated == false, "a cancelled download must not restart by itself")
    }

    /// The whole loop, over the real client and chunk cache. Every week but the
    /// newest is already cached, so each run makes at most two paced requests.
    @MainActor
    func testARefitSurvivesInterruptionFailureAndAGapBeforeItLands() async throws {
        let markers = savedDownloadMarkers()
        let port = try XCTUnwrap(ChsStationInfo.all.first {
            $0.stationCode != nil && ChsModelStore.load($0.id) == nil && ChsModelStore.loadTidePreview($0.id) == nil
        })
        let iwlsID = "refit-loop-test", cache = IwlsFetcher.chunkCache
        try ChsModelStore.save(ChsModel(
            stationID: port.id, iwlsID: iwlsID, iwlsName: "Test", fittedAt: t0, fitStartMs: 0, fitEndMs: 1,
            recipe: "bb3c78ac6991", offset: 1, rms: 0.01, constituents: [Con(name: "M2", amplitude: 1, phase: 0)]))
        defer {
            restoreDownloadMarkers(markers)
            RefitURLProtocol.answer = nil
            cache.purge(iwlsID, includingEmpty: true)
            try? FileManager.default.removeItem(at: ChsModelStore.url(port.id))
        }
        AppGroup.defaults.removeObject(forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.removeObject(forKey: AppGroup.requestedDownloadsKey)

        let end = IwlsFetch.localMidnight(now: appNow(), timeZone: port.tz)
        let plan = ChsFitService.chunkPlan(days: ChsFitService.tideFitDays, end: end)
        let height: (Double) -> Double = { 3 + sin($0 / 7_115) }
        func seed(gapIn gapped: Int?) async throws {
            cache.purge(iwlsID, includingEmpty: true)
            for (index, week) in plan.enumerated() where index > 0 {
                let samples = samples(from: week.start, days: 7, without: index == gapped ? 2..<5 : 0..<0, value: height)
                _ = try await cache.samples("wlp", stationID: iwlsID, chunk: week, grid: IwlsFetcher.grid(for: "wlp")) { samples }
            }
        }
        let stations = try JSONEncoder().encode([IwlsStation(
            id: iwlsID, officialName: "Test", latitude: port.latitude, longitude: port.longitude,
            timeSeries: [.init(code: "wlp")], code: port.stationCode)])
        let iso = ISO8601DateFormatter()
        let newest = samples(from: plan[0].start, days: 7, value: height).filter { $0.t <= plan[0].end.timeIntervalSince1970 * 1000 }
        let water = try JSONSerialization.data(withJSONObject: newest.map {
            ["eventDate": iso.string(from: Date(timeIntervalSince1970: $0.t / 1000)), "value": $0.v]
        })
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefitURLProtocol.self]
        let session = URLSession(configuration: config)

        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        var job: ChsJob? { service.queue.job(port.id) }
        func assertKeepsItsFit(_ when: String) {
            XCTAssertEqual(job?.status, .ready, when)
            XCTAssertTrue(job?.outdated == true, when)
            XCTAssertEqual(ChsModelStore.load(port.id)?.recipe, "bb3c78ac6991", when)
        }

        // An online gate's download starts while the port's first request is out.
        try await seed(gapIn: 4)
        let download = Task<ChsOnlineWindow, Error> { throw CancellationError() }
        let asked = expectation(description: "the refit reached IWLS")
        asked.assertForOverFulfill = false
        let held = DispatchSemaphore(value: 0)
        RefitURLProtocol.answer = { _ in
            asked.fulfill()
            held.wait()
            held.signal()  // One release opens it for every later request.
            return stations
        }
        let interrupted = Task { await service.run(testSession: session) }
        await fulfillment(of: [asked], timeout: 30)
        service.setOnlineFetch(download, for: "chs-test")
        held.signal()
        await interrupted.value
        assertKeepsItsFit("a waiting download")
        XCTAssertNil(job?.retryAfter, "an interruption is not a failure")
        service.setOnlineFetch(nil, for: "chs-test")

        RefitURLProtocol.answer = { _ in throw URLError(.secureConnectionFailed) }
        await service.run(testSession: session)
        assertKeepsItsFit("a failed request")
        let backoff = try XCTUnwrap(job?.retryAfter).timeIntervalSince(appNow())
        XCTAssertLessThanOrEqual(backoff, ChsQueue.backoff(attempts: 1))

        service.retryNow()
        RefitURLProtocol.answer = { $0.path.hasSuffix("/data") ? water : stations }
        await service.run(testSession: session)
        assertKeepsItsFit("a week with a gap")
        XCTAssertNotNil(job?.retryAfter, "a refit that fell short is tried again")

        service.retryNow()
        try await seed(gapIn: nil)
        await service.run(testSession: session)
        XCTAssertEqual(job?.status, .ready)
        XCTAssertTrue(job?.outdated == false, "a landed refit is done")
        XCTAssertEqual(ChsModelStore.load(port.id)?.recipe, ChsModel.tideRecipe)
    }

    func testNewerCacheClearsStaleIncompleteCooldown() {
        let failure = t0
        let due = failure.addingTimeInterval(86_400)
        XCTAssertFalse(onlineCacheChangedAfterFailure(modified: nil, retryAfter: due))
        XCTAssertFalse(onlineCacheChangedAfterFailure(modified: failure, retryAfter: due))
        XCTAssertTrue(onlineCacheChangedAfterFailure(modified: failure.addingTimeInterval(5), retryAfter: due))
    }

    func testLegacyRefreshOnlyWhenCurrentVectorIsMissing() {
        let today = dayLocal(t0, TimeZone(secondsFromGMT: 0)!)
        let span = Timeline.window(anchor: today)
        func window(start: Date, end: Date, vector: Bool) -> ChsOnlineWindow {
            ChsOnlineWindow(axisOnly: vector, stationID: "test", iwlsName: "Test", timezone: "UTC", fetchedAt: today,
                            start: start, end: end, floodDirection: 0, ebbDirection: 180,
                            times: [start.timeIntervalSince1970, end.timeIntervalSince1970], speeds: [1, -1])
        }
        let legacy = ChsOnlineStore(stationID: "test", blocks: [window(start: span.start, end: span.end, vector: false)])
        let vector = ChsOnlineStore(stationID: "test", blocks: [window(start: span.start, end: span.end, vector: true)])
        let expired = ChsOnlineStore(stationID: "test", blocks: [window(start: span.start.addingTimeInterval(-86_400), end: today.addingTimeInterval(-1), vector: false)])
        XCTAssertTrue(legacyOnlineNeedsRefresh(vector: nil, legacy: legacy, today: today))
        XCTAssertFalse(legacyOnlineNeedsRefresh(vector: vector, legacy: legacy, today: today))
        XCTAssertFalse(legacyOnlineNeedsRefresh(vector: nil, legacy: expired, today: today))
    }

    @MainActor
    func testDeselectingLegacyGateStaysDeselectedAfterRestart() async throws {
        let markers = savedDownloadMarkers()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id) == nil && ChsModelStore.loadLegacyOnline($0.id) == nil
        })
        let today = todayLocal(gate.tz)
        let span = Timeline.window(anchor: today)
        let legacy = ChsOnlineWindow(stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone, fetchedAt: today,
                                     start: span.start, end: span.end, floodDirection: 0, ebbDirection: 180,
                                     times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1])
        defer {
            restoreDownloadMarkers(markers)
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        try ChsModelStore.saveOnline(legacy, retainingFrom: span.start)
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        service.accept(.inView)
        service.setAllCurrents(true)
        service.setAllCurrents(false)
        XCTAssertTrue(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(gate.id) == true)
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        restarted.prioritize(lat: -89, lon: 0, favorites: [])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(restarted.isFetchingOnline(gate.id))
        XCTAssertTrue(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(gate.id) == true)
    }

    @MainActor
    func testCompletedOnlineRequestsDoNotBecomeRefreshSubscriptions() throws {
        let markers = savedDownloadMarkers()
        let service = ChsFitService()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil })
        defer {
            service.resetOnlineStateForTesting()
            restoreDownloadMarkers(markers)
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        let span = Timeline.window(anchor: todayLocal(gate.tz))
        try ChsModelStore.saveOnline(ChsOnlineWindow(axisOnly: true,
            stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone, fetchedAt: appNow(),
            start: span.start, end: span.end, floodDirection: 45, ebbDirection: 225,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]))
        service.finishOnlineFetch(gate.id)
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.requestedDownloadsKey)?.contains(gate.id) == true)
        service.retainOnline(gate)
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.requestedDownloadsKey)?.contains(gate.id) == true,
                       "viewing complete cached predictions must not subscribe to future downloads")
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        service.noteOnlineFailure(gate.id, error: "unavailable", permanent: true)
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.requestedDownloadsKey)?.contains(gate.id) == true,
                       "a terminal failure must not restart itself on every launch")
    }

    @MainActor
    func testUncheckingRadiiDoesNotRestartUnseenOnlineDownloads() {
        let markers = savedDownloadMarkers()
        let service = ChsFitService()
        let oldTier = service.tier, oldCurrents = service.allCurrentsSelected
        defer {
            service.accept(oldTier)
            service.setAllCurrents(oldCurrents)
            service.resetOnlineStateForTesting()
            restoreDownloadMarkers(markers)
        }
        service.resetOnlineStateForTesting()
        service.setAllCurrents(false)
        service.prioritize(lat: 48.4235, lon: -123.3705, favorites: [])
        service.captureCohort(ids: [key("chs-victoria"), key("chs-tillicum-bridge")], heroID: "online-radius-test")
        service.accept(.everything)
        XCTAssertTrue(service.isFetchingOnline(key("chs-gabriola-passage")))
        service.accept(.nearby)
        XCTAssertFalse(service.isFetchingOnline(key("chs-gabriola-passage")))
        service.accept(.inView)
        XCTAssertFalse(service.isFetchingOnline(key("chs-gabriola-passage")), "unchecking 25 km must not restore an unseen gate 82 km away")
        XCTAssertTrue(service.isFetchingOnline(key("chs-tillicum-bridge")), "the online gate shown on the list remains automatic")
    }

    @MainActor
    func testDeselectingAllCurrentsDoesNotCancelTidesFromAnEarlierFix() {
        let markers = savedDownloadMarkers()
        let service = ChsFitService()
        let oldTier = service.tier, oldCurrents = service.allCurrentsSelected
        defer {
            service.accept(oldTier)
            service.setAllCurrents(oldCurrents)
            service.resetOnlineStateForTesting()
            restoreDownloadMarkers(markers)
        }
        service.prioritize(lat: 48.4235, lon: -123.3705, favorites: [])
        service.accept(.everything)
        service.setAllCurrents(true)
        XCTAssertNotNil(service.queue.job(key("chs-nanaimo-harbour")))
        service.prioritize(lat: 44.65, lon: -63.57, favorites: [])
        service.setAllCurrents(false)
        XCTAssertNotNil(service.queue.job(key("chs-nanaimo-harbour")), "the current-only choice must not cancel tide work")
    }

    private var downloadPreferenceKeys: [String] {
        [AppGroup.answeredDownloadAreasKey, AppGroup.downloadTierKey, AppGroup.downloadAllCurrentsKey,
         AppGroup.cancelledDownloadsKey, AppGroup.requestedDownloadsKey]
    }

    @MainActor
    func testDownloadAnswersSurviveTravelAndRelaunch() {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        AppGroup.defaults.removeObject(forKey: AppGroup.answeredDownloadAreasKey)
        AppGroup.defaults.set(DownloadTier.inView.rawValue, forKey: AppGroup.downloadTierKey)
        let victoria = key("chs-victoria"), halifax = key("chs-halifax")
        let service = ChsFitService()
        service.captureCohort(ids: [victoria], heroID: victoria)
        XCTAssertFalse(service.suppressDownloadOffer(nearestID: victoria, authorized: true))
        service.recordDownloadAnswer(nearestID: victoria)
        service.captureCohort(ids: [halifax], heroID: halifax)
        XCTAssertFalse(service.suppressDownloadOffer(nearestID: halifax, authorized: true))
        service.accept(.nearby, nearestID: halifax)
        XCTAssertTrue(service.suppressDownloadOffer(nearestID: halifax, authorized: true))
        service.captureCohort(ids: [victoria], heroID: victoria)
        XCTAssertTrue(service.suppressDownloadOffer(nearestID: victoria, authorized: true))

        let relaunched = ChsFitService()
        for id in [halifax, victoria] {
            relaunched.captureCohort(ids: [id, key("chs-nanaimo-harbour")], heroID: id)
            XCTAssertTrue(relaunched.suppressDownloadOffer(nearestID: id, authorized: true))
        }
    }

    @MainActor
    func testFirstFixRestoresRemappedAnswerWithoutOfferingWhileLocating() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let victoria = key("chs-victoria")
        AppGroup.defaults.set(["chs-victoria", victoria], forKey: AppGroup.answeredDownloadAreasKey)
        let service = ChsFitService()
        XCTAssertEqual(AppGroup.defaults.stringArray(forKey: AppGroup.answeredDownloadAreasKey), [victoria])
        let ranked = [try XCTUnwrap(StationItem.byId[victoria])]
        func context(hasFix: Bool) -> DownloadListContext {
            let groups = ListGroups(heroIds: hasFix ? [victoria] : [], favoriteIds: [],
                                    recentIds: [victoria], rankedIds: [victoria], nearCount: 5)
            return DownloadListContext(groups: groups, ranked: ranked, hasFix: hasFix)
        }
        let before = context(hasFix: false), after = context(hasFix: true)
        XCTAssertEqual(before.ids, after.ids)
        XCTAssertNotEqual(before, after)
        XCTAssertNil(before.nearestID)
        XCTAssertEqual(after.nearestID, victoria)
        service.captureCohort(ids: before.ids, heroID: before.heroID)
        XCTAssertTrue(service.suppressDownloadOffer(nearestID: before.nearestID, authorized: true))
        XCTAssertFalse(service.suppressDownloadOffer(nearestID: nil, authorized: false))
        service.recordDownloadAnswer(nearestID: nil)
        XCTAssertTrue(service.suppressDownloadOffer(nearestID: nil, authorized: false))
        service.captureCohort(ids: after.ids, heroID: after.heroID)
        XCTAssertTrue(service.suppressDownloadOffer(nearestID: after.nearestID, authorized: true))
        XCTAssertFalse(service.suppressDownloadOffer(nearestID: key("chs-halifax"), authorized: true))
    }

    @MainActor
    func testNamesakeChangesDisplayButNotDownloadArea() {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        AppGroup.defaults.removeObject(forKey: AppGroup.answeredDownloadAreasKey)
        let service = ChsFitService()
        let bc = key("chs-victoria"), pei = "chs/01715"
        let ranked = StationItem.rankedByDistance(StationItem.all, lat: 48.424, lon: -123.371)
        let places = StationGroups(ranked: ranked, chosen: [pei])
        let groups = ListGroups(heroIds: [places.shown(bc)], favoriteIds: [], recentIds: [],
                                rankedIds: places.shownIds, nearCount: 4)
        let context = DownloadListContext(groups: groups, ranked: ranked, hasFix: true)
        XCTAssertEqual(context.heroID, pei)
        XCTAssertEqual(context.nearestID, bc)
        service.captureCohort(ids: context.ids, heroID: context.heroID)
        service.recordDownloadAnswer(nearestID: context.nearestID)
        service.captureCohort(ids: [bc], heroID: bc)
        XCTAssertTrue(service.suppressDownloadOffer(nearestID: bc, authorized: true))
        XCTAssertFalse(service.suppressDownloadOffer(nearestID: pei, authorized: true))
    }

    @MainActor
    func testNarrowingWithOnlyBundledRowsDoesNotAnswerForPreviousArea() {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        AppGroup.defaults.removeObject(forKey: AppGroup.answeredDownloadAreasKey)
        AppGroup.defaults.set(DownloadTier.everything.rawValue, forKey: AppGroup.downloadTierKey)
        let service = ChsFitService()
        let victoria = key("chs-victoria"), fridayHarbor = "noaa/9449880"
        service.captureCohort(ids: [victoria], heroID: victoria)
        XCTAssertFalse(service.cohort.ids.isEmpty)
        service.captureCohort(ids: [fridayHarbor], heroID: fridayHarbor)
        XCTAssertTrue(service.cohort.ids.isEmpty)
        XCTAssertFalse(service.suppressDownloadOffer(nearestID: fridayHarbor, authorized: true))
        service.accept(.nearby, nearestID: fridayHarbor)
        XCTAssertTrue(service.suppressDownloadOffer(nearestID: fridayHarbor, authorized: true))
        let relaunched = ChsFitService()
        XCTAssertTrue(relaunched.suppressDownloadOffer(nearestID: fridayHarbor, authorized: true))
        XCTAssertFalse(relaunched.suppressDownloadOffer(nearestID: victoria, authorized: true))
    }

    @MainActor
    private func savedDownloadMarkers() -> [String: Any] {
        Dictionary(uniqueKeysWithValues: downloadPreferenceKeys.compactMap { key in
            AppGroup.defaults.object(forKey: key).map { (key, $0) }
        })
    }

    @MainActor
    private func restoreDownloadMarkers(_ markers: [String: Any]) {
        for key in downloadPreferenceKeys { AppGroup.defaults.set(markers[key], forKey: key) }
    }

    @MainActor
    func testNarrowingChoicesRemovesOnlyUnselectedDownloads() throws {
        let markers = savedDownloadMarkers()
        let service = ChsFitService()
        let oldTier = service.tier, oldCurrents = service.allCurrentsSelected
        defer {
            service.accept(oldTier)
            service.setAllCurrents(oldCurrents)
            service.resetOnlineStateForTesting()
            restoreDownloadMarkers(markers)
        }
        service.accept(.inView)
        service.setAllCurrents(false)
        service.prioritize(lat: 48.4235, lon: -123.3705, favorites: [])
        service.captureCohort(ids: [key("chs-victoria")], heroID: key("chs-victoria"))
        service.accept(.everything)
        XCTAssertNotNil(service.queue.job(key("chs-nanaimo-harbour")))
        service.accept(.nearby)
        XCTAssertNil(service.queue.job(key("chs-nanaimo-harbour")))
        XCTAssertNotNil(service.queue.job(key("chs-victoria")))
        XCTAssertTrue(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(key("chs-nanaimo-harbour")) == true)
        service.accept(.everything)
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(key("chs-nanaimo-harbour")) == true)
        service.accept(.nearby)

        service.setAllCurrents(true)
        XCTAssertNotNil(service.queue.job(key("chs-blackney-passage")))
        service.accept(.inView)
        XCTAssertNotNil(service.queue.job(key("chs-blackney-passage")), "all currents still selects this gate")
        service.setAllCurrents(false)
        XCTAssertNil(service.queue.job(key("chs-blackney-passage")))
        XCTAssertNotNil(service.queue.job(key("chs-victoria")))
        XCTAssertEqual(AppGroup.defaults.string(forKey: AppGroup.downloadTierKey), "inView")
        XCTAssertFalse(AppGroup.defaults.bool(forKey: AppGroup.downloadAllCurrentsKey))
    }

    @MainActor
    func testDeselectingAllCurrentsKeepsTheRadiusAndExplicitOnlineRequests() throws {
        let markers = savedDownloadMarkers()
        let service = ChsFitService()
        let oldTier = service.tier, oldCurrents = service.allCurrentsSelected
        service.resetOnlineStateForTesting()
        defer {
            service.accept(oldTier)
            service.setAllCurrents(oldCurrents)
            service.resetOnlineStateForTesting()
            restoreDownloadMarkers(markers)
        }
        service.prioritize(lat: 48.4235, lon: -123.3705, favorites: [])
        service.accept(.everything)
        service.setAllCurrents(true)
        let far = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && distanceKm($0.latitude, $0.longitude, 48.4235, -123.3705) > 150
        })
        let local = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && distanceKm($0.latitude, $0.longitude, 48.4235, -123.3705) < 150
        })
        XCTAssertTrue(service.isFetchingOnline(far.id))
        service.noteOnlineFailure(far.id, error: "offline", permanent: false)
        service.setAllCurrents(false)
        XCTAssertFalse(service.isFetchingOnline(far.id))
        XCTAssertEqual(service.onlineState(far.id), .idle, "deselection clears its retry state")
        XCTAssertTrue(service.isFetchingOnline(local.id), "the selected radius still includes local currents")

        service.setAllCurrents(true)
        XCTAssertTrue(service.prepareOnlineUpdate(far))
        service.setAllCurrents(false)
        XCTAssertTrue(service.isFetchingOnline(far.id), "an explicit request survives bulk deselection")
    }

    func testNarrowingDownloadsKeepsReadySelectedOpenedAndFavoriteJobs() {
        var q = ChsQueue([job("selected", 0, 0), job("ready", 0, 0),
                          job("opened", 0, 0), job("favorite", 0, 0),
                          job("excluded", 0, 0), job("retry", 0, 0)])
        q.set("ready", .ready)
        q.promote("opened")
        q.prefer(["favorite"])
        q.set("excluded", .downloading)
        q.deferRetry("retry", error: "offline", at: t0)

        XCTAssertTrue(q.retainDownloads(Set(["selected"])), "an excluded active job needs cancellation")
        XCTAssertEqual(Set(q.jobs.map(\.id)), Set(["selected", "ready", "opened", "favorite"]))
        XCTAssertNil(q.earliestRetry(after: t0))
        XCTAssertEqual(q.nextPending()?.id, "opened")
        XCTAssertFalse(q.retainDownloads(Set(["selected"])), "unchanged work needs no cancellation")
    }

    func testNarrowingDownloadsDoesNotInterruptARetainedActiveJob() {
        var q = queue()
        q.set("near", .downloading)
        XCTAssertFalse(q.retainDownloads(Set(["near"])))
        XCTAssertEqual(q.jobs.map(\.id), ["near"])
        XCTAssertEqual(q.status("near"), .downloading)
    }

    func testIdleOnlineDownloadsOnlyStayActiveWhenQueuedOrOffline() {
        XCTAssertFalse(ChsFitService.onlineDownloadIsActive(.idle, queued: false, covered: false, online: true))
        XCTAssertTrue(ChsFitService.onlineDownloadIsActive(.idle, queued: true, covered: false, online: true))
        XCTAssertTrue(ChsFitService.onlineDownloadIsActive(.idle, queued: false, covered: false, online: false))
        XCTAssertFalse(ChsFitService.onlineDownloadIsActive(.idle, queued: false, covered: true, online: false))
        XCTAssertTrue(ChsFitService.onlineDownloadIsActive(.deferred(t0), queued: false, covered: false, online: true))
        XCTAssertFalse(ChsFitService.onlineDownloadIsActive(.deferred(t0), queued: false, covered: true, online: true),
                       "a covered gate gets at most its one quiet refresh, so nothing waits on its backoff")
        XCTAssertTrue(ChsFitService.onlineDownloadIsActive(.fetching, queued: false, covered: false, online: true))
        XCTAssertFalse(ChsFitService.onlineDownloadIsActive(.fetching, queued: false, covered: true, online: true),
                       "the daily refresh of a station that already works starts no background task")
    }

    @MainActor
    func testIncompleteOnlinePredictionsStopAfterThreeAttempts() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        for _ in 0..<2 {
            service.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3, at: t0)
            if case .deferred = service.onlineState(gate.id, at: t0) {} else { XCTFail("Should retry incomplete predictions") }
        }
        service.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3, at: t0)
        XCTAssertEqual(service.onlineState(gate.id, at: t0), .failed("Incomplete predictions"))
        XCTAssertEqual(service.onlineState(gate.id, at: t0.addingTimeInterval(86_401)), .idle,
                       "A later refresh must be able to recover when predictions are repaired")
        XCTAssertTrue(service.prepareOnlineUpdate(gate), "Manual retry must remain available")
    }

    @MainActor
    func testTransientFailuresDoNotUseTheIncompleteRetryBudget() throws {
        let service = ChsFitService()
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        for _ in 0..<2 { service.noteOnlineFailure(gate.id, error: "offline", permanent: false, at: t0) }
        for _ in 0..<2 {
            service.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3, at: t0)
            if case .deferred = service.onlineState(gate.id, at: t0) {} else { XCTFail("Incomplete responses get their own retries") }
        }
        service.noteOnlineFailure(gate.id, error: "offline again", permanent: false, at: t0)
        service.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3, at: t0)
        XCTAssertTrue(service.onlineCooldownActive(gate.id, at: t0))
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        XCTAssertFalse(service.onlineCooldownActive(gate.id, at: t0), "A manual retry clears the cooldown")
    }

    @MainActor
    func testDifferentWeekSaveDoesNotClearTodaysCooldownAfterRestart() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil })
        let today = todayLocal(gate.tz), span = Timeline.window(anchor: today.addingTimeInterval(60 * 86_400))
        defer {
            UserDefaults.standard.removeObject(forKey: "slackwater.onlineIncompleteRetryAfter")
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        let due = Date.now.addingTimeInterval(3600)
        UserDefaults.standard.set([gate.id: due], forKey: "slackwater.onlineIncompleteRetryAfter")
        try ChsModelStore.saveOnline(ChsOnlineWindow(axisOnly: true, stationID: gate.id, iwlsName: gate.name,
            timezone: gate.timezone, fetchedAt: .now, start: span.start, end: span.end, floodDirection: 0, ebbDirection: 180,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]), retainingFrom: span.start)
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        XCTAssertTrue(restarted.onlineCooldownActive(gate.id))
    }

    @MainActor
    func testIncompleteRetryDeadlineSurvivesServiceRestart() throws {
        let original = ChsFitService()
        original.resetOnlineStateForTesting()
        defer { original.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        let now = Date.now
        for _ in 0..<3 {
            original.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3, at: now)
        }
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        if case .failed = restarted.onlineState(gate.id, at: now) {} else {
            XCTFail("Relaunch must retain the incomplete-prediction cooldown")
        }
        XCTAssertEqual(restarted.onlineState(gate.id, at: now.addingTimeInterval(86_401)), .idle)
    }

    @MainActor
    func testOpeningCancelledGateResumesItsRefresh() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        AppGroup.defaults.set([gate.id], forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.set(false, forKey: AppGroup.downloadAllCurrentsKey)
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        service.refreshOnline(gate)
        XCTAssertTrue(service.isFetchingOnline(gate.id))
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(gate.id) == true)
    }

    @MainActor
    func testCancelledGateResumesWhenItEntersNearbyTier() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        AppGroup.defaults.set([gate.id], forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.set(false, forKey: AppGroup.downloadAllCurrentsKey)
        AppGroup.defaults.set(DownloadTier.nearby.rawValue, forKey: AppGroup.downloadTierKey)
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        service.prioritize(lat: -89, lon: 0, favorites: [])
        XCTAssertFalse(service.isFetchingOnline(gate.id))
        service.prioritize(lat: gate.latitude, lon: gate.longitude, favorites: [])
        XCTAssertTrue(service.isFetchingOnline(gate.id))
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(gate.id) == true)
    }

    @MainActor
    func testVisibleCancelledGateResumesItsDownload() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        AppGroup.defaults.set([gate.id], forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.set(false, forKey: AppGroup.downloadAllCurrentsKey)
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        service.captureCohort(ids: [gate.id], heroID: gate.id)
        XCTAssertTrue(service.isFetchingOnline(gate.id))
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(gate.id) == true)
    }

    @MainActor
    func testFavoritedCancelledGateResumesItsDownload() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        AppGroup.defaults.set([gate.id], forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.set(false, forKey: AppGroup.downloadAllCurrentsKey)
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        service.prioritizeFavorites([gate.id], after: nil)
        XCTAssertTrue(service.isFetchingOnline(gate.id))
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(gate.id) == true)
    }

    @MainActor
    func testAllCurrentsSelectionSurvivesOlderAppReselection() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        AppGroup.defaults.set([gate.id], forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.set(true, forKey: AppGroup.downloadAllCurrentsKey)
        let service = ChsFitService()
        defer { service.resetOnlineStateForTesting() }
        XCTAssertFalse(AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey)?.contains(gate.id) == true)
    }

    @MainActor
    func testIncompleteOtherDayDoesNotResetTodaysRetryCount() throws {
        let service = ChsFitService()
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        for _ in 0..<2 {
            service.noteOnlineFailure(gate.id, error: "Incomplete", permanent: false, maxAttempts: 3)
        }
        service.noteOnlineRefreshFailure(gate.id, preserveIncompleteAttempts: true)
        service.noteOnlineFailure(gate.id, error: "Incomplete", permanent: false, maxAttempts: 3)
        XCTAssertTrue(service.onlineCooldownActive(gate.id))
    }

    @MainActor
    func testIncompleteOtherDayKeepsAnUncoveredRequestedDownload() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let service = ChsFitService()
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil })
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        service.noteOnlineRefreshFailure(gate.id)
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        XCTAssertTrue(restarted.isFetchingOnline(gate.id))
    }

    @MainActor
    func testRequestedIncompleteDownloadRemainsRequestedAfterRestart() throws {
        let markers = savedDownloadMarkers()
        defer { restoreDownloadMarkers(markers) }
        let service = ChsFitService()
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil })
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        for _ in 0..<3 {
            service.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3)
        }
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        XCTAssertTrue(restarted.isFetchingOnline(gate.id))
    }

    @MainActor
    func testRestartedIncompleteRetryResumesWhenDeadlineExpires() async throws {
        let original = ChsFitService()
        original.resetOnlineStateForTesting()
        defer { original.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        XCTAssertTrue(original.prepareOnlineUpdate(gate))
        let failure = Date.now.addingTimeInterval(-86_397)
        for _ in 0..<3 {
            original.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3, at: failure)
        }
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        if case .failed = restarted.onlineStates[gate.id] {} else { XCTFail("Cooldown must be restored before the timer starts") }
        restarted.resumeForBackground()
        for _ in 0..<60 where restarted.onlineStates[gate.id] != .idle {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(restarted.onlineStates[gate.id], .idle)
        XCTAssertNil(UserDefaults.standard.dictionary(forKey: "slackwater.onlineIncompleteRetryAfter")?[gate.id])
        let nextLaunch = ChsFitService()
        defer { nextLaunch.resetOnlineStateForTesting() }
        XCTAssertEqual(nextLaunch.onlineState(gate.id), .idle)
    }

    @MainActor
    func testRetryNowClearsSavedIncompleteDeadline() throws {
        let service = ChsFitService()
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        for _ in 0..<3 {
            service.noteOnlineFailure(gate.id, error: "Incomplete predictions", permanent: false, maxAttempts: 3)
        }
        service.retryNow()
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        XCTAssertEqual(restarted.onlineState(gate.id), .idle)
    }

    @MainActor
    func testImplausiblyDistantSavedRetryDoesNotBlockAStation() throws {
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        let key = "slackwater.onlineIncompleteRetryAfter"
        UserDefaults.standard.set([gate.id: Date.now.addingTimeInterval(365 * 86_400)], forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        XCTAssertEqual(restarted.onlineState(gate.id), .idle)
    }

    @MainActor
    func testManualOnlineUpdateResetsRetryBackoff() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        for _ in 0..<3 {
            service.noteOnlineFailure(gate.id, error: "offline", permanent: false, at: t0)
        }
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        service.noteOnlineFailure(gate.id, error: "offline", permanent: false, at: t0)
        XCTAssertEqual(service.onlineState(gate.id, at: t0),
                       .deferred(t0.addingTimeInterval(ChsQueue.backoff(attempts: 1))))
    }

    @MainActor
    func testManualOnlineUpdateCancelsThePreviousRetryTimer() async throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        let dueNow = Date.now.addingTimeInterval(-ChsQueue.backoff(attempts: 1))
        service.noteOnlineFailure(gate.id, error: "offline", permanent: false, at: dueNow)
        let retry = service.onlineStates[gate.id]
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(service.onlineStates[gate.id], retry,
                       "preparation must cancel the timer even before a new fetch begins")
        service.beginOnlineFetch(gate)
        XCTAssertFalse(service.prepareOnlineUpdate(gate), "an active fetch must not be reset")
        XCTAssertEqual(service.onlineState(gate.id), .fetching,
                       "the old timer must not reset an in-flight manual update to idle")
    }

    @MainActor
    func testPreparingManualUpdateDoesNotReleaseAPendingWeekRetry() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        service.noteOnlineFailure(gate.id, error: "offline", permanent: false)
        var states: [ChsFitService.OnlineFetchState] = []
        let subscription = service.$onlineStates.sink { values in
            if let state = values[gate.id] { states.append(state) }
        }
        defer { subscription.cancel() }
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        service.beginOnlineFetch(gate)
        XCTAssertFalse(states.contains(.idle),
                       "An idle transition releases the detail's pending-week retry before the manual fetch starts")
        XCTAssertEqual(states.last, .fetching)
    }

    @MainActor
    func testEveryOnlineFetchCancelsThePreviousRetryTimer() async throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        let dueNow = Date.now.addingTimeInterval(-ChsQueue.backoff(attempts: 1))
        service.noteOnlineFailure(gate.id, error: "offline", permanent: false, at: dueNow)
        service.beginOnlineFetch(gate)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(service.onlineState(gate.id), .fetching,
                       "A retry through any caller must cancel the old timer before it starts fetching")
    }

    @MainActor
    func testAnExpiredWindowNobodyFetchesIsOutsideTheCount() throws {
        let service = ChsFitService.shared
        try XCTSkipIf(service.allCurrentsSelected, "every online gate is fetched when all currents are selected")
        service.resetOnlineStateForTesting()
        let unwritten = ChsCurrentGateInfo.all.filter { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil }
        try XCTSkipIf(unwritten.count < 2, "needs two online gates with nothing on disk")
        let (fetched, stale) = (unwritten[0], unwritten[1])
        defer {
            service.resetOnlineStateForTesting()
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(stale.id))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = stale.tz
        let span = Timeline.window(anchor: calendar.date(byAdding: .day, value: -60, to: todayLocal(stale.tz))!)
        try ChsModelStore.saveOnline(ChsOnlineWindow(axisOnly: true,
            stationID: stale.id, iwlsName: stale.name, timezone: stale.timezone, fetchedAt: appNow(),
            start: span.start, end: span.end, floodDirection: 45, ebbDirection: 225,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]))
        service.beginOnlineFetch(fetched)
        let count = service.onlineDownloads
        XCTAssertEqual(count.total, 1, "a window nothing will refresh would hold the count short of done for good")
        XCTAssertEqual(count.ready, 0)
    }

    @MainActor
    func testAnIdleGateIsNotQueuedWhileTheLoopRuns() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        let wasRunning = service.onlineRunningForTesting
        defer {
            service.onlineRunningForTesting = wasRunning
            service.resetOnlineStateForTesting()
        }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id)?.block(covering: todayLocal($0.tz)) == nil
        })
        service.beginOnlineFetch(gate)
        service.finishOnlineFetch(gate.id)
        service.onlineRunningForTesting = true
        XCTAssertFalse(service.onlineDownloads.inFlight,
                       "a gate outside the queue must not read as downloading because another one is")
        XCTAssertNil(service.onlinePosition(gate.id))
    }

    @MainActor
    func testATappedGateStaysQueuedUntilItsFetchStarts() async throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id)?.block(covering: todayLocal($0.tz)) == nil
        })
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        let ran = expectation(description: "the work ran")
        ChsFitService.startOnlineWork(for: gate) { ran.fulfill() }
        XCTAssertTrue(service.onlineDownloads.inFlight,
                      "the turn before the tap's fetch starts must not read as no work")
        XCTAssertEqual(service.onlinePosition(gate.id), 1)
        await fulfillment(of: [ran], timeout: 5)
        XCTAssertFalse(service.onlineDownloads.inFlight, "the hold must end with the work")
        XCTAssertNil(service.onlinePosition(gate.id))
    }

    @MainActor
    func testAGateStaysQueuedBetweenAnotherWeeksFetchAndTodays() async throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id)?.block(covering: todayLocal($0.tz)) == nil
        })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gate.tz
        let future = calendar.date(byAdding: .day, value: 60, to: todayLocal(gate.tz))!
        let week = onlineWindow(gate, anchor: future)
        var between: (inFlight: Bool, position: Int?)?
        _ = try await ChsFitService.fetchOnlineUpdate(for: gate, from: future) { anchor in
            if anchor == future {
                service.beginOnlineFetch(gate)
                service.finishOnlineFetch(gate.id)
                between = (service.onlineDownloads.inFlight, service.onlinePosition(gate.id))
            }
            return week
        }
        XCTAssertEqual(between?.inFlight, true,
                       "the gate must not read as no work before its follow-up fetch for today")
        XCTAssertEqual(between?.position, 1)
        XCTAssertFalse(service.onlineDownloads.inFlight, "the hold must end with the update")
    }

    @MainActor
    func testRetryingAFailedGateCountsAsWorkBeforeItsFetchStarts() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id)?.block(covering: todayLocal($0.tz)) == nil
        })
        service.noteOnlineFailure(gate.id, error: "no data", permanent: true)
        XCTAssertTrue(service.prepareOnlineUpdate(gate))
        XCTAssertFalse(service.onlineDownloads.inFlight)
        service.holdOnline(gate)
        XCTAssertEqual(service.onlineState(gate.id), .failed("no data"),
                       "preparing keeps the old state until the fetch starts")
        XCTAssertTrue(service.onlineDownloads.inFlight,
                      "a retry about to start must not read as no work")
    }

    @MainActor
    func testAHeldGateLeavesThePrefetchQueueUntilItsLastRelease() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gates = Array(ChsCurrentGateInfo.all.filter(\.isOnline).prefix(2))
        try XCTSkipIf(gates.count < 2, "needs two online gates")
        service.onlinePendingForTesting = gates
        service.holdOnline(gates[0])
        service.holdOnline(gates[0])
        XCTAssertEqual(service.onlinePendingForTesting.map(\.id), [gates[1].id],
                       "the loop must not fetch today's week ahead of the caller's own fetch")
        service.noteOnlineFailure(gates[0].id, error: "no data", permanent: true)
        service.releaseOnline(gates[0].id)
        XCTAssertEqual(service.onlinePendingForTesting.map(\.id), [gates[1].id])
        service.releaseOnline(gates[0].id)
        XCTAssertEqual(service.onlinePendingForTesting.map(\.id), [gates[1].id, gates[0].id],
                       "a failed fetch for another week must not strand the queue's fetch for today")
    }

    @MainActor
    func testThePrefetchSkipsAHeldGateAndItsReleaseQueuesIt() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gates = Array(ChsCurrentGateInfo.all.filter(\.isOnline).prefix(2))
        try XCTSkipIf(gates.count < 2, "needs two online gates")
        service.holdOnline(gates[0])
        XCTAssertEqual(service.onlineGatesDue(gates).map(\.id), [gates[1].id],
                       "the loop must not fetch today's week ahead of the caller's own fetch")
        service.releaseOnline(gates[0].id)
        XCTAssertEqual(service.onlinePendingForTesting.map(\.id), [gates[0].id],
                       "a prefetch skipped during the hold must still happen")
    }

    @MainActor
    func testADeferredGateIsLeftToItsRetryTimerAfterItsHold() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        service.onlinePendingForTesting = [gate]
        service.holdOnline(gate)
        service.noteOnlineFailure(gate.id, error: "offline", permanent: false)
        service.releaseOnline(gate.id)
        XCTAssertEqual(service.onlinePendingForTesting.map(\.id), [],
                       "queueing it now would skip its backoff")
    }

    func testIncompleteOtherDayDoesNotUseTodayRetryBudget() {
        let tz = TimeZone(secondsFromGMT: 0)!
        let today = dayLocal(t0, tz)
        XCTAssertTrue(incompleteOnlineRequestIsForToday(anchor: nil, today: today, tz: tz))
        XCTAssertTrue(incompleteOnlineRequestIsForToday(anchor: today.addingTimeInterval(3600), today: today, tz: tz))
        XCTAssertFalse(incompleteOnlineRequestIsForToday(anchor: today.addingTimeInterval(86_400), today: today, tz: tz))
    }

    @MainActor
    func testIncompleteCooldownPreventsRequeueAfterHold() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        service.onlinePendingForTesting = [gate]
        service.holdOnline(gate)
        for _ in 0..<3 { service.noteOnlineFailure(gate.id, error: "incomplete", permanent: false, maxAttempts: 3) }
        XCTAssertTrue(service.onlineCooldownActive(gate.id))
        service.releaseOnline(gate.id)
        XCTAssertTrue(service.onlinePendingForTesting.isEmpty)
    }

    @MainActor
    func testAGateThatWasNotQueuedStaysOutAfterItsHold() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        service.holdOnline(gate)
        service.releaseOnline(gate.id)
        XCTAssertEqual(service.onlinePendingForTesting.map(\.id), [])
    }

    @MainActor
    func testAHeldGateCoveredForTodayIsNotQueued() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id) == nil
        })
        defer { try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id)) }
        try ChsModelStore.saveOnline(onlineWindow(gate, anchor: todayLocal(gate.tz)))
        service.holdOnline(gate)
        XCTAssertNil(service.onlinePosition(gate.id),
                     "a hold outlives its last fetch by a turn; a covered gate must not read as queued then")
    }

    @MainActor
    func testAnUndecodableOnlineFileIsDecodedOnceUntilItChanges() throws {
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id) == nil
        })
        let url = ChsModelStore.onlineUrl(gate.id)
        defer { try? FileManager.default.removeItem(at: url) }
        let span = Timeline.window(anchor: todayLocal(gate.tz))
        try ChsModelStore.saveOnline(ChsOnlineWindow(axisOnly: true,
            stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone, fetchedAt: appNow(),
            start: span.start, end: span.end, floodDirection: 45, ebbDirection: 225,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]))
        let valid = try Data(contentsOf: url)
        var broken = valid
        broken[0] = UInt8(ascii: "x")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let fm = FileManager.default
        try broken.write(to: url)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        XCTAssertNil(ChsModelStore.loadOnline(gate.id))
        // Same size and date: only a cached failure can still answer nil.
        try valid.write(to: url)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        XCTAssertNil(ChsModelStore.loadOnline(gate.id), "a failed decode must be cached, not retried per call")
        try fm.setAttributes([.modificationDate: stamp.addingTimeInterval(1)], ofItemAtPath: url.path)
        XCTAssertNotNil(ChsModelStore.loadOnline(gate.id), "a changed file must be decoded again")
    }

    @MainActor
    func testAnUnreadableOnlineFileIsReadAgainOnceItOpens() throws {
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id) == nil
        })
        let url = ChsModelStore.onlineUrl(gate.id)
        let fm = FileManager.default
        defer {
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            try? fm.removeItem(at: url)
        }
        let span = Timeline.window(anchor: todayLocal(gate.tz))
        try ChsModelStore.saveOnline(ChsOnlineWindow(axisOnly: true,
            stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone, fetchedAt: appNow(),
            start: span.start, end: span.end, floodDirection: 45, ebbDirection: 225,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]))
        let stamp = Date(timeIntervalSince1970: 1_700_100_000)
        try fm.setAttributes([.modificationDate: stamp, .posixPermissions: 0], ofItemAtPath: url.path)
        try XCTSkipIf(fm.isReadableFile(atPath: url.path), "the runner can read a 000 file")
        XCTAssertNil(ChsModelStore.loadOnline(gate.id))
        // Readable again with the same date and size, as after first unlock.
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertNotNil(ChsModelStore.loadOnline(gate.id), "a failed read must not be cached as no window")
    }

    @MainActor
    /// Refreshes run daily while online, so one for a station that already
    /// covers today must not raise the strip or a background task each time.
    func testARefreshOfACoveredStationIsQuiet() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id) == nil
        })
        defer {
            service.resetOnlineStateForTesting()
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        let span = Timeline.window(anchor: todayLocal(gate.tz))
        try ChsModelStore.saveOnline(ChsOnlineWindow(axisOnly: true,
            stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone, fetchedAt: appNow(),
            start: span.start, end: span.end, floodDirection: 45, ebbDirection: 225,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]))
        XCTAssertNotNil(ChsModelStore.loadOnline(gate.id)?.block(covering: todayLocal(gate.tz)))
        service.beginOnlineFetch(gate)
        let count = service.onlineDownloads
        XCTAssertFalse(count.active)
        XCTAssertFalse(count.inFlight)
        XCTAssertEqual(count.ready, count.total, "a station mid-refresh still works, so it stays ready")
    }

    /// One automatic try a day for a station that still works, and a failure
    /// of that try neither shows nor retries.
    @MainActor
    func testLegacyRefreshWaitsForLowDataModeToEnd() throws {
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil && ChsModelStore.loadLegacyOnline($0.id) == nil })
        let service = ChsFitService()
        service.resetOnlineStateForTesting()
        defer {
            service.resetOnlineStateForTesting()
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        let today = todayLocal(gate.tz), span = Timeline.window(anchor: today)
        try ChsModelStore.saveOnline(ChsOnlineWindow(stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone,
            fetchedAt: appNow(), start: span.start, end: span.end, floodDirection: 0, ebbDirection: 180,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]))
        XCTAssertFalse(service.onlineRefreshDue(gate, constrained: true))
        XCTAssertTrue(service.onlineRefreshDue(gate, constrained: false))
    }

    @MainActor
    func testRecentDirectionlessDownloadDoesNotRetryAfterRestart() throws {
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil })
        let service = ChsFitService()
        service.resetOnlineStateForTesting()
        defer {
            service.resetOnlineStateForTesting()
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        let today = todayLocal(gate.tz)
        let start = Timeline.window(anchor: today).start
        let end = today.addingTimeInterval(60 * 86_400)
        try ChsModelStore.saveOnline(ChsOnlineWindow(stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone,
            fetchedAt: appNow(), start: start, end: end, floodDirection: 0, ebbDirection: 180,
            times: [start.timeIntervalSince1970, end.timeIntervalSince1970], speeds: [0, 0],
            magnitudes: [1, 1], directions: [nil, nil]))
        XCTAssertFalse(service.onlineRefreshDue(gate))
        let restarted = ChsFitService()
        defer { restarted.resetOnlineStateForTesting() }
        XCTAssertFalse(restarted.onlineRefreshDue(gate))
    }

    @MainActor
    func testDirectionlessDownloadRetriesEvenWhenItCoversTheMonth() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil })
        defer {
            service.resetOnlineStateForTesting()
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        let today = todayLocal(gate.tz)
        let start = Timeline.window(anchor: today).start
        let end = today.addingTimeInterval(60 * 86_400)
        try ChsModelStore.saveOnline(ChsOnlineWindow(stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone,
            fetchedAt: today.addingTimeInterval(-86_400), start: start, end: end, floodDirection: 0, ebbDirection: 180,
            times: [start.timeIntervalSince1970, today.timeIntervalSince1970, end.timeIntervalSince1970], speeds: [0, 0, 0],
            magnitudes: [1, 1, 1], directions: [nil, nil, nil]))
        XCTAssertTrue(service.onlineRefreshDue(gate))
        service.markOnlineRefresh(gate)
        XCTAssertFalse(service.onlineRefreshDue(gate))
    }

    @MainActor
    func testPartiallyMissingBearingsRetryEvenWhenTheyCoverTheMonth() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline && ChsModelStore.loadOnline($0.id) == nil })
        defer {
            service.resetOnlineStateForTesting()
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        let today = todayLocal(gate.tz)
        let start = Timeline.window(anchor: today).start
        let end = today.addingTimeInterval(60 * 86_400)
        try ChsModelStore.saveOnline(ChsOnlineWindow(stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone,
            fetchedAt: today.addingTimeInterval(-86_400), start: start, end: end, floodDirection: 0, ebbDirection: 180,
            times: [start.timeIntervalSince1970, today.timeIntervalSince1970, end.timeIntervalSince1970], speeds: [1, 0, 1],
            magnitudes: [1, 1, 1], directions: [0, nil, 0]))
        XCTAssertTrue(service.onlineRefreshDue(gate))
        service.markOnlineRefresh(gate)
        XCTAssertFalse(service.onlineRefreshDue(gate))
    }

    @MainActor
    func testACoveredStationRefreshesOnceADayAndFailsQuietly() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id) == nil
        })
        defer {
            service.resetOnlineStateForTesting()
            try? FileManager.default.removeItem(at: ChsModelStore.onlineUrl(gate.id))
        }
        XCTAssertTrue(service.onlineRefreshDue(gate), "a station with nothing stored downloads")
        let span = Timeline.window(anchor: todayLocal(gate.tz))
        try ChsModelStore.saveOnline(ChsOnlineWindow(axisOnly: true,
            stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone, fetchedAt: appNow(),
            start: span.start, end: span.end, floodDirection: 45, ebbDirection: 225,
            times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970], speeds: [1, -1]))
        XCTAssertTrue(service.onlineRefreshDue(gate), "a week left of a month is due")
        service.markOnlineRefresh(gate)
        XCTAssertFalse(service.onlineRefreshDue(gate), "once a day")
        service.beginOnlineFetch(gate)
        service.noteOnlineRefreshFailure(gate.id)
        XCTAssertEqual(service.onlineState(gate.id), .idle, "no amber line and no retry countdown")
        XCTAssertFalse(service.onlineRefreshDue(gate), "the failure waits for tomorrow")
    }

    @MainActor
    func testBackgroundProgressIncludesOnlineOnlyWork() throws {
        let service = ChsFitService.shared
        service.resetOnlineStateForTesting()
        defer { service.resetOnlineStateForTesting() }
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first {
            $0.isOnline && ChsModelStore.loadOnline($0.id)?.block(covering: todayLocal($0.tz)) == nil
        })
        service.beginOnlineFetch(gate)
        service.setOnlineProgress(gate.id, done: 1, total: 2)
        let progress = service.onlineDownloads
        XCTAssertEqual(progress.total, 1)
        XCTAssertEqual(progress.ready, 0)
        XCTAssertTrue(progress.active, "online-only work must keep the background task alive")
        XCTAssertEqual(progress.requestsCompleted, progress.requestsRemaining)
        service.noteOnlineFailure(gate.id, error: "no predictions", permanent: true)
        XCTAssertFalse(service.onlineDownloads.active, "a terminal failure must not hold the task open")
    }

    @MainActor
    func testStationProgressUsesAZeroToTenScale() {
        var station = job("a", 48.4, -123.3)
        XCTAssertEqual(station.downloadProgress, 0)
        station.total = 20
        for (done, expected) in [(-1, 0.0), (8, 4.0), (20, 10.0), (21, 10.0)] {
            station.done = done
            XCTAssertEqual(station.downloadProgress, expected)
            ChsFitService.shared.setOnlineProgress(station.id, done: done, total: station.total)
            XCTAssertEqual(ChsFitService.shared.onlineProgress[station.id], expected)
        }
        station.total = 0
        station.status = .ready
        XCTAssertEqual(station.downloadProgress, 10)
        ChsFitService.shared.resetOnlineStateForTesting()
    }

    func testQueueProgressWeightsStationsByPlannedRequests() {
        var tide = job("tide", 48.4, -123.3)
        tide.status = .ready
        var current = ChsJob(id: "current", name: "Current", region: "BC", isCurrent: true,
                             latitude: 48.5, longitude: -123.4, fitDays: 60,
                             status: .downloading)
        current.done = 10
        current.total = 21

        let progress = ChsQueue([tide, current]).requestProgress
        XCTAssertEqual(progress.completed, 20)
        XCTAssertEqual(progress.total, 31)
    }

    func testOnlyNamedCausesArePermanent() {
        XCTAssert(ChsError.isPermanent(ChsError.permanent("no IWLS station serves wlp")))
        XCTAssertFalse(ChsError.isPermanent(ChsError.transient("HTTP 503")))
        XCTAssertFalse(ChsError.isPermanent(URLError(.timedOut)))
        XCTAssertFalse(ChsError.isPermanent(NSError(domain: NSPOSIXErrorDomain, code: 54)))
        XCTAssertFalse(ChsError.isPermanent(DecodingError.dataCorrupted(
            .init(codingPath: [], debugDescription: "IWLS served nonsense"))))
    }

    func testServiceKeepsAReadableFailureReason() {
        XCTAssertEqual(ChsFitService.reason(ChsError.permanent("no station")), "no station")
        XCTAssertEqual(ChsFitService.reason(ChsError.transient("HTTP 503")), "HTTP 503")
        XCTAssertEqual(ChsFitService.reason(ChsError.networkDisabled), "no connection")
    }

    func testDownloadPriorityOrdersActivityThenUrgency() {
        let states: [(String, ManagedDownloadState, Int?)] = [
            ("permanent", .permanent, nil),
            ("valid-20", .available, 20),
            ("expired", .expired, 0),
            ("not-downloaded", .notDownloaded, nil),
            ("queued", .queued, nil),
            ("valid-5", .available, 5),
            ("failed", .failed, nil),
            ("expiring", .available, 2),
            ("downloading", .downloading, nil),
        ]

        XCTAssertEqual(states.enumerated().sorted {
            let left = downloadSortRank($0.element.1, remainingDays: $0.element.2)
            let right = downloadSortRank($1.element.1, remainingDays: $1.element.2)
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element.0),
        ["downloading", "queued", "expired", "not-downloaded", "failed", "expiring",
         "valid-5", "valid-20", "permanent"])
    }

    func testRowStatusSaysWhatIsHappening() {
        var q = ChsQueue([job("a", 48.4, -123.3)])
        XCTAssertEqual(rowStatus(q.job("a")!, online: true, at: t0), "Waiting")
        XCTAssertEqual(rowStatus(q.job("a")!, online: false, at: t0), "Queued")

        q.set("a", .downloading)
        q.setProgress("a", done: 12, total: 31)
        XCTAssertEqual(rowStatus(q.job("a")!, online: true, at: t0), "Downloading…")

        q.deferRetry("a", error: "dropped", at: t0)
        XCTAssertEqual(rowStatus(q.job("a")!, online: true, at: t0), "Retrying in 1 min")

        q.set("a", .failed)
        q.note("a", error: "IWLS serves no wlp here")
        XCTAssertEqual(rowStatus(q.job("a")!, online: true, at: t0),
                       "Download failed")

        q.set("a", .ready)
        XCTAssertEqual(rowStatus(q.job("a")!, online: true, at: t0), "Available offline")
    }

    func testRetryingSortsWithQueuedWork() {
        XCTAssertEqual(downloadSortRank(.retrying, remainingDays: nil),
                       downloadSortRank(.queued, remainingDays: nil))
        XCTAssertLessThan(downloadSortRank(.retrying, remainingDays: nil),
                          downloadSortRank(.failed, remainingDays: nil))
    }

    func testRetryingCardStatusReadsAsWorkInProgress() {
        let status = CardStatus.retrying
        XCTAssertEqual(status.label, "Retrying")
        XCTAssertEqual(status.tint, SN.foam.opacity(0.85))
        XCTAssert(status.showsPlaceholder)
        XCTAssert(status.accessibilityLabel.contains("on its own"))
    }

    func testOnlineGateCardUsesTheServiceFetchState() {
        XCTAssertEqual(onlineGateStatus(nil, online: true, state: .fetching), .downloading)
        XCTAssertEqual(onlineGateStatus(nil, online: true,
                                        state: .deferred(t0.addingTimeInterval(60))), .retrying)
        XCTAssertEqual(onlineGateStatus(nil, online: true, state: .failed("no data")), .failed)
    }
    func testADownloadThatLosesItsSignalSaysOffline() {
        var q = ChsQueue([job("a", 48.4, -123.3)])
        q.set("a", .downloading)
        XCTAssertEqual(cardStatus(q.job("a"), online: true, now: t0), .downloading)
        XCTAssertEqual(cardStatus(q.job("a"), online: false, now: t0), .offline)
        XCTAssertEqual(rowStatus(q.job("a")!, online: false, at: t0), "Queued")
        q.set("a", .failed)
        XCTAssertEqual(cardStatus(q.job("a"), online: false, now: t0), .failed)
    }

    private func job(_ id: String, _ lat: Double, _ lon: Double,
                     current: Bool = false, days: Double = 60) -> ChsJob {
        ChsJob(id: id, name: id, region: "test", isCurrent: current,
               latitude: lat, longitude: lon, fitDays: days)
    }

    /// Victoria-ish origin, and three stations at increasing distance.
    private func queue() -> ChsQueue {
        ChsQueue([job("far", 50.5, -126.9), job("near", 48.43, -123.37), job("mid", 49.3, -123.1)])
    }

    private let t0 = Date(timeIntervalSince1970: 1_760_000_000)

    /// The span a fetch for `anchor` would store, with two samples.
    private func onlineWindow(_ gate: ChsCurrentGateInfo, anchor: Date) -> ChsOnlineWindow {
        let span = Timeline.window(anchor: anchor)
        return ChsOnlineWindow(axisOnly: true, stationID: gate.id, iwlsName: gate.name, timezone: gate.timezone,
                               fetchedAt: appNow(), start: span.start, end: span.end,
                               floodDirection: 45, ebbDirection: 225,
                               times: [span.start.timeIntervalSince1970, span.end.timeIntervalSince1970],
                               speeds: [1, -1])
    }

    func testADeferredJobIsSkippedUntilItsClockRunsOut() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        q.set("near", .downloading)
        q.deferRetry("near", error: "HTTP 503", at: t0)

        XCTAssertEqual(q.job("near")?.status, .pending)
        XCTAssertEqual(q.job("near")?.attempts, 1)
        XCTAssertEqual(q.job("near")?.lastError, "HTTP 503")
        XCTAssertEqual(q.nextPending(at: t0)?.id, "mid")
        XCTAssertEqual(q.nextPending(at: t0.addingTimeInterval(61))?.id, "near")
        XCTAssertEqual(q.deferred(at: t0), 1)
        XCTAssertEqual(q.deferred(at: t0.addingTimeInterval(61)), 0)
    }

    /// The retry timer slept until a job's `retryAfter`; its firing is what says
    /// the job is due, since a pinned `appNow()` never reaches that instant.
    func testAFiredRetryTimerReleasesTheJobsItSleptFor() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        q.set("near", .downloading)
        q.deferRetry("near", error: "HTTP 503", at: t0)
        q.set("far", .downloading)
        q.deferRetry("far", error: "HTTP 503", at: t0.addingTimeInterval(30))

        q.releaseRetries(dueBy: t0.addingTimeInterval(60))

        XCTAssertEqual(q.nextPending(at: t0)?.id, "near", "the job the timer slept for runs on a clock that never moved")
        XCTAssertEqual(q.deferred(at: t0), 1, "a job due later keeps its backoff")
        XCTAssertEqual(q.earliestRetry(after: t0), t0.addingTimeInterval(90))
    }

    func testBackoffDoublesToAFifteenMinuteCeiling() {
        XCTAssertEqual(ChsQueue.backoff(attempts: 1), 60)
        XCTAssertEqual(ChsQueue.backoff(attempts: 2), 120)
        XCTAssertEqual(ChsQueue.backoff(attempts: 3), 240)
        XCTAssertEqual(ChsQueue.backoff(attempts: 4), 480)
        XCTAssertEqual(ChsQueue.backoff(attempts: 5), 900)
        XCTAssertEqual(ChsQueue.backoff(attempts: 50), 900)
    }

    func testAJobCarriesProgressForItsCurrentAttempt() {
        var q = queue()
        q.set("near", .downloading)
        q.setProgress("near", done: 3, total: 11)
        XCTAssertEqual(q.job("near")?.done, 3)
        XCTAssertEqual(q.job("near")?.total, 11)
        q.deferRetry("near", error: "dropped", at: t0)
        XCTAssertEqual(q.job("near")?.done, 0)
    }

    func testTheEstimateScalesWithObservedRequestTime() {
        let port = job("port", 48.4, -123.3)
        XCTAssertEqual(port.estimatedSeconds(perRequest: 10),
                       port.estimatedSeconds(perRequest: 2.5) * 4,
                       accuracy: 0.001)
    }

    func testEarliestRetryIsTheNextJobDue() {
        var q = queue()
        q.set("far", .downloading)
        q.deferRetry("far", error: "dropped", at: t0)
        q.set("near", .downloading)
        q.deferRetry("near", error: "dropped", at: t0.addingTimeInterval(30))
        XCTAssertEqual(q.earliestRetry(after: t0), t0.addingTimeInterval(60))
        XCTAssertNil(q.earliestRetry(after: t0.addingTimeInterval(120)))
    }

    func testPromoteReconnectAndRetryNowClearTheRightFailures() {
        var q = queue()
        q.set("far", .downloading)
        q.deferRetry("far", error: "dropped", at: t0)
        q.promote("far")
        XCTAssertNil(q.job("far")?.retryAfter)
        XCTAssertEqual(q.job("far")?.attempts, 0)

        q.set("mid", .downloading)
        q.deferRetry("mid", error: "dropped", at: t0)
        q.set("near", .failed)
        q.clearBackoffs()
        XCTAssertNil(q.job("mid")?.retryAfter)
        XCTAssertEqual(q.job("near")?.status, .failed)

        q.retryNow()
        XCTAssertEqual(q.job("near")?.status, .pending)
    }

    func testPrioritizeOrdersClosestFirst() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        XCTAssertEqual(q.jobs.map(\.id), ["near", "mid", "far"])
    }

    func testPromoteJumpsToTheFrontAheadOfProximity() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        q.promote("far")
        XCTAssertEqual(q.jobs.map(\.id), ["far", "near", "mid"])
        XCTAssertTrue(q.isPromoted("far"))
        XCTAssertEqual(q.position("far"), 1, "the station you opened is next up")
    }

    /// The iOS-only rule: a fix landing after you opened a station must not
    /// demote it (the web re-sorts everything and would).
    func testPromotionSurvivesALaterPrioritize() {
        var q = queue()
        q.promote("far")
        q.prioritize(lat: 48.4235, lon: -123.3705)
        XCTAssertEqual(q.jobs.map(\.id), ["far", "near", "mid"])
    }

    func testFavoritesSitBetweenTheViewedStationAndNearbyStations() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        q.prefer(["mid", "far"])
        q.promote("near")
        XCTAssertEqual(q.jobs.map(\.id), ["near", "mid", "far"])

        q.prefer(["far", "mid"])
        XCTAssertEqual(q.jobs.map(\.id), ["near", "far", "mid"],
                       "a later iCloud reconciliation preserves the new favorite order")
    }

    @MainActor
    func testFavoriteDownloadsMapToTheirRequiredArtifacts() throws {
        let port = try XCTUnwrap(ChsStationInfo.all.first)
        let derived = try XCTUnwrap(ChsGateInfo.all.first)
        let online = try XCTUnwrap(ChsCurrentGateInfo.all.first(where: \.isOnline))
        let noaa = try XCTUnwrap(StationItem.all.first { if case .tide = $0 { true } else { false } })

        let downloads = ChsFitService.favoriteDownloads(
            [port.id, derived.id, online.id, noaa.id, derived.id])

        XCTAssertEqual(downloads.jobIDs, [port.id, derived.reference])
        XCTAssertEqual(downloads.online.map(\.id), [online.id])
    }

    @MainActor
    func testAutoFitTakesEverythingInReachWithAvailableBudgetedJobsFirst() {
        let victoria = (lat: 48.4235, lon: -123.3705)
        let full = ChsFitService.autoFitSet(lat: victoria.lat, lon: victoria.lon, constrained: false)
        let near = ChsFitService.autoFitSet(lat: victoria.lat, lon: victoria.lon, constrained: true)

        let availablePorts = full.filter { !$0.isCurrent }.count
        let availableGates = full.filter(\.isCurrent).count
        XCTAssertEqual(near.count, min(availablePorts, ChsFitService.autoFitPorts)
                       + min(availableGates, ChsFitService.autoFitGates))
        XCTAssertGreaterThan(full.count, near.count)
        XCTAssertEqual(Array(full.prefix(near.count)).map(\.id), near.map(\.id))
        XCTAssert(full.allSatisfy {
            distanceKm($0.latitude, $0.longitude, victoria.lat, victoria.lon)
                <= ChsFitService.autoFitRadiusKm
        })
        XCTAssertEqual(Set(full.map(\.id)).count, full.count)

        let tail = Array(full.dropFirst(near.count))
        let firstPort = tail.firstIndex { !$0.isCurrent } ?? tail.count
        let lastGate = tail.lastIndex { $0.isCurrent } ?? -1
        XCTAssertLessThan(lastGate, firstPort)
        XCTAssert(ChsFitService.autoFitSet(lat: 42.3601, lon: -71.0589,
                                           constrained: false).isEmpty)
    }

    @MainActor
    func testOnlinePrefetchAlsoTakesEverythingInReachUnlessConstrained() {
        let full = ChsFitService.autoPrefetchGates(lat: 48.4235, lon: -123.3705,
                                                   constrained: false)
        let near = ChsFitService.autoPrefetchGates(lat: 48.4235, lon: -123.3705,
                                                   constrained: true)
        XCTAssertGreaterThan(full.count, near.count)
        XCTAssertEqual(near.count, ChsFitService.autoFitGates)
        XCTAssertEqual(Array(full.prefix(near.count)).map(\.id), near.map(\.id))
    }

    @MainActor
    func testAnOnlineGateFailureIsRememberedAndDeferred() throws {
        let service = ChsFitService.shared
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { $0.isOnline })
        service.resetOnlineStateForTesting()
        XCTAssertEqual(service.onlineState(gate.id), .idle)

        service.noteOnlineFailure(gate.id, error: "dropped", permanent: false, at: t0)
        XCTAssertEqual(service.onlineState(gate.id, at: t0),
                       .deferred(t0.addingTimeInterval(60)))
        XCTAssertEqual(service.onlineState(gate.id, at: t0.addingTimeInterval(61)), .idle)

        service.noteOnlineFailure(gate.id, error: "no flood axis", permanent: true, at: t0)
        XCTAssertEqual(service.onlineState(gate.id, at: t0.addingTimeInterval(3600)),
                       .failed("no flood axis"))
    }

    func testPromotingAFailedStationRequeuesIt() {
        var q = queue()
        q.set("far", .failed)
        q.promote("far")
        XCTAssertEqual(q.status("far"), .pending)
        XCTAssertEqual(q.nextPending()?.id, "far")
    }

    /// A ready station has nothing to download — promoting it would only
    /// shuffle the manager's list.
    func testPromotingAReadyStationIsANoOp() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        q.set("far", .ready)
        q.promote("far")
        XCTAssertEqual(q.jobs.map(\.id), ["near", "mid", "far"])
        XCTAssertFalse(q.isPromoted("far"))
    }

    func testNextPendingIsTheHeadAndSkipsClaimedOrFinishedJobs() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        XCTAssertEqual(q.nextPending()?.id, "near")
        q.set("near", .downloading)
        XCTAssertEqual(q.nextPending()?.id, "mid", "a claimed job is never handed out twice")
        q.set("mid", .ready)
        q.set("far", .failed)
        XCTAssertNil(q.nextPending(), "a failed job stays failed until it is retried")
    }

    func testCounts() {
        var q = queue()
        XCTAssertEqual(q.total, 3)
        XCTAssertTrue(q.active)
        XCTAssertFalse(q.complete)
        q.set("near", .ready)
        q.set("mid", .ready)
        q.set("far", .failed)
        XCTAssertEqual(q.ready, 2)
        XCTAssertEqual(q.failed, 1)
        XCTAssertFalse(q.active, "nothing pending or downloading — the run is over")
        q.set("far", .ready)
        XCTAssertTrue(q.complete)
    }

    /// Web restartAll: retry the incomplete ones, leave the ready ones alone.
    func testRetryFailedRequeuesOnlyFailures() {
        var q = queue()
        q.set("near", .ready)
        q.set("mid", .failed)
        q.set("far", .failed)
        q.retryNow()
        XCTAssertEqual(q.status("near"), .ready)
        XCTAssertEqual(q.status("mid"), .pending)
        XCTAssertEqual(q.status("far"), .pending)
    }

    /// The FTUE number: with proximity ordering the nearest station's wait is
    /// its own fetch, not the whole queue's.
    func testWaitSecondsCountsOnlyWhatIsAheadPlusItself() {
        var q = ChsQueue([job("near", 48.43, -123.37),
                          job("gate", 48.5, -123.5, current: true, days: 210)])
        q.prioritize(lat: 48.4235, lon: -123.3705)
        // A 60-day tide port is 10 paced requests; the 210-day gate behind it
        // adds 31 chunks × 2 series + 1 metadata.
        XCTAssertEqual(q.waitSeconds("near"), 10 * 2.5, accuracy: 0.01)
        XCTAssertEqual(q.waitSeconds("gate"), 10 * 2.5 + 63 * 2.5, accuracy: 0.01)
        q.set("near", .ready)
        XCTAssertEqual(q.waitSeconds("gate"), 63 * 2.5, accuracy: 0.01,
                       "a finished station no longer holds anyone up")
        XCTAssertEqual(q.waitSeconds("near"), 0)
    }

    /// M51: the window is the job's own, so a 60-day gate is roughly a third of
    /// a 210-day one — the whole reason four gates skip the provisional stage.
    func testA60DayGateCostsAThirdOfA210DayGate() {
        let fast = job("fast", 48.9, -123.3, current: true, days: 60)
        let full = job("full", 49.1, -123.8, current: true, days: 210)
        XCTAssertEqual(fast.estimatedSeconds(), 21 * 2.5, accuracy: 0.01)   // 10 chunks × 2 + metadata
        XCTAssertEqual(full.estimatedSeconds(), 63 * 2.5, accuracy: 0.01)   // 31 chunks × 2 + metadata
    }

    func testPromotionReordersPendingWorkWithoutInterruptingTheActiveJob() {
        var q = queue()
        q.prioritize(lat: 48.4235, lon: -123.3705)
        q.set("near", .downloading)
        q.promote("far")
        XCTAssertEqual(q.status("near"), .downloading)
        XCTAssertEqual(q.nextPending()?.id, "far")
    }

    func testDurationPhraseIsCoarse() {
        XCTAssertEqual(durationPhrase(22), "under a minute")
        XCTAssertEqual(durationPhrase(155), "about 3 minutes")
        XCTAssertEqual(durationPhrase(3600), "about an hour")
    }

    func testOrdinal() {
        XCTAssertEqual([1, 2, 3, 4, 11, 12, 13, 21, 22]
            .map { ordinal($0, locale: Locale(identifier: "en_US")) },
                       ["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "21st", "22nd"])
        XCTAssertEqual([1, 2, 22].map { ordinal($0, locale: Locale(identifier: "fr_CA")) },
                       ["1er", "2e", "22e"])
    }
}

private final class RefitURLProtocol: URLProtocol, @unchecked Sendable {
    // Written by the one test that uses it, between requests or before the refit that reads it starts.
    nonisolated(unsafe) static var answer: (@Sendable (URL) throws -> Data)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let answer = Self.answer else { return }
        do {
            let body = try answer(url)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
