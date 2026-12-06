// Slackwater — GPL v3. Reuse a paired phone's fitted model before fetching IWLS.
import XCTest
import SlackwaterKit
@testable import Slackwater

final class ChsModelTransferTests: XCTestCase {
    private func model(_ id: String = "chs-victoria", days: Double? = nil) -> ChsModel {
        ChsModel(stationID: id, iwlsID: "test", iwlsName: "Test",
                 fittedAt: Date(timeIntervalSince1970: 100), fitStartMs: 0, fitEndMs: 1,
                 fitDays: days, recipe: days == nil ? nil : ChsCurrentFit.stamp, offset: 1, rms: 0.01,
                 constituents: [Con(name: "M2", amplitude: 1, phase: 0)])
    }

    func testPhoneReturnsStoredTideModel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try JSONEncoder().encode(model()).write(to: dir.appendingPathComponent(ChsModelStore.url("chs-victoria").lastPathComponent))
        let request = ChsModelRequest(stationID: "chs-victoria", isCurrent: false)
        let reply = request.reply(from: dir)
        XCTAssertEqual(try JSONDecoder().decode(ChsModel.self, from: reply).stationID, "chs-victoria")
        let received = try XCTUnwrap(request.decode(reply))
        XCTAssertEqual(received.stationID, StationSuccessors.resolve("chs-victoria"))
        XCTAssertEqual(received.fittedAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(received.constituents.first?.amplitude, 1)
    }

