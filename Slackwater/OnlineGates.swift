// Slackwater — GPL v3. Online gates: fetched, never fitted. The one-per-gate
// window fetch, its on-disk store, and the readings a card and a strip take
// off a fetched window.
import Foundation
import SlackwaterKit

func incompleteOnlineRequestIsForToday(anchor: Date?, today: Date, tz: TimeZone) -> Bool {
    anchor.map { dayLocal($0, tz) == today } ?? true
}

extension ChsFitService {
    /// The span one fetch covers: `Timeline.window`'s start for the anchor —
    /// back-padded like every window (#67 item 1), never re-derived here — and
    /// `Timeline.onlineFetchDays` forward of it, four strips' worth, so ordinary
    /// paging lands in cache instead of on the network.
    ///
    /// Split out of `fetchOnlineWindow` only so it can be tested: everything
    /// around it in that function needs IWLS, which would leave the anchored
    /// branch — the one a date picker will use — shipping unexercised.
    nonisolated static func onlineFetchSpan(anchor: Date?, today: Date) -> (start: Date, end: Date) {
        let from = anchor ?? today
        return (Timeline.window(anchor: from).start,
                from.addingTimeInterval(Timeline.onlineFetchDays * 86_400))
    }

    /// Pair the original IWLS vectors with the signed projection at each timestamp.
    nonisolated static func onlineVectors(speeds: [ChsSample], dirs: [ChsSample], flood: Double)
        -> (projected: [ChsSample], magnitudes: [Double], directions: [Double])? {
        let valid: (ChsSample) -> Bool = { $0.t.isFinite && abs($0.t) < Double(Int64.max) && $0.v.isFinite }
        let validDirections = dirs.filter(valid)
        let speedByTime = Dictionary(speeds.filter { valid($0) && $0.v >= 0 }.map { (Int64($0.t.rounded()), $0.v) }, uniquingKeysWith: { a, _ in a })
        let uniqueSpeeds = speedByTime.map { ChsSample(t: Double($0.key), v: $0.value) }.sorted { $0.t < $1.t }
        let directionByTime = Dictionary(validDirections.map { (Int64($0.t.rounded()), $0.v) }, uniquingKeysWith: { a, _ in a })
        let uniqueDirections = directionByTime.map { ChsSample(t: Double($0.key), v: $0.value) }.sorted { $0.t < $1.t }
        let projected = project(speeds: uniqueSpeeds, dirs: uniqueDirections, floodDirection: flood)
        if projected.isEmpty { return uniqueSpeeds.isEmpty ? nil : ([], [], []) }
        let magnitudes = projected.compactMap { speedByTime[Int64($0.t.rounded())] }
        let directions = projected.compactMap { directionByTime[Int64($0.t.rounded())] }
        guard magnitudes.count == projected.count, directions.count == projected.count,
              magnitudes.allSatisfy({ $0.isFinite && $0 >= 0 }), directions.allSatisfy(\.isFinite) else { return nil }
        return (projected, magnitudes, directions)
    }

