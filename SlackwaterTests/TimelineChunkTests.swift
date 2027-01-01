// Slackwater — GPL v3. Tests for the infinite strip's data layer
// (TimelineChunks.swift): chunked builds must reproduce the monolithic
// builders over the same span — including across DST seams — the merge must
// keep day chrome contiguous and correctly re-keyed, and the scale governor
// must hold inside its deadband and move outside it.
import XCTest
@testable import Slackwater
import SlackwaterKit

@MainActor final class TimelineChunkTests: XCTestCase {
    let friday = TideStationRecord.all.first { $0.id == TideStationRecord.fridayHarborID }!
    let deception = CurrentStationRecord.all.first { $0.name.hasPrefix("Deception Pass") }!

    private func vancouverMidnight(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Vancouver")!
        return cal.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private func chunkStart(_ i: Int, origin: Date, tz: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal.date(byAdding: .day, value: i * TimelineWindowStore.chunkDays, to: origin)!
    }

    private func merged(_ source: TimelineSource, origin: Date, indices: ClosedRange<Int>,
                        anchor: Date, today: Date) -> TimelineData {
        let chunks = indices.map { i in
            TimelineChunk.build(source, index: i,
                                start: chunkStart(i, origin: origin, tz: source.tz),
                                end: chunkStart(i + 1, origin: origin, tz: source.tz))
        }
        return TimelineData.merged(chunks, source: source, anchor: anchor, today: today)
    }

    // MARK: - Golden equivalence with the monolithic builders

    func testHasteShoalKeepsTimesWhenTheComfortWindowSpansSeveralSlacks() throws {
        let station = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/ACT1616"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = station.tz
        let anchor = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 10, day: 27)))
        let data = merged(.current(station, threshold: 10), origin: anchor, indices: -1...1,
                          anchor: anchor, today: anchor)
        let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: anchor))
        let slacks = data.currentEvents.filter { $0.kind == .slack && $0.time >= anchor && $0.time < tomorrow }.map(\.time)
        XCTAssertGreaterThan(slacks.count, 1)
        let run = try XCTUnwrap(data.windowRuns.first { run in slacks.allSatisfy(run.contains) })
        XCTAssertLessThan(run.start, anchor, "the regression needs a continuous window whose opening is off-screen")
        XCTAssertTrue(data.slackCores.isEmpty, "zero instants have no duration cores")
        XCTAssertEqual(data.slackAxisTimes.filter { $0 >= anchor && $0 < tomorrow }, slacks)
        for slack in slacks { XCTAssertTrue(data.snapTimes.contains(slack), "a printed slack must remain a snap target") }
    }

    /// The chunked path is a second implementation of the same prediction
    /// window; over the overlap of their spans the two must agree — samples
    /// exactly (the engine grid is epoch-aligned, so both sample the same
    /// instants), events to bisection tolerance.
    func testMergedTideChunksMatchMonolithicBuild() throws {
        let anchor = vancouverMidnight(2026, 8, 11)
        let now = anchor.addingTimeInterval(15 * 3600)
        let mono = TimelineData.build(tide: friday, current: nil, now: now, anchor: anchor)
        // Chunks -1...1 span anchor-7d ... anchor+14d ⊇ the 228h window.
        let m = merged(.tide(friday), origin: anchor, indices: -1...1, anchor: anchor, today: anchor)
        XCTAssertLessThanOrEqual(m.start, mono.start)
        XCTAssertGreaterThanOrEqual(m.end, mono.end)
        for day in mono.days {
            let noon = try XCTUnwrap(day.solarNoon)
            let mergedNoon = try XCTUnwrap(m.days.first { $0.start == day.start }?.solarNoon)
            XCTAssertEqual(mergedNoon.timeIntervalSince(noon), 0, accuracy: 1)
            XCTAssertGreaterThan(noon, try XCTUnwrap(day.sunrise))
            XCTAssertLessThan(noon, try XCTUnwrap(day.sunset))
        }


        let monoPoints = mono.tidePoints
        let overlap = m.tidePoints.filter { $0.time >= mono.start && $0.time <= monoPoints.last!.time }
        XCTAssertEqual(overlap.count, monoPoints.count, "same epoch-aligned grid over the same span")
        for (a, b) in zip(overlap, monoPoints) {
            XCTAssertEqual(a.time, b.time)
            XCTAssertEqual(a.height, b.height, accuracy: 2e-3,
                           "same instant, same constituents; the astro linearisation is re-seeded per scan and drifts ~1e-3 — under a fiftieth of a point at chart scale")
        }

        // Extremes over the monolithic window's interior (its ±6h event pad
        // reaches past the chunk set's own edges, so compare inside).
        let monoEx = mono.tideExtremes.filter { $0.time >= mono.start && $0.time <= mono.end }
        let mergedEx = m.tideExtremes.filter { $0.time >= mono.start && $0.time <= mono.end }
        XCTAssertEqual(mergedEx.count, monoEx.count)
        for (a, b) in zip(mergedEx, monoEx) {
            XCTAssertEqual(a.kind, b.kind)
            XCTAssertEqual(a.time.timeIntervalSince(b.time), 0, accuracy: 2,
                           "bisection roots from differently-seeded scans agree to ~1s")
            XCTAssertEqual(a.height, b.height, accuracy: 5e-3)
        }
    }

    func testOverlappingChunkWindowsKeepBothPaddedEnds() {
        let seam = Date(timeIntervalSince1970: 1_700_000_000)
        let first = (slack: seam, start: seam.addingTimeInterval(-30_000), end: seam.addingTimeInterval(21_600))
        let second = (slack: seam, start: seam.addingTimeInterval(-21_600), end: seam.addingTimeInterval(30_000))
        let merged = mergeChunkWindows([first, second])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].start, first.start)
        XCTAssertEqual(merged[0].end, second.end)
    }

    func testMergedCurrentChunksKeepRealZeroInstants() throws {
        let station = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/ACT1616"))
        let anchor = vancouverMidnight(2026, 8, 11)
        let mono = TimelineData.build(tide: nil, current: station,
                                      now: anchor.addingTimeInterval(15 * 3600), anchor: anchor)
        let chunks = merged(.current(station, threshold: defaultSlackThresholdKn),
                            origin: anchor, indices: -1...1, anchor: anchor, today: anchor)
        let expected = mono.bareSlackTimes.filter { mono.contains($0) }
        let actual = chunks.bareSlackTimes.filter { mono.contains($0) }
        XCTAssertFalse(expected.isEmpty, "the comparison must include true slack instants")
        XCTAssertEqual(actual.count, expected.count)
        for (a, b) in zip(actual, expected) {
            XCTAssertEqual(a.timeIntervalSince(b), 0, accuracy: 2)
        }
    }

    func testMergedCurrentChunksMatchMonolithicBuild() {
        let anchor = vancouverMidnight(2026, 8, 11)
        let now = anchor.addingTimeInterval(15 * 3600)
        let mono = TimelineData.build(tide: nil, current: deception, now: now, anchor: anchor)
        let m = merged(.current(deception, threshold: defaultSlackThresholdKn),
                       origin: anchor, indices: -1...1, anchor: anchor, today: anchor)

        let monoPoints = mono.currentPoints
        let overlap = m.currentPoints.filter { $0.time >= mono.start && $0.time <= monoPoints.last!.time }
        XCTAssertEqual(overlap.count, monoPoints.count)
        for (a, b) in zip(overlap, monoPoints) {
            XCTAssertEqual(a.time, b.time)
            XCTAssertEqual(a.speed, b.speed, accuracy: 2e-3)
        }

        let monoEv = mono.currentEvents.filter { $0.time >= mono.start && $0.time <= mono.end }
        let mergedEv = m.currentEvents.filter { $0.time >= mono.start && $0.time <= mono.end }
        XCTAssertEqual(mergedEv.count, monoEv.count)
        for (a, b) in zip(mergedEv, monoEv) {
            XCTAssertEqual(a.kind, b.kind)
            XCTAssertEqual(a.time.timeIntervalSince(b.time), 0, accuracy: 2)
        }

        // Slack windows: same slacks, same interpolated edges — the chunk
        // path measures them off padded samples, which only widens what a
        // window clipped at the monolithic edge could see.
        let monoWin = mono.slackWindows.filter { $0.slack >= mono.start && $0.slack <= mono.end }
        let mergedWin = m.slackWindows.filter { $0.slack >= mono.start && $0.slack <= mono.end }
        XCTAssertEqual(mergedWin.count, monoWin.count)
        for (a, b) in zip(mergedWin, monoWin) {
            XCTAssertEqual(a.start.timeIntervalSince(b.start), 0, accuracy: 30)
            XCTAssertEqual(a.end.timeIntervalSince(b.end), 0, accuracy: 30)
        }

        XCTAssertTrue(mono.slackCores.isEmpty)
        XCTAssertTrue(m.slackCores.isEmpty)
        let monoZeros = mono.bareSlackTimes.filter { mono.contains($0) }
        let mergedZeros = m.bareSlackTimes.filter { mono.contains($0) }
        XCTAssertEqual(mergedZeros.count, monoZeros.count)
        for (a, b) in zip(mergedZeros, monoZeros) {
            XCTAssertEqual(a.timeIntervalSince(b), 0, accuracy: 2)
        }
    }

    /// The schematic gate: same slack times, same ±1 shape at every sample.
    /// Compared over the monolithic window's interior: at its very edges the
    /// monolithic ±6h slack pad can miss a bracketing slack the chunk path's
    /// wider pad sees, and the shape there is the monolithic edge artefact.
    func testMergedGateChunksMatchMonolithicBuild() {
        let port = TideStationRecord(
            id: "chs-point-atkinson", name: "Point Atkinson", region: "West Vancouver",
            aliases: [], latitude: 49.337, longitude: -123.254,
            timezone: "America/Vancouver", chartDatum: "Chart", datumOffset: 3.0,
            constituents: [.init(name: "M2", amplitude: 1.5, phase: 0)])
        let record = DerivedGateRecord(gate: ChsGateInfo.all.first { $0.id == StationSuccessors.resolve("chs-malibu-rapids") }!,
                                       port: port)
        let anchor = vancouverMidnight(2026, 8, 11)
        let now = anchor.addingTimeInterval(15 * 3600)
        let mono = TimelineData.build(gate: record, now: now, anchor: anchor)
        let m = merged(.gate(record), origin: anchor, indices: -1...1, anchor: anchor, today: anchor)

        XCTAssert(m.speedsAreSchematic)
        let lo = mono.start.addingTimeInterval(12 * 3600)
        let hi = mono.end.addingTimeInterval(-12 * 3600)
        let monoPoints = mono.currentPoints.filter { $0.time >= lo && $0.time < hi }
        let overlap = m.currentPoints.filter { $0.time >= lo && $0.time < hi }
        XCTAssertEqual(overlap.count, monoPoints.count)
        for (a, b) in zip(overlap, monoPoints) {
            XCTAssertEqual(a.time, b.time)
            // The shape is deterministic in its slacks — but the slacks are
            // the port's bisected extremes plus a lag, and those carry the
            // same ~1s re-seed jitter, which moves the half-sine's phase by
            // ~1s in ~6h.
            XCTAssertEqual(a.speed, b.speed, accuracy: 1e-3)
        }
        let monoEv = mono.currentEvents.filter { $0.time >= lo && $0.time <= hi }
        let mergedEv = m.currentEvents.filter { $0.time >= lo && $0.time <= hi }
        XCTAssertEqual(mergedEv.count, monoEv.count)
        for (a, b) in zip(mergedEv, monoEv) {
            XCTAssertEqual(a.time.timeIntervalSince(b.time), 0, accuracy: 2)
        }
    }

    // MARK: - Seams and DST

    /// The spring-forward week: chunk boundaries stay on local midnights, the
    /// sample grid stays unbroken across the seam (a 23-hour day is still a
    /// whole number of 600s steps), and merged day chrome is contiguous
    /// calendar days with anchor-relative offsets.
    func testChunkSeamAcrossSpringForward() {
        let origin = vancouverMidnight(2026, 3, 8)   // the transition day
        let source = TimelineSource.tide(friday)
        let m = merged(source, origin: origin, indices: -1...1, anchor: origin, today: origin)

        for (a, b) in zip(m.tidePoints, m.tidePoints.dropFirst()) {
            XCTAssertEqual(b.time.timeIntervalSince(a.time), 600,
                           "one unbroken 600s grid across chunk seams and the DST hour")
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = friday.tz
        for (a, b) in zip(m.days, m.days.dropFirst()) {
            XCTAssertEqual(cal.date(byAdding: .day, value: 1, to: a.start), b.start,
                           "merged day chrome is contiguous calendar days")
            XCTAssertEqual(b.offset, a.offset + 1)
        }
        for day in m.days {
            XCTAssertEqual(cal.dateComponents([.day], from: origin, to: day.start).day, day.offset,
                           "offsets are days-from-anchor, the key the schedule groups on")
        }
    }

    /// Boundary events must appear exactly once. Every extreme in a merged
    /// three-chunk span is strictly later than the one before it — a
    /// double-counted seam event would show up as a near-zero gap.
    func testNoDuplicateEventsAtSeams() {
        let origin = vancouverMidnight(2026, 8, 11)
        let m = merged(.tide(friday), origin: origin, indices: -1...1, anchor: origin, today: origin)
        for (a, b) in zip(m.tideExtremes, m.tideExtremes.dropFirst()) {
            XCTAssertGreaterThan(b.time.timeIntervalSince(a.time), 3600,
                                 "adjacent extremes are hours apart; a seam duplicate would be seconds")
        }
    }

    // MARK: - Scale governor

    func testGovernorHoldsInsideTheDeadband() {
        let scale = TimelineScale(tideMid: 2, tideSpan: 2, maxAbsCur: 4)
        // Visible data well inside the box, but not empty enough to contract.
        let held = ScaleGovernor.update(scale, tideMin: 0.5, tideMax: 3.5, maxSpeed: 3.5)
        XCTAssertEqual(held, scale, "an ordinary pan must not rescale")
    }

    func testGovernorExpandsJustBeforeClipping() {
        let scale = TimelineScale(tideMid: 2, tideSpan: 2, maxAbsCur: 4)
        let out = ScaleGovernor.update(scale, tideMin: 0, tideMax: 4.2, maxSpeed: 5)
        XCTAssertEqual(out.tideMid, 2.1, accuracy: 1e-9)
        XCTAssertEqual(out.tideSpan, 2.1 * 1.06, accuracy: 1e-9)
        XCTAssertEqual(out.maxAbsCur, 5 * 1.05, accuracy: 1e-9)
    }

    func testGovernorContractsWhenTheBoxGoesEmpty() {
        let scale = TimelineScale(tideMid: 2, tideSpan: 4, maxAbsCur: 8)
        let out = ScaleGovernor.update(scale, tideMin: 1.5, tideMax: 2.5, maxSpeed: 1)
        XCTAssertEqual(out.tideSpan, 0.5 * 1.06, accuracy: 1e-9)
        XCTAssertEqual(out.maxAbsCur, 1.05, accuracy: 1e-9)
    }

    /// Adopting a fit must be a fixed point: the same visible data evaluated
    /// against the adopted scale holds still, or the strip would oscillate.
    func testGovernorAdoptionIsAFixedPoint() {
        let scale = TimelineScale(tideMid: 2, tideSpan: 2, maxAbsCur: 4)
        let adopted = ScaleGovernor.update(scale, tideMin: 0, tideMax: 4.2, maxSpeed: 5)
        XCTAssertNotEqual(adopted, scale)
        let again = ScaleGovernor.update(adopted, tideMin: 0, tideMax: 4.2, maxSpeed: 5)
        XCTAssertEqual(again, adopted)
    }

    /// The fitting formulas are TimelineGeo's own: a geo built with an
    /// explicit scale equal to the data-derived one draws identically.
    func testScaleFittingMatchesGeoDefaults() {
        let anchor = vancouverMidnight(2026, 8, 11)
        let data = TimelineData.build(tide: friday, current: nil,
                                      now: anchor.addingTimeInterval(15 * 3600), anchor: anchor)
        let derived = TimelineGeo(data: data)
        let explicit = TimelineGeo(data: data, scale: TimelineScale.fitting(data))
        XCTAssertEqual(derived.tideMid, explicit.tideMid)
        XCTAssertEqual(derived.tideSpan, explicit.tideSpan)
        XCTAssertEqual(derived.maxAbsCur, explicit.maxAbsCur)
    }

    // MARK: - The rescale glide's math

    /// The glide must LAND: exact at both ends, or the strip settles a hair
    /// off the governor's fit and the deadband math argues with the drawing.
    func testScaleLerpIsExactAtItsEndsAndClamped() {
        let a = TimelineScale(tideMid: 1, tideSpan: 2, maxAbsCur: 3)
        let b = TimelineScale(tideMid: 3, tideSpan: 6, maxAbsCur: 5)
        XCTAssertEqual(TimelineScale.lerp(a, b, 0), a)
        XCTAssertEqual(TimelineScale.lerp(a, b, 1), b)
        XCTAssertEqual(TimelineScale.lerp(a, b, -0.5), a, "under-run clamps to the start")
        XCTAssertEqual(TimelineScale.lerp(a, b, 1.5), b, "a display-link tick past the beat clamps to the target")
        let mid = TimelineScale.lerp(a, b, 0.5)
        XCTAssertEqual(mid.tideMid, 2, accuracy: 1e-12)
        XCTAssertEqual(mid.tideSpan, 4, accuracy: 1e-12)
        XCTAssertEqual(mid.maxAbsCur, 4, accuracy: 1e-12)
    }

    func testScaleEasingIsMonotonicAndExactAtItsEnds() {
        XCTAssertEqual(TimelineScale.eased(0), 0)
        XCTAssertEqual(TimelineScale.eased(1), 1)
        var prev = -0.1
        for i in 0...100 {
            let v = TimelineScale.eased(Double(i) / 100)
            XCTAssertGreaterThanOrEqual(v, prev, "easing must never move backwards")
            prev = v
        }
        XCTAssertLessThan(TimelineScale.eased(0.1), 0.1, "slow out of the gate")
        XCTAssertGreaterThan(TimelineScale.eased(0.9), 0.9, "slow into the landing")
    }

    // MARK: - Canvas identity

    /// The strip caches its drawn canvas, so a rebuild that changes the
    /// picture has to be distinguishable from one that does not. Shape cannot
    /// do it: the same station over the same window with a different slack
    /// threshold has an IDENTICAL span and sample count and different green
    /// bands. Keying the cache on those counts held the old drawing under a
    /// readout showing the new threshold — a safe-passage window the app no
    /// longer stood behind. This asserts the collision is real and that
    /// identity survives it.
    func testRebuildWithANewThresholdIsDistinguishableFromTheOldOne() {
        let anchor = vancouverMidnight(2026, 8, 11)
        let now = anchor.addingTimeInterval(15 * 3600)
        let loose = TimelineData.build(tide: nil, current: deception, now: now, anchor: anchor,
                                       threshold: 0.5)
        let tight = TimelineData.build(tide: nil, current: deception, now: now, anchor: anchor,
                                       threshold: 2.0)

        // The collision the shape-based key could not see.
        XCTAssertEqual(loose.start, tight.start)
        XCTAssertEqual(loose.end, tight.end)
        XCTAssertEqual(loose.currentPoints.count, tight.currentPoints.count)
        XCTAssertEqual(loose.currentPoints.map(\.speed), tight.currentPoints.map(\.speed),
                       "same samples — only the threshold read off them differs")
        XCTAssertNotEqual(loose.slackWindows.map(\.start), tight.slackWindows.map(\.start),
                          "a different threshold must actually move the green bands, or this proves nothing")

        XCTAssertNotEqual(loose.revision, tight.revision,
                          "the cache must see two different charts here")
    }

    /// A copy is the same picture and must NOT invalidate the cache, or the
    /// strip is back to redrawing on every frame — the lag this replaced.
    func testRevisionSurvivesCopyingAndIsUniquePerBuild() {
        let anchor = vancouverMidnight(2026, 8, 11)
        let now = anchor.addingTimeInterval(15 * 3600)
        let built = TimelineData.build(tide: friday, current: nil, now: now, anchor: anchor)
        let copy = built
        XCTAssertEqual(copy.revision, built.revision, "a copy draws the same picture")

        let rebuilt = TimelineData.build(tide: friday, current: nil, now: now, anchor: anchor)
        XCTAssertNotEqual(rebuilt.revision, built.revision,
                          "every build is its own timeline, even an identical one")

        let m1 = merged(.tide(friday), origin: anchor, indices: 0...0, anchor: anchor, today: anchor)
        let m2 = merged(.tide(friday), origin: anchor, indices: 0...0, anchor: anchor, today: anchor)
        XCTAssertNotEqual(m1.revision, m2.revision, "and so is every merge")
    }

    // MARK: - The store

    /// Opening builds only the chunks the first view needs, then a far focus
    /// extends the window; a left-edge change while the scroll is loud waits
    /// for the gate, an append does not.
    @MainActor func testStoreExtendsBackwardOnlyWhenQuiet() throws {
        let anchor = todayLocal(friday.tz)
        let store = TimelineWindowStore(source: .tide(friday))
        store.start(anchor: anchor, now: appNow())
        let tl0 = try XCTUnwrap(store.timeline)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = friday.tz
        // Pretend the strip is decelerating leftwards into three weeks ago.
        store.gate.isQuiet = false
        let past = cal.date(byAdding: .day, value: -21, to: anchor)!
        store.focus(past, viewportPts: 400)
        // Builds run detached; give them ample time to land while loud.
        let loudUntil = Date().addingTimeInterval(3)
        while Date() < loudUntil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(store.timeline?.start, tl0.start,
                       "a left-edge extension must wait for the scroll to rest")

        // Rest: the parked publish (or any straggling build) lands now.
        store.gate.isQuiet = true
        let deadline = Date().addingTimeInterval(20)
        while store.timeline?.contains(past) != true, Date() < deadline {
            store.focus(past, viewportPts: 400)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(store.timeline?.contains(past), true,
                       "the parked publish lands at the next quiet moment")
    }

    /// The strip must open with its PAST already drawn. Chunk 0 begins at the
    /// anchor's own midnight, so an opening build that does not reach back
    /// across that midnight publishes a window starting at today — the left of
    /// the centerline blank until a background chunk lands. Evening is when a
    /// short reach stops crossing, so this walks the clock: at every hour of
    /// the day the opening window must already hold the look-back, and enough
    /// of it to fill half of an iPad's viewport.
    @MainActor func testOpeningWindowCoversTheLookBackAtEveryHour() {
        let tz = friday.tz
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let day = vancouverMidnight(2026, 8, 11)
        // Half a 13-inch iPad in landscape is about 38 h of strip at 18 pt/h.
        let halfWidestViewport = 38.0 * 3600

        for hour in [0, 6, 12, 15, 18, 21, 23] {
            let now = cal.date(bySettingHour: hour, minute: 30, second: 0, of: day)!
            let store = TimelineWindowStore(source: .tide(friday))
            store.start(anchor: day, now: now)
            let tl = store.timeline
            XCTAssertNotNil(tl, "no window at \(hour):30")
            XCTAssertLessThanOrEqual(tl!.start, now.addingTimeInterval(-halfWidestViewport),
                                     "at \(hour):30 the strip opens without enough past to fill the widest pane")
            XCTAssertFalse(tl!.tidePoints.filter { $0.time < day }.isEmpty,
                           "at \(hour):30 nothing before the anchor's midnight is drawn yet")
        }
    }

    @MainActor func testStoreJumpLandsSynchronously() {
        let anchor = todayLocal(friday.tz)
        let store = TimelineWindowStore(source: .tide(friday))
        store.start(anchor: anchor, now: appNow())
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = friday.tz
        let far = cal.date(byAdding: .month, value: 6, to: anchor)!
        let noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: far)!
        store.jump(to: noon, anchor: far)
        XCTAssertEqual(store.timeline?.contains(noon), true,
                       "a picked week must be scrubable the moment the picker closes")
        XCTAssertEqual(store.timeline?.anchor, far)
    }

    /// A detail rebuilt by a fold starts its store on the folded moment, so a
    /// moment months from now is in the first data the strip lands on.
    @MainActor func testAStoreStartedOnAFoldedMomentHoldsIt() {
        let anchor = todayLocal(friday.tz)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = friday.tz
        let folded = cal.date(byAdding: .month, value: 3, to: anchor)!
        let store = TimelineWindowStore(source: .tide(friday))
        store.start(anchor: anchor, now: appNow(), focus: folded)
        XCTAssertEqual(store.timeline?.contains(folded), true)
    }

    /// Return-to-now over chunks already on screen must still publish its anchor (#305).
    @MainActor func testStoreJumpRepublishesTheAnchorOverTheSameChunks() {
        let today = vancouverMidnight(2026, 8, 11)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = friday.tz
        let now = cal.date(bySettingHour: 15, minute: 0, second: 0, of: today)!
        let store = TimelineWindowStore(source: .tide(friday))
        store.start(anchor: today, now: now)
        // What the settle-follow does after a scrub back past the look-back.
        store.setAnchor(cal.date(byAdding: .day, value: -3, to: today)!)
        store.jump(to: now, anchor: today)
        XCTAssertEqual(store.timeline?.anchor, today, "return-to-now left the schedule keyed to the past")
    }

    /// A publish labels its days from the session's `now`, not the device clock, and a refreshed `now` relabels them.
    @MainActor func testAPublishLabelsItsDaysFromTheStoresNow() {
        let today = vancouverMidnight(2026, 8, 11)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = friday.tz
        let now = cal.date(bySettingHour: 23, minute: 50, second: 0, of: today)!
        let store = TimelineWindowStore(source: .tide(friday))
        store.start(anchor: today, now: now)
        XCTAssertEqual(store.timeline?.today, today, "the publish took its Today from another clock")

        let afterMidnight = now.addingTimeInterval(20 * 60)
        store.setNow(afterMidnight)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        XCTAssertEqual(store.timeline?.today, tomorrow, "a refreshed now left yesterday labelled Today")
        XCTAssertEqual(relativeDayLabel(today, friday.tz, today: store.timeline!.today), "Yesterday")

        // Every later publish keeps the refreshed day, including a jump's.
        store.jump(to: afterMidnight, anchor: tomorrow)
        XCTAssertEqual(store.timeline?.today, tomorrow)
    }

    // MARK: - Threshold pair

    /// The builders carry the station's cross-flow into the dotted lines: a station with any draws
    /// none whether or not it is rotary, one without draws the pair at the reader's threshold, and
    /// Off draws the zero line at both.
    @MainActor func testTheBuildersCarryTheSlackLinesRule() throws {
        let anchor = vancouverMidnight(2026, 8, 11)
        let now = anchor.addingTimeInterval(15 * 3600)
        func assertLines(_ id: String, _ expected: SlackLines, threshold: Double, line: UInt = #line) throws {
            let station = try XCTUnwrap(CurrentStationRecord.record(id: id))
            XCTAssertEqual(TimelineData.build(tide: nil, current: station, now: now, anchor: anchor, threshold: threshold).slackLines,
                           expected, "\(id) strip", line: line)
            XCTAssertEqual(station.cardGraph(at: now, unit: "kn", threshold: threshold).slackLines, expected, "\(id) card", line: line)
            let chunked = TimelineWindowStore(source: .current(station, threshold: threshold))
            chunked.start(anchor: anchor, now: now)
            XCTAssertEqual(chunked.timeline?.slackLines, expected, "\(id) chunked strip", line: line)
        }
        // Rotary, reversing with a strong cross-flow, and reversing with a weak one.
        for id in ["noaa/BOS1130", "noaa/PUG1717", "noaa/PUG1527"] {
            try assertLines(id, .hidden, threshold: 0.5)
            try assertLines(id, .zero, threshold: 0)
        }
        XCTAssertNil(CurrentStationRecord.record(id: "noaa/ACT1616")?.minorConstituents, "the fixture is one-axis")
        try assertLines("noaa/ACT1616", .pair(0.5), threshold: 0.5)
        try assertLines("noaa/ACT1616", .zero, threshold: 0)
    }

    /// A subordinate keeps the pair even where its reference has cross-flow: it reduces from the
    /// reference's major-axis events, so its curve is its full speed.
    func testASubordinateOfAStationWithCrossFlowKeepsThePair() throws {
        let station = try XCTUnwrap(CurrentStationRecord.all.first { $0.referenceRecord?.hasCrossFlow == true })
        let now = vancouverMidnight(2026, 8, 11)
        XCTAssertEqual(station.cardGraph(at: now, unit: "kn", threshold: 0.5).slackLines, .pair(0.5))
        for point in station.engineStation.speeds(from: now, to: now.addingTimeInterval(86_400), step: 600) {
            XCTAssertEqual(point.magnitude, abs(point.speed), accuracy: 1e-9)
        }
    }

    /// An online gate has no model and keeps the pair on its projection.
    func testAnOnlineGateKeepsThePair() {
        let start = vancouverMidnight(2026, 8, 11)
        let times = (0...192).map { start.timeIntervalSince1970 + Double($0) * 900 }
        let window = ChsOnlineWindow(stationID: "test", iwlsName: "Test", timezone: "America/Vancouver", fetchedAt: start,
                                     start: start, end: start.addingTimeInterval(192 * 900),
                                     floodDirection: 0, ebbDirection: 180, times: times,
                                     speeds: times.map { _ in 1 }, magnitudes: times.map { _ in 2 }, directions: times.map { _ in 60 })
        let now = start.addingTimeInterval(86_400)
        XCTAssertEqual(window.cardGraph(at: now, unit: "kn", threshold: 0.5).slackLines, .pair(0.5))
        XCTAssertEqual(TimelineData.build(onlinePoints: window.points, tz: .gmt, lat: 49, lon: -123,
                                          now: now, anchor: start, threshold: 0.5).slackLines, .pair(0.5))
    }

    /// The reason for the rule (current-charts §10): at Turn Point the curve can sit inside a 2 kn
    /// pair for over an hour with the water over 2 kn.
    func testTheCurveAtTurnPointHidesWaterOverTheThreshold() throws {
        let station = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/PUG1717"))
        let start = vancouverMidnight(2027, 1, 2)
        let hidden = station.engineStation.speeds(from: start, to: start.addingTimeInterval(86_400), step: 600)
            .filter { abs($0.speed) < 2 && $0.magnitude > 2 }
        XCTAssertGreaterThan(hidden.count, 6)
    }

    /// The fit holds the pair while scrubbing, not only at opening: a threshold above the day's
    /// peak would otherwise contract away on the first frame and pin the pair to the plot edges.
    @MainActor func testScrubbingKeepsTheThresholdPairInsideTheFit() throws {
        let anchor = vancouverMidnight(2026, 8, 11)
        let now = anchor.addingTimeInterval(15 * 3600)
        let oneAxis = try XCTUnwrap(CurrentStationRecord.record(id: "noaa/ACT1616"))
        let store = TimelineWindowStore(source: .current(oneAxis, threshold: 10))
        store.start(anchor: anchor, now: now)
        store.focus(now, viewportPts: 400)
        // A rescale glides in over display-link frames; give one time to land.
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(store.scale).maxAbsCur, 10 * 1.05 - 1e-9)
    }
}