    func testMissingPhoneModelReturnsNoModel() {
        let request = ChsModelRequest(stationID: "chs-victoria", isCurrent: false)
        XCTAssertNil(request.decode(request.reply(from: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))))
    }

    func testRejectsWrongStationAndUnsupportedSchema() throws {
        let request = ChsModelRequest(stationID: "chs-victoria", isCurrent: false)
        XCTAssertNil(request.decode(try JSONEncoder().encode(model("chs-oak-bay"))))
        var future = model()
        future.schemaVersion = 99
        XCTAssertNil(request.decode(try JSONEncoder().encode(future)))
        XCTAssertNil(request.decode(Data("not a model".utf8)))
    }

    func testCurrentRequiresFinalModelAndCorrectSeries() throws {
        let gate = try XCTUnwrap(ChsCurrentGateInfo.all.first { !$0.isOnline && $0.fitDays == 210 })
        let request = ChsModelRequest(stationID: gate.id, isCurrent: true)
        XCTAssertNil(request.decode(try JSONEncoder().encode(model(gate.id, days: 60))))
        XCTAssertNotNil(request.decode(try JSONEncoder().encode(model(gate.id, days: gate.fitDays))))
        let legacy = ChsModel(stationID: gate.id, iwlsID: "test", iwlsName: "Test", fittedAt: .now,
                              fitStartMs: 0, fitEndMs: 1, fitDays: gate.fitDays, recipe: "8f85912ce223",
                              floodDirection: 45, ebbDirection: 225, offset: 0, rms: 0,
                              constituents: [.init(name: "M3", amplitude: 1, phase: 350)])
        let transferred = try XCTUnwrap(request.decode(try JSONEncoder().encode(legacy)))
        XCTAssertEqual(transferred.recipe, legacy.recipe)
        XCTAssertEqual(transferred.constituents.first?.phase, 350)
        XCTAssertEqual(gate.record(with: transferred).constituents.first?.phase, 170)
        var stale = model(gate.id, days: gate.fitDays)
        stale.recipe = "other"
        XCTAssertNil(request.decode(try JSONEncoder().encode(stale)))
        XCTAssertNil(request.decode(try JSONEncoder().encode(model(gate.id, days: 90))))
        let wrongSeries = ChsModelRequest(stationID: gate.id, isCurrent: false)
        XCTAssertNil(wrongSeries.decode(try JSONEncoder().encode(model(gate.id, days: gate.fitDays))))
    }

    func testTransferUsesPhoneReply() async throws {
        let bytes = try JSONEncoder().encode(["chs-victoria": JSONEncoder().encode(model())])
        let transfer = ChsModelTransfer(send: { _, reply in reply(bytes) }, timeout: 0.1)
        let received = try await transfer.model(for: ChsModelRequest(stationID: "chs-victoria", isCurrent: false))
        XCTAssertEqual(received?.stationID, StationSuccessors.resolve("chs-victoria"))
    }

    func testUnresponsivePhoneFallsBack() async throws {
        let transfer = ChsModelTransfer(send: { _, _ in }, timeout: 0.01)
        let received = try await transfer.model(for: ChsModelRequest(stationID: "chs-victoria", isCurrent: false))
        XCTAssertNil(received)
    }

    func testCancelledTransferDoesNotImportLateReply() async {
        let lock = NSLock()
        var lateReply: ((Data?) -> Void)?
        let bytes = try! JSONEncoder().encode(["chs-victoria": JSONEncoder().encode(model())])
        let transfer = ChsModelTransfer(send: { _, reply in
            lock.withLock { lateReply = reply }
            // Cancel while the waiter is installed, before its timeout can win a scheduler race.
            withUnsafeCurrentTask { $0?.cancel() }
        }, timeout: 1)
        let task = Task { try await transfer.model(for: ChsModelRequest(stationID: "chs-victoria", isCurrent: false)) }
        do {
            _ = try await task.value
            XCTFail("An inactive watch must stop waiting for the phone")
        } catch { XCTAssertTrue(error is CancellationError) }
        // Release the callback only once cancellation has finished the waiter.
        lock.withLock { lateReply }?(bytes)
    }

    func testOnlyFirstReplyIsAccepted() async throws {
        let bytes = try JSONEncoder().encode(["chs-victoria": JSONEncoder().encode(model())])
        let transfer = ChsModelTransfer(send: { _, reply in
            reply(nil)
            reply(bytes)
        }, timeout: 0.01)
        let received = try await transfer.model(for: ChsModelRequest(stationID: "chs-victoria", isCurrent: false))
        XCTAssertNil(received)
    }
    func testBatchRequestsOnceAndRemembersMissingModelsUntilReset() async throws {
        let victoria = ChsModelRequest(stationID: "chs-victoria", isCurrent: false)
        let oakBay = ChsModelRequest(stationID: "chs-oak-bay", isCurrent: false)
        var requests: [[ChsModelRequest]] = []
        let bytes = try JSONEncoder().encode(["chs-victoria": JSONEncoder().encode(model())])
        let transfer = ChsModelTransfer(send: { data, reply in
            requests.append(try! JSONDecoder().decode(ChsModelBatch.self, from: data).requests)
            reply(bytes)
        }, timeout: 0.1)
        let received = try await transfer.models(for: [victoria, oakBay])
        XCTAssertNotNil(received[victoria.stationID])
        XCTAssertNil(received[oakBay.stationID])
        XCTAssertEqual(requests, [[victoria, oakBay]])
        _ = try await transfer.models(for: [oakBay])
        XCTAssertEqual(requests.count, 1)
        transfer.resetAvailability()
        _ = try await transfer.models(for: [oakBay])
        XCTAssertEqual(requests.count, 2)
    }

    func testLateJobChecksPhoneAfterInitialBatch() async throws {
        let victoria = ChsModelRequest(stationID: "chs-victoria", isCurrent: false)
        let oakBay = ChsModelRequest(stationID: "chs-oak-bay", isCurrent: false)
        var requests: [[ChsModelRequest]] = []
        let bytes = try JSONEncoder().encode([
            "chs-victoria": JSONEncoder().encode(model()),
            "chs-oak-bay": JSONEncoder().encode(model("chs-oak-bay"))])
        let transfer = ChsModelTransfer(send: { data, reply in
            requests.append(try! JSONDecoder().decode(ChsModelBatch.self, from: data).requests)
            reply(bytes)
        }, timeout: 0.1)
        _ = try await transfer.models(for: [victoria])
        let late = try await transfer.models(for: [oakBay])
        XCTAssertNotNil(late[oakBay.stationID])
        XCTAssertEqual(requests, [[victoria], [oakBay]])
    }

    func testWaitsForColdLaunchReachability() async throws {
        let started = Date.now
        let bytes = try JSONEncoder().encode(["chs-victoria": JSONEncoder().encode(model())])
        var sent = false
        let transfer = ChsModelTransfer(send: { _, reply in
            sent = true
            reply(bytes)
        }, timeout: 0.1, ready: { Date.now.timeIntervalSince(started) >= 0.2 })
        let received = try await transfer.model(for: ChsModelRequest(stationID: "chs-victoria", isCurrent: false))
        XCTAssertTrue(sent)
        XCTAssertNotNil(received)
    }

    func testUnresponsivePhoneIsNotQueriedAgainForNextJob() async throws {
        var sends = 0
        let transfer = ChsModelTransfer(send: { _, _ in sends += 1 }, timeout: 0.01)
        _ = try await transfer.models(for: [ChsModelRequest(stationID: "chs-victoria", isCurrent: false)])
        _ = try await transfer.models(for: [ChsModelRequest(stationID: "chs-oak-bay", isCurrent: false)])
        XCTAssertEqual(sends, 1)
    }

    func testBatchPhoneReplyUsesStoreAndFiltersInvalidModels() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let victoria = ChsModelRequest(stationID: "chs-victoria", isCurrent: false)
        let dodd = ChsModelRequest(stationID: "chs-johnstone-strait-central", isCurrent: true)
        try JSONEncoder().encode(model()).write(to: dir.appendingPathComponent(ChsModelStore.url(victoria.stationID).lastPathComponent))
        try JSONEncoder().encode(model(dodd.stationID, days: 60)).write(to: dir.appendingPathComponent(ChsModelStore.url(dodd.stationID, suffix: "-current").lastPathComponent))
        let batch = ChsModelBatch(requests: [victoria, dodd])
        let replies = try JSONDecoder().decode([String: Data].self, from: batch.reply(from: dir))
        XCTAssertNotNil(replies[victoria.stationID].flatMap(victoria.decode))
        XCTAssertNil(replies[dodd.stationID])
        XCTAssertLessThanOrEqual(batch.reply(from: dir).count, 60 * 1024)
    }


    func testLegacyModelMigratesToASafeCanonicalFilenameAndKeepsOriginal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("chs-victoria.json")
        try JSONEncoder().encode(model()).write(to: old)

        let migration = ["chs-victoria": "chs/07120"]
        ChsModelStore.migrateFiles(in: dir, rekeys: migration)
        let filename = ChsModelStore.filename("chs/07120")
        XCTAssertEqual(filename, "chs%2F07120.json")
        let destination = dir.appendingPathComponent(filename)
        let data = try Data(contentsOf: destination)
        XCTAssertEqual(try JSONDecoder().decode(ChsModel.self, from: data).stationID, "chs/07120")
        XCTAssertEqual(try JSONDecoder().decode(ChsModel.self, from: Data(contentsOf: old)).stationID, "chs-victoria")
        XCTAssertEqual(ChsModelStore.stationID(fromFilenameStem: String(filename.dropLast(5))), "chs/07120")

        var refreshed = try JSONDecoder().decode(ChsModel.self, from: data)
        refreshed.schemaVersion = 2
        let refreshedBytes = try JSONEncoder().encode(refreshed)
        try refreshedBytes.write(to: destination)
        ChsModelStore.migrateFiles(in: dir, rekeys: migration)
        XCTAssertEqual(try Data(contentsOf: destination), refreshedBytes)
    }
}