    /// Retain measured speeds when one or more bearings are missing.
    nonisolated static func fillSingleOnlineGaps(
        projected: [ChsSample], magnitudes: [Double], directions: [Double],
        measuredSpeeds: [ChsSample], flood: Double
    ) -> (projected: [ChsSample], magnitudes: [Double], directions: [Double?]) {
        guard projected.count == magnitudes.count, projected.count == directions.count else {
            return (projected, magnitudes, directions.map { Optional($0) })
        }
        let validSpeeds = measuredSpeeds.filter { $0.t.isFinite && abs($0.t) < Double(Int64.max) && $0.v.isFinite && $0.v >= 0 }
        let byTime = Dictionary(validSpeeds.map { (Int64($0.t.rounded()), $0.v) }, uniquingKeysWith: { first, _ in first })
        let measuredTimes = byTime.keys.sorted()
        var samples: [ChsSample] = [], speeds: [Double] = [], bearings: [Double?] = []
        guard let first = projected.first, let last = projected.last else {
            return (measuredTimes.map { ChsSample(t: Double($0), v: 0) },
                    measuredTimes.compactMap { byTime[$0] }, measuredTimes.map { _ in nil })
        }
        for key in measuredTimes where Double(key) < first.t {
            samples.append(ChsSample(t: Double(key), v: 0))
            speeds.append(byTime[key]!)
            bearings.append(nil)
        }
        for i in projected.indices {
            let step = ChsOnlineWindow.sampleInterval * 1000
            if i > 0, projected[i].t - projected[i - 1].t > step {
                let previous = projected[i - 1], next = projected[i]
                for key in measuredTimes {
                    let time = Double(key)
                    let grid = (time - previous.t) / step
                    guard time > previous.t, time < next.t, abs(grid - grid.rounded()) < 1e-6,
                          let magnitude = byTime[key] else { continue }
                    let fraction = (time - previous.t) / (next.t - previous.t)
                    let estimate = previous.v + (next.v - previous.v) * fraction
                    let signed = max(-magnitude, min(magnitude, estimate))
                    samples.append(ChsSample(t: time, v: signed))
                    speeds.append(magnitude)
                    bearings.append(nil)
                }
            }
            samples.append(projected[i]); speeds.append(magnitudes[i]); bearings.append(directions[i])
        }
        for key in measuredTimes where Double(key) > last.t {
            samples.append(ChsSample(t: Double(key), v: 0))
            speeds.append(byTime[key]!)
            bearings.append(nil)
        }
        return (samples, speeds, bearings)
    }

    nonisolated static func onlineRuns(_ projected: [ChsSample]) -> [Range<Int>] {
        guard !projected.isEmpty else { return [] }
        var runs: [Range<Int>] = []
        var start = 0
        for i in 1..<projected.count where projected[i].t - projected[i - 1].t > ChsOnlineWindow.sampleInterval * 1000 {
            if i - start > 1 { runs.append(start..<i) }
            start = i
        }
        if projected.count - start > 1 { runs.append(start..<projected.count) }
        return runs
    }

    nonisolated static func onlineCoveredWindow(_ blocks: [ChsOnlineWindow], anchor: Date, name: String,
                                              predictionEnd: Date? = nil) throws -> ChsOnlineWindow {
        guard let window = blocks.first(where: { $0.covers(anchor: anchor, predictionEnd: predictionEnd) }) else {
            throw ChsError.incomplete("\(name): IWLS returned incomplete current predictions")
        }
        return window
    }

    nonisolated static func shortOnlineEnd(_ windows: [ChsOnlineWindow], speeds: [ChsSample],
                                          directions: [ChsSample], requestedStart: Date,
                                          requestedEnd: Date) -> Date? {
        guard windows.count == 1, let window = windows.first, window.start == requestedStart,
              window.end.addingTimeInterval(ChsOnlineWindow.sampleInterval) < requestedEnd else { return nil }
        let endMillis = window.end.timeIntervalSince1970 * 1000
        let speedTimes = Set(speeds.lazy.filter { $0.v.isFinite && $0.v >= 0 }.map(\.t))
        let directionTimes = Set(directions.lazy.filter { $0.v.isFinite }.map(\.t))
        let startMillis = requestedStart.timeIntervalSince1970 * 1000
        let grid = stride(from: startMillis, through: endMillis, by: ChsOnlineWindow.sampleInterval * 1000)
        guard speeds.lazy.map(\.t).max() == endMillis,
              directions.lazy.map(\.t).max() == endMillis,
              grid.allSatisfy({ speedTimes.contains($0) && directionTimes.contains($0) }) else { return nil }
        return window.end
    }

    /// The fit-reject gates (`ChsCurrentGateInfo.isOnline`) get no on-device fit
    /// — only official wcsp1/wcdp1 predictions, `Timeline.onlineFetchDays` forward
    /// of `anchor` (today unless a caller says otherwise) and back-padded like
    /// the strip, resolved/projected exactly like `fitCurrent` but served as
    /// fetched samples rather than harmonic constituents. No queue, no yield
    /// point: these gates never join the fit queue, so there is nothing to
    /// step aside for — a throw here is the whole story, and
    /// `OnlineGateDetailView` shows the honesty card on it.
    ///
    /// Persists the window itself (never just returns it for the caller to
    /// save) and bumps `onlineFetchStamp` on a successful save — one seam,
    /// so every caller, today's and any future one, gets the same
    /// "the fetch landed" signal without re-deriving it.
    ///
    /// Returns the stored block this fetch merged into — never narrower than
    /// the disk's copy of this span. Only a failed disk write falls back to
    /// the bare fetched block.
    ///
    /// ONE fetch per gate at a time. The picker's speculative prefetch and the
    /// user's own fetch of the week they landed on are both fetches of the same
    /// file, and run concurrently they interleave a read-modify-write: disjoint
    /// blocks coexist on disk (#67 item 4), so the store keeps both, but two
    /// concurrent read-modify-writes of one file still lose ONE of the two
    /// fetches. A second caller joins the fetch already running instead of
    /// starting its own, which also spares the duplicate 30-day round trip —
    /// and is what the coalescing below is for.
    ///
    /// ponytail: coalescing is by gate, NOT by gate+span — a joiner gets the
    /// span the in-flight fetch asked for, which may not cover it. That path
    /// ends on the honesty card whose "Try again" fetches the parked anchor,
    /// so it is recoverable; key the span in too if that ever reads as a bug.
    ///
    /// Main-actor, like every caller, so the prefetch loop takes a gate off
    /// `onlinePending` and marks it `.fetching` without a suspension between.
    /// A hop there would leave it idle and unqueued for a turn, which reads as
    /// no work to the download counts and to the background task's completion
    /// poll. A tap starts its fetch a turn later, so it goes through
    /// `startOnlineWork`, which holds the gate across that turn.
    static func fetchOnlineWindow(for gate: ChsCurrentGateInfo,
                                  from anchor: Date?, automatic: Bool = false) async throws -> ChsOnlineWindow {
        try await fetchOnlineUpdate(for: gate, from: anchor ?? todayLocal(gate.tz)) { from in
            try await shared.onlineFetchTask(for: gate, from: from, automatic: automatic).value
        }
    }

    /// Work that fetches `gate` in a new Task, for a tap or the detail view's
    /// own fetches. The Task runs a turn later, so the gate is held from this turn until the work ends
    /// (`onlineHolds`). Every path releases it: the release is the Task's own.
    static func startOnlineWork(for gate: ChsCurrentGateInfo,
                                _ work: @escaping @MainActor () async -> Void) {
        shared.holdOnline(gate)
        Task { @MainActor in
            defer { shared.releaseOnline(gate.id) }
            await work()
        }
    }

    /// A date-specific fetch must also replace any today refresh it displaced.
    /// `fetch` is main-actor so calling it is not a hop (`fetchOnlineWindow`).
    /// The gate is held for the whole update: the first fetch returns it to
    /// idle a turn before this resumes to start the one for today.
    static func fetchOnlineUpdate(for gate: ChsCurrentGateInfo, from anchor: Date,
                                  fetch: @MainActor (Date) async throws -> ChsOnlineWindow) async throws -> ChsOnlineWindow {
        shared.holdOnline(gate)
        defer { shared.releaseOnline(gate.id) }
        let result: Result<ChsOnlineWindow, Error>
        do {
            result = .success(try await fetch(anchor))
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            guard case .incomplete = error as? ChsError else { throw error }
            result = .failure(error)
        }
        let today = todayLocal(gate.tz)
        let predictionEnd = shared.onlinePredictionEnds[gate.id]
        if anchor != today, (try? result.get().covers(anchor: today, predictionEnd: predictionEnd)) != true,
           ChsModelStore.loadOnline(gate.id)?.block(covering: today, predictionEnd: predictionEnd) == nil {
            _ = try? await fetch(today)
        }
        return try result.get()
    }

    /// The check-and-set, on the main actor so it is atomic: an existing handle
    /// is joined, otherwise one is registered before this returns. The task
    /// clears its own entry on the way out — success, failure or throw.
    @MainActor
    private func onlineFetchTask(for gate: ChsCurrentGateInfo,
                                 from anchor: Date?, automatic: Bool) throws -> Task<ChsOnlineWindow, Error> {
        guard !automatic || isFetchingOnline(gate.id) else { throw CancellationError() }
        if let existing = onlineFetch(for: gate.id) {
            if !automatic { retainOnline(gate) }
            return existing
        }
        beginOnlineFetch(gate)
        if !automatic { retainOnline(gate) }
        let task = Task { @MainActor in
            defer { ChsFitService.shared.setOnlineFetch(nil, for: gate.id) }
            do {
                let window = try await ChsFitService.runOnlineFetch(for: gate, from: anchor)
                finishOnlineFetch(gate.id)
                return window
            } catch {
                if Task.isCancelled {
                    onlineFetchCancelled(gate)
                } else if automatic,
                          ChsModelStore.loadOnline(gate.id)?.block(covering: todayLocal(gate.tz),
                                                                 predictionEnd: onlinePredictionEnds[gate.id]) != nil {
                    noteOnlineRefreshFailure(gate.id)
                } else if case .incomplete = error as? ChsError,
                          !incompleteOnlineRequestIsForToday(anchor: anchor, today: todayLocal(gate.tz), tz: gate.tz) {
                    // A missing different day must not stop today's automatic refresh.
                    noteOnlineRefreshFailure(gate.id, preserveIncompleteAttempts: true)
                } else {
                    let incomplete: Bool
                    if case .incomplete = error as? ChsError { incomplete = true } else { incomplete = false }
                    noteOnlineFailure(gate.id, error: Self.reason(error),
                                      permanent: ChsError.isPermanent(error) && !incomplete,
                                      maxAttempts: incomplete ? 3 : nil)
                }
                throw error
            }
        }
        setOnlineFetch(task, for: gate.id)
        return task
    }

    /// The fetch itself. Private: everything goes through `fetchOnlineWindow`,
    /// which is where the one-per-gate rule lives.
    private nonisolated static func runOnlineFetch(for gate: ChsCurrentGateInfo,
                                                  from anchor: Date?) async throws -> ChsOnlineWindow {
        let fetcher = IwlsFetcher()
        let list = try await fetcher.stationList()
        let station = try Self.resolve(name: gate.name, latitude: gate.latitude, longitude: gate.longitude,
                                       series: "wcsp1", in: list)
        let meta = try await fetcher.metadata(stationID: station.id)
        guard let flood = meta.floodDirection, let ebb = meta.ebbDirection else {
            throw ChsError.permanent("\(gate.name): IWLS metadata has no flood axis")
        }
        let (start, end) = Self.onlineFetchSpan(anchor: anchor, today: todayLocal(gate.tz))
        // Same absolute 7-day grid `chunkPlan` uses for the fit path — the
        // fetched span in days, ending at its own end, gives exactly the chunk
        // set covering start…end (up to 7 days of slop at the grid boundary,
        // same tradeoff the fit path already makes).
        let plan = Self.chunkPlan(days: end.timeIntervalSince(start) / 86_400, end: end)
        func readSeries(_ chunks: ArraySlice<ChsChunk>, using reader: IwlsFetcher, cache: Bool,
                        progress: ClosedRange<Int>) async throws -> (speeds: [ChsSample], directions: [ChsSample]) {
            let count = chunks.count * 2
            func report(_ done: Int) async {
                let value = progress.lowerBound + (progress.upperBound - progress.lowerBound) * done / max(count, 1)
                await MainActor.run { shared.setOnlineProgress(gate.id, done: value, total: 100) }
            }
            await report(0)
            var speeds: [ChsSample] = [], directions: [ChsSample] = []
            for (index, chunk) in chunks.enumerated() {
                speeds += try await reader.series("wcsp1", stationID: station.id, chunk: chunk, cacheEmpty: false, cache: cache)
                await report(index * 2 + 1)
                directions += try await reader.series("wcdp1", stationID: station.id, chunk: chunk, cacheEmpty: false, cache: cache)
                await report(index * 2 + 2)
            }
            return (speeds, directions)
        }

        func makeWindows(speeds: [ChsSample], directions dirs: [ChsSample]) throws
            -> (windows: [ChsOnlineWindow], shortEnd: Date?, newestSample: Date?) {
            try Task.checkCancellation()
            // Empty or unmatched IWLS series cannot establish coverage or a current vector.
            guard let rawVectors = Self.onlineVectors(speeds: speeds, dirs: dirs, flood: flood) else {
                IwlsFetcher.chunkCache.purge(station.id)
                throw ChsError.incomplete("\(gate.name): IWLS returned incomplete current predictions")
            }
            let vectors = Self.fillSingleOnlineGaps(projected: rawVectors.projected, magnitudes: rawVectors.magnitudes, directions: rawVectors.directions, measuredSpeeds: speeds, flood: flood)
            if zip(vectors.magnitudes, vectors.directions).contains(where: { $0.0 > 0 && $0.1 == nil }) {
                IwlsFetcher.chunkCache.purge(station.id)
            }
            let projected = vectors.projected
            // A chunk IWLS truncates mid-series (a short response, a gap at one
            // edge) must not be saved under the full requested start/end — that
            // would make `covers` pass on a window with a hole in it and
            // render a strip with a dead zone. Clamp to what actually came back,
            // symmetrically, so a truncated fetch honestly fails coverage instead.
            let windows = Self.onlineRuns(projected).compactMap { range -> ChsOnlineWindow? in
                let first = Date(timeIntervalSince1970: projected[range.lowerBound].t / 1000)
                let last = Date(timeIntervalSince1970: projected[range.upperBound - 1].t / 1000)
                guard first <= end, last >= start else { return nil }
                return ChsOnlineWindow(stationID: gate.id, iwlsName: station.officialName, timezone: gate.timezone,
                                       fetchedAt: .now, start: max(start, first), end: min(end, last),
                                       floodDirection: flood, ebbDirection: ebb,
                                       times: range.map { projected[$0].t / 1000 }, speeds: range.map { projected[$0].v },
                                       magnitudes: range.map { vectors.magnitudes[$0] }, directions: range.map { vectors.directions[$0] })
            }
            guard !windows.isEmpty else {
                IwlsFetcher.chunkCache.purge(station.id)
                throw ChsError.incomplete("\(gate.name): IWLS returned incomplete current predictions")
            }
            let shortEnd = Self.shortOnlineEnd(windows, speeds: speeds, directions: dirs,
                                               requestedStart: start, requestedEnd: end)
            let timestamps = [speeds.lazy.map(\.t).max(), dirs.lazy.map(\.t).max()]
            let newest = timestamps.compactMap { $0 }.max().map { Date(timeIntervalSince1970: $0 / 1000) }
            return (windows, shortEnd, newest)
        }

        let knownCutoff = await MainActor.run { shared.onlinePredictionEnds[gate.id] }
        let freshFetcher = IwlsFetcher(session: IwlsFetcher.cutoffConfirmationSession)
        let firstReader = knownCutoff == nil ? fetcher : freshFetcher
        let first = try await readSeries(plan[...], using: firstReader, cache: true, progress: 1...80)
        var fetched = try makeWindows(speeds: first.speeds, directions: first.directions)
        var disagreeingWindows: [ChsOnlineWindow] = []
        var furthestSample = fetched.newestSample
        var predictionEnd: Date?
        let desired = anchor ?? todayLocal(gate.tz)
        if let shortEnd = fetched.shortEnd, shortEnd != knownCutoff,
           let firstTail = plan.firstIndex(where: { $0.end >= shortEnd }),
           ChsModelStore.loadOnline(gate.id)?.blocks.contains(where: { $0.end > shortEnd }) != true {
            // The complete prefix already establishes coverage; only the tail can disprove the cutoff.
            let tailStart = plan[firstTail].start.timeIntervalSince1970 * 1000
            let earlierSpeeds = first.speeds.filter { $0.t < tailStart }
            let earlierDirections = first.directions.filter { $0.t < tailStart }
            var confirmations = 0
            for progress in [80...89, 89...99] {
                do {
                    let tail = try await readSeries(plan[firstTail...], using: freshFetcher,
                                                    cache: false, progress: progress)
                    let trial = try makeWindows(speeds: earlierSpeeds + tail.speeds,
                                                directions: earlierDirections + tail.directions)
                    furthestSample = [furthestSample, trial.newestSample].compactMap { $0 }.max()
                    if trial.shortEnd == shortEnd {
                        fetched = trial
                    } else {
                        disagreeingWindows = trial.windows
                        break
                    }
                } catch let error {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    break
                }
                confirmations += 1
            }
            if confirmations == 2 { predictionEnd = shortEnd }
        }
        let windows = fetched.windows + disagreeingWindows
        var saved: [ChsOnlineWindow] = []
        var saveError: Error?
        for window in windows {
            guard !Task.isCancelled else { break }
            do {
                saved.append(try ChsModelStore.saveOnline(window, retainingFrom: windows[0].start))
            } catch {
                saveError = error
                saved.append(window)
            }
        }
        let store = ChsModelStore.loadOnline(gate.id)
        let blocks = (store?.blocks ?? []) + saved
        let newestStored = blocks.map(\.end).max()
        let newestObserved = [newestStored, furthestSample].compactMap { $0 }.max()
        let confirmedEnd = predictionEnd ?? knownCutoff
        let storedCutoff = confirmedEnd.flatMap { date in
            store?.block(covering: desired, predictionEnd: date).map { _ in date }
        }
        let knownEnd = await MainActor.run {
            if let previous = shared.onlinePredictionEnds[gate.id], let newestObserved, newestObserved > previous {
                shared.onlinePredictionEnds[gate.id] = nil
            }
            if !Task.isCancelled, let storedCutoff, newestObserved == storedCutoff {
                shared.onlinePredictionEnds[gate.id] = storedCutoff
            }
            shared.bumpOnlineFetchStamp()
            return shared.onlinePredictionEnds[gate.id]
        }
        try Task.checkCancellation()
        if confirmedEnd != nil, storedCutoff == nil, let saveError { throw saveError }
        do {
            return try Self.onlineCoveredWindow(blocks, anchor: desired, name: gate.name, predictionEnd: knownEnd)
        } catch {
            IwlsFetcher.chunkCache.purge(station.id)
            throw error
        }
    }
}

extension ChsModelStore {
    /// The prune cut is bounded backward retention (#67 item 6): blocks age out
    /// at the first save after they fall behind today − onlineRetentionDays. The
    /// min(_, window.start) guard is what keeps the cut from discarding data the
    /// incoming fetch itself covers, or a picked old week would be deleted by
    /// its own save and refetch forever.
    ///
    // ponytail: no forward cap. A 30-day block is ~2880 samples (~90KB JSON);
    // someone who pages a year out accumulates ~1MB on a gate they evidently
    // care about, and -chsResetModels already clears it. Add a cap when a real
    // file gets big.
    @discardableResult
    static func saveOnline(_ window: ChsOnlineWindow, retainingFrom: Date? = nil) throws -> ChsOnlineWindow {
        let tz = TimeZone(identifier: window.timezone) ?? .current
        let cut = min(todayLocal(tz).addingTimeInterval(-Timeline.onlineRetentionDays * 86_400),
                      retainingFrom ?? window.start)
        let blocks = (loadOnline(window.stationID)?.blocks ?? [])
            + (loadLegacyOnline(window.stationID)?.blocks ?? [])
        let store = ChsOnlineStore(stationID: window.stationID, blocks: blocks)
            .inserting(window, prunedBefore: cut)
        try Task.checkCancellation()
        let url = onlineUrl(window.stationID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(store).write(to: url, options: .atomic)
        WidgetReload.trigger()
        return store.block(spanning: window) ?? window
    }
}

extension ChsOnlineWindow {
    /// Does the stored window cover the FULL strip `Timeline` would build for
    /// `anchor`? The window is computed by `Timeline.window`, never re-derived
    /// here — a second derivation drifts, and the failure mode is this
    /// returning true for a window with a hole in it, which renders as a
    /// strip with a dead zone.
    func covers(anchor: Date, predictionEnd: Date? = nil) -> Bool {
        let need = Timeline.window(anchor: anchor)
        let requiredEnd = min(need.end, predictionEnd ?? need.end)
        return requiredEnd >= anchor && start <= need.start && end >= requiredEnd
    }

    func shortCoverageEnd(anchor: Date, through instant: Date) -> Date? {
        let span = Timeline.window(anchor: anchor)
        guard end < span.end, end >= instant, covers(anchor: anchor, predictionEnd: end) else { return nil }
        return end
    }

    /// The list/search card's reading: nearest official sample to `now` (a card
    /// tolerates half a sample interval of slop; `OnlineGateDetailView`'s scrub is where
    /// interpolating the drawn curve earns its keep), and the next event from
    /// the same fetched series `sampleEvents` scans — the same shape
    /// `CurrentStationRecord.cardState(at:)` returns for a fitted gate, so the
    /// card rendering doesn't need to know which kind of gate it's reading.
    func cardState(at now: Date) -> CurrentCardState {
        let point = points.min { abs($0.time.timeIntervalSince(now)) < abs($1.time.timeIntervalSince(now)) }
            ?? CurrentPoint(time: now, speed: 0)
        let next = sampleEvents(points).lazy.filter { $0.time > now }.first { event in
            !currentEventsMatchingWater(self, events: [event]).isEmpty
        }
        return CurrentCardState(point: point, flood: floodDirection, ebb: ebbDirection, next: next)
    }
}

extension ChsOnlineStore {
    /// The one block covering `anchor`'s whole strip, or nil — never a stitch
    /// across a gap.
    func block(covering anchor: Date, predictionEnd: Date? = nil) -> ChsOnlineWindow? {
        blocks.first { $0.covers(anchor: anchor, predictionEnd: predictionEnd) }
    }

    func shortBlock(covering anchor: Date, through instant: Date) -> ChsOnlineWindow? {
        blocks.first { $0.shortCoverageEnd(anchor: anchor, through: instant) != nil }
    }

    /// A coverage question, like `covers`: the block covering `today` should
    /// reach a full fetch ahead, so the stored month never runs down while the
    /// app has signal. Half a day of slack absorbs a fetch clamped to its last
    /// sample; yesterday's fetch falls a whole day short. Low Data Mode
    /// fetches only a station missing today.
    func needsRefresh(today: Date, lowData: Bool = false, predictionEnd: Date? = nil) -> Bool {
        guard let block = block(covering: today, predictionEnd: predictionEnd) else { return true }
        let reach = today.addingTimeInterval((Timeline.onlineFetchDays - 0.5) * 86_400)
        return !lowData && block.end < reach
    }

    /// The block whose reach the person cares about: the one covering today,
    /// else the latest that began by today, which reads as expired. A later
    /// block would name a date past a gap, so with only those it is nil and
    /// reads as not downloaded.
    func reachBlock(today: Date, predictionEnd: Date? = nil) -> ChsOnlineWindow? {
        block(covering: today, predictionEnd: predictionEnd) ?? blocks.last { $0.start <= today }
    }
}
