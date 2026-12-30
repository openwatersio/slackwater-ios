// Slackwater — GPL v3. The CHS fit orchestrator: what downloads without being
// asked, the download queue that runs it, and the fetch → fit → stored model
// run itself. No region UX — the stations near a fix auto-fit in the
// background; each one lands as its fit completes.
import Combine
import Foundation
import SlackwaterIWLS
import SlackwaterKit

/// True when launched with `-networkKillSwitch` (UI tests' honest airplane-mode
/// stand-in: every IWLS request throws before the socket).
let networkKillSwitch: Bool = {
#if DEBUG
    if NSClassFromString("XCTestCase") != nil && !IwlsFetcher.usesFixture { return true }
#endif
    return CommandLine.arguments.contains("-networkKillSwitch")
}()

private let onlineIncompleteCooldown: TimeInterval = 86_400

func onlineCacheChangedAfterFailure(modified: Date?, retryAfter: Date) -> Bool {
    modified.map { $0 > retryAfter.addingTimeInterval(1 - onlineIncompleteCooldown) } ?? false
}

func legacyOnlineNeedsRefresh(vector: ChsOnlineStore?, legacy: ChsOnlineStore?, today: Date) -> Bool {
    vector?.block(covering: today) == nil && legacy?.blocks.contains { $0.end >= today } == true
}

/// Where a CHS station stands. Stored models load synchronously at init, so a
/// previously fitted station is `.fitted` before the first frame — offline.
enum ChsState {
    case pending      // queued: no model yet, waiting its turn
    case fitting
    case failed       // another attempt would get the same answer
    case fitted(TideStationRecord)
    case preview(ChsTidePreview)
}

/// Same four states for a validated current gate — the fitted payload is a
/// CurrentStationRecord, so the gate rides the NOAA current view path.
enum ChsCurrentState {
    case pending
    case fitting
    case failed
    case fitted(CurrentStationRecord)
}

@MainActor
final class ChsFitService: ObservableObject {
    static let shared = ChsFitService()

    /// The download queue — ordering, status and progress for every CHS
    /// station (ChsQueue, the port of the web's offlineSync store). The fitted
    /// records live beside it; the queue owns status, so there is exactly one
    /// place a station's state can disagree with itself: none.
    @Published private(set) var queue = ChsQueue()
    @Published private(set) var observedSecondsPerRequest = 2.5
    @Published private(set) var modelRevision = 0

    /// Readable (the map's pin-tone resolve reads it beside `currentRecords`);
    /// written only by the fit run.
    private(set) var tideRecords: [String: TideStationRecord] = [:]
    @Published private(set) var tidePreviews: [String: ChsTidePreview] = [:]
    /// Published: a gate's record is REPLACED in place when the provisional fit
    /// refines to the final one, and any open detail has to follow it.
    @Published private(set) var currentRecords: [String: CurrentStationRecord] = [:]
    /// Gates whose current record is the 60-day fast answer, not the full
    /// model. Published for the same reason.
    @Published private(set) var provisional: Set<String> = []
    /// Gates whose saved fit came from an earlier recipe, whether or not a refit is due.
    @Published private(set) var outdatedGates: Set<String> = []
    /// Bumped whenever an online gate's fetched window is saved
    /// (`fetchOnlineWindow`, below). An online gate has no `currentRecords`
    /// entry to publish — its data lives on disk (`ChsModelStore.loadOnline`)
    /// — so this is the fit-landing signal's stand-in: a card holding a
    /// stale disk read (opened before the fetch, still on screen after)
    /// reloads off this the same way a fitted card re-renders off
    /// `currentRecords` changing.
    @Published private(set) var onlineFetchStamp = 0

    /// The online fetch in flight for each gate, so a gate never has two.
    /// Keyed by gate id rather than one global handle: two gates' fetches are
    /// independent — different station, different file, different returned
    /// window — and a single handle would both serialise them and hand gate B's
    /// caller gate A's window. Read and written only on the main actor, which
    /// is what makes the check-and-set atomic. See `fetchOnlineWindow`.
    private var onlineFetches: [String: Task<ChsOnlineWindow, Error>] = [:]

    /// The accessors the online-gate coalescing rides (`fetchOnlineWindow`,
    /// OnlineGates.swift) — methods rather than direct access, so the stored
    /// state stays private to this file and every touch stays on the main
    /// actor by construction.
    func onlineFetch(for id: String) -> Task<ChsOnlineWindow, Error>? { onlineFetches[id] }
    func setOnlineFetch(_ task: Task<ChsOnlineWindow, Error>?, for id: String) {
        onlineFetches[id] = task
        // A refit waits for these too.
        if task == nil { pump() }
    }
    func bumpOnlineFetchStamp() { onlineFetchStamp += 1 }

    // Re-established from IWLS after relaunch rather than inferred from disk coverage.
    var onlinePredictionEnds: [String: Date] = [:]

    func observeRequest(seconds: TimeInterval) {
        observedSecondsPerRequest += 0.2 * (max(seconds, 2.5) - observedSecondsPerRequest)
    }

    enum OnlineFetchState: Equatable {
        case idle
        case fetching
        case deferred(Date)
        case failed(String)
    }

    @Published private(set) var onlineStates: [String: OnlineFetchState] = [:]
    @Published private(set) var onlineProgress: [String: Double] = [:]
    private var onlineAttempts: [String: Int] = [:]
    private var onlineIncompleteAttempts: [String: Int] = [:]
    nonisolated static let incompleteRetryKey = "slackwater.onlineIncompleteRetryAfter"
    private var onlineIncompleteRetryAfter: [String: Date] = [:] {
        didSet { UserDefaults.standard.set(onlineIncompleteRetryAfter, forKey: Self.incompleteRetryKey) }
    }
    private var onlineRetryTimers: [String: Task<Void, Never>] = [:]
    /// The station-local day of each gate's last automatic fetch. A station
    /// that still covers today refreshes at most once on that day, so a
    /// failing or short refresh never turns into a retry loop.
    private var onlineRefreshedOn: [String: Date] = [:]
    /// Published because the download count's total reads it: a gate desired
    /// while offline joins the total without any fetch state changing.
    @Published private var onlineDesired: [String: ChsCurrentGateInfo] = [:]
    private var requestedDownloads: Set<String> = []

    /// UI-test hook: `-chsFitOnly <id,id>` scopes the fit run to those station
    /// ids — a REAL live fit, bounded to one gate's fetch time.
    private static let fitOnly: Set<String>? = {
        guard let at = CommandLine.arguments.firstIndex(of: "-chsFitOnly"),
              CommandLine.arguments.indices.contains(at + 1) else { return nil }
        return Set(CommandLine.arguments[at + 1].split(separator: ",").map { StationSuccessors.resolve(String($0)) })
    }()

    /// UI-test hook: `-chsFailOnly <id,id>` marks jobs `.failed` at launch.
    private static let failOnly: Set<String> = {
        guard let at = CommandLine.arguments.firstIndex(of: "-chsFailOnly"),
              CommandLine.arguments.indices.contains(at + 1) else { return [] }
        return Set(CommandLine.arguments[at + 1].split(separator: ",").map { StationSuccessors.resolve(String($0)) })
    }()

    private static let deferOnly: Set<String> = {
        guard let at = CommandLine.arguments.firstIndex(of: "-chsDeferOnly"),
              CommandLine.arguments.indices.contains(at + 1) else { return [] }
        return Set(CommandLine.arguments[at + 1].split(separator: ",").map { StationSuccessors.resolve(String($0)) })
    }()

    private var started = false
    private var running = false
    private var fitTask: Task<Void, Never>?
#if os(watchOS)
    private var downloadsActive = false
#else
    private var downloadsActive = true
#endif
    private var retryTimer: Task<Void, Never>?
    /// The due time `retryTimer` is sleeping for. A pump that finds the same
    /// earliest retry keeps the timer: re-arming would restart the whole backoff
    /// under a pinned Debug clock, which never shows time remaining.
    private var retryTimerDue: Date?
    private var connectivity: AnyCancellable?
    private var dataMode: AnyCancellable?
    private var onlinePending: [ChsCurrentGateInfo] = []
    private var onlinePreferred: [String] = []
    private var onlineOrigin: (lat: Double, lon: Double)?
    /// Published because `onlinePosition` counts the running fetch ahead of
    /// every pending gate. Not a queue membership: a gate is queued only while
    /// it is in `onlinePending`, or idle, held and uncovered (`onlineHolds`), and
    /// the loop marks it `.fetching` in the same turn it leaves the queue (see
    /// `fetchOnlineWindow`).
    @Published private var onlineRunning = false
    /// Gates a caller has committed to fetching, counted by caller. A held gate
    /// not yet covered for today counts as work in the download counts, whatever
    /// its last fetch did; its row reads "Queued" only while it is idle: a
    /// tap starts its fetch a turn later, and a fetch for another week leaves the
    /// gate idle for a turn before its follow-up for today (`fetchOnlineUpdate`).
    /// Without the hold the gate reads as no work then, and the background
    /// task's completion poll can end the task. Holding a gate takes it out of
    /// the prefetch queue, and the prefetch does not queue it again while held:
    /// otherwise the loop could fetch today's week first, and the caller's fetch
    /// for another week would join that one (coalescing is by gate). If the
    /// prefetch wanted it meanwhile, the last release queues it (`requeue`).
    @Published private var onlineHolds: [String: (gate: ChsCurrentGateInfo, count: Int, requeue: Bool)] = [:]

    /// How far out the queue is currently allowed to walk, and the stations
    /// the list was rendering when the question was last framed.
    ///
    /// The tier PERSISTS (`AppGroup.downloadTierKey`, written in `accept`,
    /// restored in `init`). The spec calls the widest one "a preference, not a
    /// job", and a switch labelled "keep downloading" that reverts to off on
    /// every cold launch cannot keep that word. It is also what makes an
    /// accepted tier resume: `init` re-seeds saved and requested jobs,
    /// so without the restored ceiling a station queued at `.nearby` and
    /// interrupted would simply never be re-adopted.
    @Published private(set) var tier: DownloadTier = .inView
    @Published private(set) var allCurrentsSelected = false
    private var cancelledDownloads: Set<String> = []
    private var tierJobs: [DownloadTier: [ChsJob]] = [:]
    private var tierOnlineGates: [DownloadTier: [ChsCurrentGateInfo]] = [:]
    @Published private(set) var cohort = DownloadCohort()
    @Published private var answeredAreas: Set<String> = []
    @Published private var answeredWithoutLocation = false
    /// How many stations the next tier would add — the offer's number. Kept
    /// as a stored value recomputed at the end of `adopt()` and in
    /// `captureCohort()`, not a computed property: a view observes this
    /// through `@Published` and would otherwise re-run a haversine scan over
    /// every candidate on each body evaluation while a download is in flight.
    @Published private(set) var remainingBeyondCohort = 0

    /// The first nine jobs lead; unconstrained paths continue through every station within 150 km.
    static let autoFitPorts = 6
    static let autoFitGates = 3
    nonisolated static let autoFitRadiusKm = 150.0

    /// Every CHS station the app could fit, ports and validated gates. The
    /// online (fit-reject) gates are excluded here, at the source every job —
    /// auto-fit and opened-by-hand alike — is drawn from (`autoFitSet` below,
    /// and `promote`'s add-if-missing): they never get an on-device model, so
    /// there is no fit for them to wait in line for (online-gates spec §1,
    /// `ChsCurrentGateInfo.isOnline`'s "never queued").
    private static let candidates: [ChsJob] = {
        var jobs = ChsStationInfo.all.map {
            ChsJob(id: $0.id, name: $0.name, region: $0.region, isCurrent: false,
                   latitude: $0.latitude, longitude: $0.longitude, fitDays: tideFitDays)
        }
        jobs += ChsCurrentGateInfo.all.filter { !$0.isOnline }.map {
            ChsJob(id: $0.id, name: $0.name, region: $0.region, isCurrent: true,
                   latitude: $0.latitude, longitude: $0.longitude, fitDays: $0.fitDays)
        }
        return jobs.filter { fitOnly?.contains($0.id) ?? true }
    }()

    private static let candidateIDs: Set<String> = Set(candidates.map(\.id))

    /// Online gates use the same radius and Low Data Mode brake as fitted jobs.
    static func autoPrefetchGates(lat: Double, lon: Double,
                                  constrained: Bool = false) -> [ChsCurrentGateInfo] {
        let gates = ChsCurrentGateInfo.all
            .filter { $0.isOnline && distanceKm($0.latitude, $0.longitude, lat, lon) <= autoFitRadiusKm }
            .sorted {
                let a = distanceKm($0.latitude, $0.longitude, lat, lon)
                let b = distanceKm($1.latitude, $1.longitude, lat, lon)
                return a == b ? $0.id < $1.id : a < b
            }
        return constrained ? Array(gates.prefix(autoFitGates)) : gates
    }

    /// The stations a fix downloads: those the active tier admits, nearest
    /// first. The cohort is always admitted — a station on screen is being
    /// looked at, and a ceiling must never evict it.
    ///
    /// `tier` defaults to `.everything` (bounded at `autoFitRadiusKm`), NOT
    /// `.inView`: every caller that does not pass a tier explicitly —
    /// `adopt` is the only one that does — is preserving today's
    /// unconstrained auto-fit behaviour, and `.inView` with an empty cohort
    /// downloads nothing.
    static func autoFitSet(lat: Double, lon: Double, constrained: Bool = false,
                           tier: DownloadTier = .everything,
                           cohort: Set<String> = []) -> [ChsJob] {
        func byDistance(_ jobs: [ChsJob]) -> [ChsJob] {
            jobs.sorted {
                let a = distanceKm($0.latitude, $0.longitude, lat, lon)
                let b = distanceKm($1.latitude, $1.longitude, lat, lon)
                return a == b ? $0.id < $1.id : a < b
            }
        }
        let admitted = candidates.filter {
            tier.admits($0, from: (lat, lon), cohort: cohort)
        }
        let ports = byDistance(admitted.filter { !$0.isCurrent })
        let gates = byDistance(admitted.filter { $0.isCurrent })
        let budgeted = Array(ports.prefix(autoFitPorts)) + Array(gates.prefix(autoFitGates))
        guard !constrained else { return budgeted }
        return budgeted + Array(gates.dropFirst(autoFitGates)) + Array(ports.dropFirst(autoFitPorts))
    }

    /// The CHS artifacts behind favorite rows. NOAA rows are bundled; derived
    /// gates ride their reference port; online gates need a fetched window.
    static func favoriteDownloads(_ ids: [String])
        -> (jobIDs: [String], online: [ChsCurrentGateInfo]) {
        var jobIDs: [String] = []
        var online: [ChsCurrentGateInfo] = []
        for id in ids {
            guard let item = StationItem.byId[id] else { continue }
            switch item {
            case .tide, .current: continue
            case .chs(let port):
                if !jobIDs.contains(port.id) { jobIDs.append(port.id) }
            case .chsGate(let gate):
                if !jobIDs.contains(gate.reference) { jobIDs.append(gate.reference) }
            case .chsCurrent(let gate):
                if gate.isOnline {
                    if !online.contains(where: { $0.id == gate.id }) { online.append(gate) }
                } else if !jobIDs.contains(gate.id) {
                    jobIDs.append(gate.id)
                }
            }
        }
        return (jobIDs, online)
    }

    init(onlineStatus: Published<Bool>.Publisher = Connectivity.shared.$online) {
        ChsModelStore.resetIfRequested()
        ChsModelStore.migrateFiles()
        let now = appNow()
        onlineIncompleteRetryAfter = (UserDefaults.standard.dictionary(forKey: Self.incompleteRetryKey) as? [String: Date] ?? [:])
            .filter { $0.value > now && $0.value <= now.addingTimeInterval(onlineIncompleteCooldown) }
        UserDefaults.standard.set(onlineIncompleteRetryAfter, forKey: Self.incompleteRetryKey)
        for id in onlineIncompleteRetryAfter.keys {
            onlineStates[id] = .failed("IWLS returned incomplete current predictions")
        }
        // Before anything adopts: `adopt` reads `tier` to decide what the
        // queue may take, and the first call can arrive from the list's
        // `.task` a moment after this returns.
        tier = AppGroup.defaults.string(forKey: AppGroup.downloadTierKey)
            .flatMap(DownloadTier.init(rawValue:)) ?? .inView
        allCurrentsSelected = AppGroup.defaults.bool(forKey: AppGroup.downloadAllCurrentsKey)
        let savedAreas = AppGroup.defaults.stringArray(forKey: AppGroup.answeredDownloadAreasKey) ?? []
        let areas = StationSuccessors.remap(savedAreas)
        answeredAreas = Set(areas)
        if areas != savedAreas {
            AppGroup.defaults.set(areas, forKey: AppGroup.answeredDownloadAreasKey)
        }
        let cancelled = AppGroup.defaults.stringArray(forKey: AppGroup.cancelledDownloadsKey) ?? []
        let requested = AppGroup.defaults.stringArray(forKey: AppGroup.requestedDownloadsKey) ?? []
        cancelledDownloads = Set(StationSuccessors.remap(cancelled, in: StationSuccessors.bundled))
        if allCurrentsSelected { cancelledDownloads.subtract(ChsCurrentGateInfo.all.filter(\.isOnline).map(\.id)) }
        requestedDownloads = Set(StationSuccessors.remap(requested, in: StationSuccessors.bundled))
        if cancelledDownloads != Set(cancelled) {
            AppGroup.defaults.set(cancelledDownloads.sorted(), forKey: AppGroup.cancelledDownloadsKey)
        }
        if requestedDownloads != Set(requested) {
            AppGroup.defaults.set(requestedDownloads.sorted(), forKey: AppGroup.requestedDownloadsKey)
        }
        onlineDesired = Dictionary(uniqueKeysWithValues: ChsCurrentGateInfo.all.filter {
            $0.isOnline && requestedDownloads.contains($0.id)
        }.map { ($0.id, $0) })
        // One directory read, not a stat call per station: which stations already
        // have a model on disk decides both what renders fitted and what stays
        // in the download set after the auto-fit rule stops choosing it.
        let files = Set((try? FileManager.default.contentsOfDirectory(atPath: ChsModelStore.dir.path)) ?? [])
        for (id, due) in onlineIncompleteRetryAfter {
            let modified = (try? FileManager.default.attributesOfItem(atPath: ChsModelStore.legacyOnlineUrl(id).path))?[.modificationDate] as? Date
            if onlineCacheChangedAfterFailure(modified: modified, retryAfter: due) {
                onlineIncompleteRetryAfter.removeValue(forKey: id)
                onlineStates.removeValue(forKey: id)
            }
        }
        let legacyCandidates = ChsCurrentGateInfo.all.filter {
            $0.isOnline && !cancelledDownloads.contains($0.id) && (files.contains(ChsModelStore.filename($0.id, suffix: "-online"))
                || files.contains(ChsModelStore.filename($0.id, suffix: "-online-v2", extension: "")))
        }.map { (id: $0.id, today: todayLocal($0.tz)) }
        #if os(iOS)
        Self.invalidateCurrentCalendars(in: files)
        #endif
        var jobs: [ChsJob] = []
        for var job in Self.candidates {
            let stored = files.contains(ChsModelStore.filename(job.id, suffix: job.isCurrent ? "-current" : ""))
            if stored, !job.isCurrent, let model = ChsModelStore.load(job.id),
               let info = ChsStationInfo.all.first(where: { $0.id == job.id }) {
                tideRecords[job.id] = info.record(with: model)
                job.status = .ready
                job.outdated = model.isOutdatedTide && !cancelledDownloads.contains(job.id)
            } else if stored, job.isCurrent, let model = ChsModelStore.usableCurrent(job.id),
                      let gate = ChsCurrentGateInfo.all.first(where: { $0.id == job.id }) {
                currentRecords[job.id] = gate.record(with: model)
                // A usable provisional model still needs the remaining download when selected.
                if gate.isOutdated(model) { outdatedGates.insert(job.id) }
                if gate.isProvisional(model) { provisional.insert(job.id) } else {
                    job.status = .ready
                    job.outdated = gate.isOutdated(model) && !cancelledDownloads.contains(job.id)
                }
            } else if !job.isCurrent, files.contains(ChsModelStore.filename(job.id, suffix: "-tide-preview")),
                      let preview = ChsModelStore.loadTidePreview(job.id) {
                tidePreviews[job.id] = preview
            } else if !stored, !requestedDownloads.contains(job.id) {
                continue  // not downloaded, and the auto-fit set decides below
            }
            jobs.append(job)
        }
        // Deselection stops unfinished downloads without deleting their usable partial predictions.
        queue = ChsQueue(jobs.filter {
            $0.status == .ready || requestedDownloads.contains($0.id) || !cancelledDownloads.contains($0.id)
        })
        if tier == .inView, !allCurrentsSelected {
            retainRequests(queue.jobs.filter { $0.status != .ready }.map(\.id))
        }
        // Never an arbitrary order, even before a fix lands: the prototype's
        // The first-run fallback anchors the first sort, and a real fix re-sorts.
        //
        // Sorts ONLY (#205). `adopt` would also enqueue the fallback's auto-fit
        // set, and this runs on every device on Earth before any fix is known
        // — 6 Salish ports and 3 Salish gates, the gates being the 60-to-210
        // day fits, downloaded for someone who may be 4,000 km away. Jobs
        // accrete until a download choice narrows, so a real fix landing later cannot
        // take them back. `.task` in the list adopts the ranking anchor a
        // moment later, which is the call that is allowed to add work.
        queue.prioritize(lat: firstRunFix.lat, lon: firstRunFix.lon)
        markFailOnly()
        Self.sweepOrphans(files)
        observeConnectivity(onlineStatus)
        observeDataMode()
        Task { [weak self] in
            let ids = await Task.detached(priority: .utility) {
                legacyCandidates.compactMap { candidate in
                    let vector = ChsModelStore.loadOnline(candidate.id)
                    let legacy = ChsModelStore.loadLegacyOnline(candidate.id)
                    return legacyOnlineNeedsRefresh(vector: vector, legacy: legacy, today: candidate.today) ? candidate.id : nil
                }
            }.value
            guard let self else { return }
            let gates = ChsCurrentGateInfo.all.filter { gate in
                ids.contains(gate.id) && !self.cancelledDownloads.contains(gate.id)
                    && legacyOnlineNeedsRefresh(vector: ChsModelStore.loadOnline(gate.id),
                                                legacy: ChsModelStore.loadLegacyOnline(gate.id), today: todayLocal(gate.tz))
            }
            self.prefetchOnlineGates(gates)
        }
    }

    #if os(iOS)
    static func invalidateCurrentCalendars(in files: Set<String>, directory: URL = ChsModelStore.dir,
                                           defaults: UserDefaults = AppGroup.defaults) {
        var invalid: Set<String> = []
        for gate in ChsCurrentGateInfo.all {
            let name = ChsModelStore.filename(gate.id, suffix: "-current")
            guard files.contains(name) else { continue }
            let url = directory.appendingPathComponent(name)
            let model = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ChsModel.self, from: $0) }
            if model.flatMap(gate.usableModel) == nil { invalid.insert(gate.id) }
        }
        CurrentCalendarInvalidations.record(invalid, in: defaults)
    }
    #endif

    /// Which files under `ChsModels/` belong to no station the bundle still
    /// ships (issue #91). Pure and passed its sets so it can be tested without
    /// a filesystem — the destructive half is four lines in `sweepOrphans`.
    ///
    /// Keyed off the bundled catalogs rather than `candidates`, which
    /// `-chsFitOnly` shrinks: a UI-test flag must never decide that a real
    /// user's models are garbage.
    /// `nonisolated` so a test can call it off the main actor: it reads nothing
    /// but its arguments, all value types.
    nonisolated static func orphanFiles(in files: Set<String>,
                                        ports: Set<String>, gates: Set<String>, onlineGates: Set<String>) -> [String] {
        files.sorted().filter { file in
            guard file.hasSuffix(".json") || file.hasSuffix("-online-v2") else { return false }
            let stem = file.hasSuffix(".json") ? String(file.dropLast(5)) : file
            if stem.hasSuffix("-tide-preview") {
                return !ports.contains(ChsModelStore.stationID(fromFilenameStem: String(stem.dropLast("-tide-preview".count))))
            }
            if stem.hasSuffix("-current") {
                let id = ChsModelStore.stationID(fromFilenameStem: String(stem.dropLast("-current".count)))
                return !gates.contains(id) || onlineGates.contains(id)
            }
            if stem.hasSuffix("-online-v2") {
                let id = ChsModelStore.stationID(fromFilenameStem: String(stem.dropLast("-online-v2".count)))
                return !gates.contains(id) || !onlineGates.contains(id)
            }
            if stem.hasSuffix("-online") {
                let id = ChsModelStore.stationID(fromFilenameStem: String(stem.dropLast("-online".count)))
                return !gates.contains(id) || !onlineGates.contains(id)
            }
            return !ports.contains(ChsModelStore.stationID(fromFilenameStem: stem))
        }
    }

    /// Delete fitted models for stations that have left the bundle. Nothing
    /// else ever would: the launch scan iterates bundled candidates, never the
    /// directory, so a removed station's downloaded model is neither loaded nor
    /// deleted — dead weight, and most likely present precisely because someone
    /// cared enough to favorite it.
    ///
    /// Runs off the listing `init` already has in hand, so it costs no I/O on
    /// the overwhelmingly common no-orphans launch.
    private static func sweepOrphans(_ files: Set<String>) {
        let ports = Set(ChsStationInfo.all.flatMap { [$0.id, $0.legacyID].compactMap { $0 } })
        let gates = Set(ChsCurrentGateInfo.all.flatMap { [$0.id, $0.legacyID].compactMap { $0 } })
        // Keep this conservative guard for an unexpectedly empty catalog:
        // nothing is worth deleting on that evidence. Bundled catalog lookup,
        // read, and decode failures terminate through the required loader.
        guard !ports.isEmpty, !gates.isEmpty else { return }
        for file in orphanFiles(in: files, ports: ports, gates: gates,
                                onlineGates: Set(ChsCurrentGateInfo.all.filter(\.isOnline).flatMap { [$0.id, $0.legacyID].compactMap { $0 } })) {
            // The chunk cache is keyed by IWLS id, which only the model
            // carries — read it before the file goes. Best effort: an
            // `-online.json` decodes as no model and keeps its chunks, and a
            // chunk cache is re-fetchable by definition.
            let url = ChsModelStore.dir.appendingPathComponent(file)
            if file.hasSuffix(".json"), let data = try? Data(contentsOf: url),
               let model = try? JSONDecoder().decode(ChsModel.self, from: data) {
                IwlsFetcher.chunkCache.purge(model.iwlsID, includingEmpty: true)
            }
            try? FileManager.default.removeItem(at: url)
        }

    }

    // Moving the origin keeps queued work; explicit deselection can narrow it.
    private func adopt(lat: Double, lon: Double) {
        let inRange = Set(Self.autoPrefetchGates(lat: lat, lon: lon).map(\.id))
        let online = ChsCurrentGateInfo.all.filter { $0.isOnline && (inRange.contains($0.id) || cohort.ids.contains($0.id)) }
        for choice in [DownloadTier.inView, .nearby, .everything] {
            tierJobs[choice] = Self.autoFitSet(lat: lat, lon: lon, tier: choice, cohort: cohort.ids)
            tierOnlineGates[choice] = online.filter {
                if cohort.ids.contains($0.id) { return true }
                switch choice {
                case .inView: return false
                case .nearby: return distanceKm($0.latitude, $0.longitude, lat, lon) <= DownloadTier.nearbyRadiusKm
                case .everything: return true
                }
            }
        }
        let jobs = tier == .inView && Connectivity.shared.constrained
            ? Self.autoFitSet(lat: lat, lon: lon, constrained: true, tier: tier, cohort: cohort.ids)
            : tierJobs[tier] ?? []
        addDownloads(jobs)
        if allCurrentsSelected {
            addDownloads(gatesToDownload)
        }
        retainRequests((tierJobs[.inView] ?? []).filter {
            queue.status($0.id) == .pending || queue.status($0.id) == .downloading
        }.map(\.id))
        queue.prioritize(lat: lat, lon: lon)
        markFailOnly()
        guard let next = tier.next else {
            remainingBeyondCohort = 0
            return
        }
        remainingBeyondCohort = (tierJobs[next] ?? [])
            .count { queue.status($0.id) == nil }
    }

    // NOAA predictions are bundled; only Canadian places need automatic downloads.
    func captureCohort(ids: [String], heroID: String?) {
        let onlineIDs = Set(ChsCurrentGateInfo.all.filter(\.isOnline).map(\.id))
        let chsIDs = ids.filter { Self.candidateIDs.contains($0) || onlineIDs.contains($0) }
        guard cohort.capture(ids: chsIDs, heroID: heroID) else { return }
        answeredWithoutLocation = false
        if let origin = onlineOrigin {
            adopt(lat: origin.lat, lon: origin.lon)
        } else {
            remainingBeyondCohort = 0
        }
        pump()
        prefetchOnlineGates(ChsCurrentGateInfo.all.filter { $0.isOnline && cohort.ids.contains($0.id) }, resumeCancelled: true)
        prefetchOnlineGates(tierOnlineGates[tier] ?? [])
    }

    // iOS requires a foreground user action before submitting continued background work.
    func accept(_ newTier: DownloadTier, nearestID: String? = nil) {
        guard newTier != tier else { return }
        let widened = Self.widens(from: tier, to: newTier)
        recordDownloadAnswer(nearestID: nearestID)
        tier = newTier
        AppGroup.defaults.set(newTier.rawValue, forKey: AppGroup.downloadTierKey)
        if let origin = onlineOrigin { adopt(lat: origin.lat, lon: origin.lon) }
        if !widened {
            trimDownloads()
        }
        pump()
        prefetchOnlineGates(tierOnlineGates[newTier] ?? [], resumeCancelled: widened)
#if os(iOS)
        if widened { BackgroundDownloads.submitIfPossible() }
#endif
    }

    private func trimDownloads(currentsOnly: Bool = false) {
        // Recents preserve direct opens made by a build without request tracking.
        let recents = Self.favoriteDownloads(RecentsStore.shared.ids)
        retainRequests(recents.jobIDs.filter { queue.job($0) != nil && queue.status($0) != .ready }
            + recents.online.filter { onlineDesired[$0.id] != nil && onlineNeedsDownload($0) }.map(\.id))
        var selected = Set((tierJobs[tier] ?? []).map(\.id)).union(requestedDownloads)
        if currentsOnly { selected.formUnion(queue.jobs.filter { !$0.isCurrent }.map(\.id)) }
        if allCurrentsSelected { selected.formUnion(Self.candidates.filter(\.isCurrent).map(\.id)) }
        let previous = Set(queue.jobs.map(\.id))
        if queue.retainDownloads(selected) { fitTask?.cancel() }
        cancelledDownloads.formUnion(previous.subtracting(queue.jobs.map(\.id)))
        AppGroup.defaults.set(cancelledDownloads.sorted(), forKey: AppGroup.cancelledDownloadsKey)

        var online = Set((tierOnlineGates[tier] ?? []).map(\.id))
            .union(onlinePreferred).union(requestedDownloads)
        if allCurrentsSelected { online.formUnion(ChsCurrentGateInfo.all.filter(\.isOnline).map(\.id)) }
        let removedOnline = Set(onlineDesired.keys).subtracting(online)
        cancelledDownloads.formUnion(removedOnline)
        AppGroup.defaults.set(cancelledDownloads.sorted(), forKey: AppGroup.cancelledDownloadsKey)
        for id in removedOnline {
            onlineDesired.removeValue(forKey: id)
            onlinePending.removeAll { $0.id == id }
            onlineRetryTimers.removeValue(forKey: id)?.cancel()
            onlineFetches[id]?.cancel()
            if onlineFetches[id] == nil { onlineStates.removeValue(forKey: id) }
            onlineAttempts.removeValue(forKey: id)
            onlineIncompleteAttempts.removeValue(forKey: id)
            onlineIncompleteRetryAfter.removeValue(forKey: id)
        }
    }

    private func retainRequests(_ ids: [String]) {
        let added = Set(ids).subtracting(requestedDownloads)
        guard !added.isEmpty else { return }
        requestedDownloads.formUnion(added)
        AppGroup.defaults.set(requestedDownloads.sorted(), forKey: AppGroup.requestedDownloadsKey)
    }

    private func releaseRequest(_ id: String) {
        guard requestedDownloads.remove(id) != nil else { return }
        AppGroup.defaults.set(requestedDownloads.sorted(), forKey: AppGroup.requestedDownloadsKey)
    }

    private func addDownloads(_ jobs: [ChsJob]) {
        for job in jobs { queue.add(job) }
        let resumed = cancelledDownloads.intersection(jobs.map(\.id))
        if !resumed.isEmpty {
            cancelledDownloads.subtract(resumed)
            AppGroup.defaults.set(cancelledDownloads.sorted(), forKey: AppGroup.cancelledDownloadsKey)
        }
    }

    /// `.inView` < `.nearby` < `.everything` — the only ordering that
    /// exists for tiers (`DownloadTier.admits`). Kept local rather than a `Comparable`
    /// conformance on `DownloadTier` itself: `accept` is the only place
    /// that needs to compare two tiers.
    private static func widens(from old: DownloadTier, to new: DownloadTier) -> Bool {
        switch (old, new) {
        case (.inView, .nearby), (.inView, .everything), (.nearby, .everything):
            return true
        default:
            return false
        }
    }

    func suppressDownloadOffer(nearestID: String?, authorized: Bool) -> Bool {
        // While waiting for a fix the list may rank around a recent station.
        guard let nearestID else { return authorized || answeredWithoutLocation }
        return answeredAreas.contains(nearestID)
    }

    func recordDownloadAnswer(nearestID: String?) {
        guard let nearestID else {
            answeredWithoutLocation = true
            return
        }
        guard answeredAreas.insert(nearestID).inserted else { return }
        AppGroup.defaults.set(answeredAreas.sorted(), forKey: AppGroup.answeredDownloadAreasKey)
    }

    func estimatedSeconds(for choice: DownloadTier) -> Double {
        estimatedSeconds(for: tierJobs[choice] ?? [])
            + onlineDownloadSummary(tierOnlineGates[choice] ?? []).requestsRemaining
                * observedSecondsPerRequest
    }

    private func estimatedSeconds(for jobs: [ChsJob]) -> Double {
        let queued = Dictionary(uniqueKeysWithValues: queue.jobs.map { ($0.id, $0) })
        return jobs.reduce(0) { seconds, candidate in
            let job = queued[candidate.id] ?? candidate
            guard job.status != .ready else { return seconds }
            return seconds + max(0, job.requestCount - Double(job.done)) * observedSecondsPerRequest
        }
    }

    var allCurrentsSeconds: Double {
        estimatedSeconds(for: Self.candidates.filter(\.isCurrent))
            + onlineDownloadSummary(ChsCurrentGateInfo.all.filter(\.isOnline)).requestsRemaining
                * observedSecondsPerRequest
    }

    private func onlineRequestCount(_ gate: ChsCurrentGateInfo) -> Double {
        let span = Self.onlineFetchSpan(anchor: nil, today: todayLocal(gate.tz))
        return Double(Self.chunkPlan(days: span.end.timeIntervalSince(span.start) / 86_400,
                                     end: span.end).count * 2 + 1)
    }

    /// The online half of the download set: only gates the service fetches.
    /// A window left on disk by a gate nobody fetches any more would sit in
    /// the total after it expires, and the count could never finish.
    var onlineDownloads: OnlineDownloads {
        onlineDownloadSummary(ChsCurrentGateInfo.all.filter { $0.isOnline && isFetchingOnline($0.id) })
    }

    /// The Downloads screen lists every gate this answers yes for, so its
    /// counter never counts a station it has no row for.
    func isFetchingOnline(_ id: String) -> Bool {
        allCurrentsSelected || onlineDesired[id] != nil
    }

    nonisolated static func onlineDownloadIsActive(_ state: OnlineFetchState, queued: Bool,
                                                   covered: Bool, online: Bool) -> Bool {
        switch state {
        // A refresh of a station that already covers today is quiet: no
        // counter, strip or background task for a station that already works.
        case .fetching: !covered
        // The retry timer re-enters `prefetchOnlineGates`, where a gate already
        // covering today gets at most its one quiet refresh of the day, so
        // nothing waits on a covered gate's backoff.
        case .deferred: !covered
        case .failed: false
        case .idle: !covered && (queued || !online)
        }
    }

    private func onlineDownloadSummary(_ gates: [ChsCurrentGateInfo]) -> OnlineDownloads {
        var ready = 0, completed = 0.0, remaining = 0.0, active = false, inFlight = false
        var moving = false, deferred = false, failed = 0
        for gate in gates {
            let requests = onlineRequestCount(gate)
            let state = onlineStates[gate.id] ?? .idle
            let now = appNow(), today = dayLocal(now, gate.tz)
            let store = ChsModelStore.loadOnline(gate.id)
            let cutoff = onlinePredictionEnds[gate.id]
            let covered = store?.block(covering: today, predictionEnd: cutoff).map { now <= $0.end } == true
                || store?.shortBlock(covering: today, through: now) != nil
            let queued = onlinePending.contains { $0.id == gate.id }
            // A failed gate's "Try again" keeps `.failed` until its fetch starts.
            let held = onlineHolds[gate.id] != nil && !covered
            active = active || held || Self.onlineDownloadIsActive(state, queued: queued,
                covered: covered, online: Connectivity.shared.online)
            inFlight = inFlight || held || Self.onlineDownloadIsActive(state, queued: queued,
                covered: covered, online: true)
            if case .deferred = state, !held {
                deferred = deferred || !covered
            } else {
                moving = moving || held || Self.onlineDownloadIsActive(state, queued: queued,
                    covered: covered, online: true)
            }
            if covered {
                ready += 1
                completed += requests
                continue
            }
            // Failed for good, and nobody is fetching it again yet: the strip
            // counts it as passed, as it does a failed fitted job.
            if case .failed = state, !held, !queued { failed += 1 }
            let progress = state == .fetching ? onlineProgress[gate.id] ?? 0 : 0
            completed += requests * progress / 10
            remaining += requests * (1 - progress / 10)
        }
        return OnlineDownloads(ready: ready, total: gates.count, requestsCompleted: completed,
                               requestsRemaining: remaining, active: active, inFlight: inFlight,
                               moving: moving, deferred: deferred, failed: failed)
    }

    /// Re-assert the UI-test hooks over jobs added by a later location fix.
    private func markFailOnly() {
        for id in Self.failOnly { queue.set(id, .failed) }
        for id in Self.deferOnly where queue.job(id)?.retryAfter == nil {
            queue.deferRetry(id, error: "waiting to retry")
        }
    }

    func state(_ id: String, at now: Date = appNow()) -> ChsState {
        if let record = tideRecords[id] { return .fitted(record) }
        if let preview = tidePreviews[id], preview.coverage?.contains(now) == true { return .preview(preview) }
        switch queue.status(id) ?? .pending {
        case .downloading: return .fitting
        case .failed: return .failed
        case .pending, .ready: return .pending
        }
    }

    func currentState(_ id: String) -> ChsCurrentState {
        if let record = currentRecords[id] { return .fitted(record) }
        switch queue.status(id) ?? .pending {
        case .downloading: return .fitting
        case .failed: return .failed
        case .pending, .ready: return .pending
        }
    }

    /// Is this gate's showing record the 60-day fast answer? Every provisional
    /// treatment in the UI hangs off this one question.
    func isProvisional(_ id: String) -> Bool { provisional.contains(id) }

    /// The slack bound to state for a gate. The published one was measured on the
    /// current recipe. A fit from an earlier one is usually less than five minutes
    /// further off (docs/chs-data-model.md), so it states the next five-minute step.
    func slackBound(_ gate: ChsCurrentGateInfo) -> Int? {
        gate.slackBoundMinutes.map { $0 + (outdatedGates.contains(gate.id) ? 5 : 0) }
    }

    /// Is this station in the download set at all? Outside it, "pending" means
    /// "open it and it downloads", not "wait your turn" — a different
    /// sentence, and the only honest one for the other 1,000-odd stations.
    func isQueued(_ id: String) -> Bool { queue.job(id) != nil }

    /// How many Canadian stations exist but are not downloading — the number
    /// the manager needs to say what "all done" actually means.
    var notQueued: Int { Self.candidates.count - queue.total }

    /// Every Canadian current gate the fix's radius leaves out, and what they
    /// cost — the manager's bulk action, and the reason currents need no
    /// region model (#8).
    ///
    /// Gates are the series a bulk download is affordable for. There are a
    /// couple of dozen in the whole country against a thousand-odd tide ports:
    /// fitting every gate takes tens of minutes, fitting every port takes
    /// hours. So the passes a passage crosses are selectable as
    /// one set, and "the Gulf Islands" never has to become a place you pick.
    /// ponytail: no region picker, no route parsing — all of them, once.
    var gatesToDownload: [ChsJob] {
        Self.candidates.filter { $0.isCurrent && queue.job($0.id) == nil }
    }

    func setAllCurrents(_ selected: Bool) {
        guard allCurrentsSelected != selected else { return }
        allCurrentsSelected = selected
        AppGroup.defaults.set(selected, forKey: AppGroup.downloadAllCurrentsKey)
        guard selected else {
            trimDownloads(currentsOnly: true)
            pump()
            return
        }
        addDownloads(gatesToDownload)
        pump()
        prefetchOnlineGates(ChsCurrentGateInfo.all.filter(\.isOnline), resumeCancelled: true)
        #if os(iOS)
        BackgroundDownloads.submitIfPossible()
        #endif
    }

    /// Start the nearest-first download run once.
    func startIfNeeded() {
        guard !started else { return }
        started = true
        resumeForForeground()
    }

    /// A fix landed (or moved): take the nearest stations there into the
    /// download set, and re-order what is still queued closest-first.
    func prioritize(lat: Double, lon: Double, favorites: [String]? = nil,
                    visibleID: String? = nil) {
        let previous = Set((tierOnlineGates[tier] ?? []).map(\.id))
        adopt(lat: lat, lon: lon)
        onlineOrigin = (lat, lon)
        let entered = (tierOnlineGates[tier] ?? []).filter { !previous.contains($0.id) }
        prefetchOnlineGates(entered, resumeCancelled: true)
        let favoriteGates = favorites.map { applyFavorites($0, after: visibleID) } ?? []
        prefetchOnlineGates(favoriteGates, resumeCancelled: true)
        prefetchOnlineGates(allCurrentsSelected
            ? ChsCurrentGateInfo.all.filter(\.isOnline) : tierOnlineGates[tier] ?? [], resumeCancelled: allCurrentsSelected)
        resumeForForeground()
    }

    /// Queue the visible station, then favorites, before the nearby tail.
    /// Called again when iCloud delivers a newer list after launch.
    func prioritizeFavorites(_ ids: [String], after visibleID: String?) {
        let online = applyFavorites(ids, after: visibleID)
        pump()
        prefetchOnlineGates(online, resumeCancelled: true)
    }

    private func applyFavorites(_ ids: [String], after visibleID: String?) -> [ChsCurrentGateInfo] {
        let downloads = Self.favoriteDownloads(visibleID.map { [$0] + ids } ?? ids)
        addDownloads(downloads.jobIDs.compactMap { id in Self.candidates.first { $0.id == id } })
        queue.prefer(downloads.jobIDs)
        onlinePreferred = downloads.online.map(\.id)
        return downloads.online
    }

    func onlineState(_ id: String, at now: Date = appNow()) -> OnlineFetchState {
        guard let state = onlineStates[id] else { return .idle }
        if case .deferred(let due) = state, due <= now { return .idle }
        if case .failed = state, let due = onlineIncompleteRetryAfter[id], due <= now { return .idle }
        return state
    }

    func onlinePosition(_ id: String) -> Int? {
        let state = onlineState(id)
        if state == .fetching || state == .idle && onlineHeldUncovered(id) { return 1 }
        guard let index = onlinePending.firstIndex(where: { $0.id == id }) else { return nil }
        return index + 1 + (onlineRunning ? 1 : 0)
    }

    /// Covered is checked because a hold ends a turn after its last fetch: a
    /// fetch that covered today must not read as queued for that turn.
    private func onlineHeldUncovered(_ id: String) -> Bool {
        guard let gate = onlineHolds[id]?.gate else { return false }
        return ChsModelStore.loadOnline(id)?.block(covering: todayLocal(gate.tz), predictionEnd: onlinePredictionEnds[id]) == nil
    }

    func holdOnline(_ gate: ChsCurrentGateInfo) {
        let queued = onlinePending.contains { $0.id == gate.id }
        onlinePending.removeAll { $0.id == gate.id }
        let hold = onlineHolds[gate.id]
        onlineHolds[gate.id] = (gate, (hold?.count ?? 0) + 1, queued || hold?.requeue == true)
    }

    /// The last release hands back a gate the prefetch wanted while it was
    /// held: a permanent failure for another week must not strand the fetch
    /// for today that the queue would have made. A deferred gate is left to
    /// its retry timer, which queues it once the backoff ends.
    func releaseOnline(_ id: String) {
        guard let hold = onlineHolds[id] else { return }
        guard hold.count == 1 else {
            onlineHolds[id] = (hold.gate, hold.count - 1, hold.requeue)
            return
        }
        onlineHolds[id] = nil
        guard hold.requeue, !onlineCooldownActive(id) else { return }
        switch onlineState(id) {
        case .idle, .failed: break
        case .fetching, .deferred: return
        }
        onlinePending.append(hold.gate)
        drainOnlinePending()
    }

    func noteOnlineFailure(_ id: String, error: String, permanent: Bool,
                           maxAttempts: Int? = nil, at now: Date = appNow()) {
        onlineRetryTimers[id]?.cancel()
        onlineRetryTimers[id] = nil
        onlineIncompleteRetryAfter[id] = nil
        guard !permanent else {
            releaseRequest(id)
            onlineStates[id] = .failed(error)
            return
        }
        let incomplete = maxAttempts != nil
        let attempts = (incomplete ? onlineIncompleteAttempts[id] ?? 0 : onlineAttempts[id] ?? 0) + 1
        if incomplete { onlineIncompleteAttempts[id] = attempts } else { onlineAttempts[id] = attempts }
        if let maxAttempts, attempts >= maxAttempts {
            onlineStates[id] = .failed(error)
            let due = now.addingTimeInterval(onlineIncompleteCooldown)
            onlineIncompleteRetryAfter[id] = due
            if let gate = onlineDesired[id] { scheduleIncompleteRetry(gate, due: due) }
            return
        }
        let due = now.addingTimeInterval(ChsQueue.backoff(attempts: attempts))
        onlineStates[id] = .deferred(due)
        guard let gate = onlineDesired[id] else { return }
        onlineRetryTimers[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ChsQueue.retryWait(until: due)))
            guard !Task.isCancelled else { return }
            self?.onlineStates[id] = .idle
            self?.prefetchOnlineGates([gate])
        }
    }

    private func scheduleIncompleteRetry(_ gate: ChsCurrentGateInfo, due: Date) {
        guard onlineRetryTimers[gate.id] == nil else { return }
        onlineRetryTimers[gate.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ChsQueue.retryWait(until: due)))
            guard !Task.isCancelled else { return }
            self?.onlineRetryTimers[gate.id] = nil
            self?.onlineStates[gate.id] = .idle
            self?.onlineAttempts[gate.id] = 0
            self?.onlineIncompleteAttempts[gate.id] = 0
            self?.onlineIncompleteRetryAfter[gate.id] = nil
            self?.prefetchOnlineGates([gate])
        }
    }

    /// An automatic refresh failed on a station whose copy still covers today:
    /// nothing is wrong that a person can act on, so no failure line and no
    /// retry. Tomorrow's refresh tries again.
    func noteOnlineRefreshFailure(_ id: String, preserveIncompleteAttempts: Bool = false) {
        onlineRetryTimers[id]?.cancel()
        onlineRetryTimers[id] = nil
        if let gate = ChsCurrentGateInfo.all.first(where: { $0.id == id }),
           ChsModelStore.loadOnline(id)?.block(covering: todayLocal(gate.tz), predictionEnd: onlinePredictionEnds[id]) != nil {
            releaseRequest(id)
        }
        onlineStates[id] = .idle
        onlineAttempts[id] = 0
        if !preserveIncompleteAttempts { onlineIncompleteAttempts[id] = 0 }
    }

    /// Whether the queue should fetch this gate now: always when today is not
    /// covered, otherwise once a day while the copy reaches less than a month.
    func onlineRefreshDue(_ gate: ChsCurrentGateInfo, constrained: Bool = Connectivity.shared.constrained) -> Bool {
        let today = todayLocal(gate.tz)
        let predictionEnd = onlinePredictionEnds[gate.id]
        guard let store = ChsModelStore.loadOnline(gate.id),
              let block = store.block(covering: today, predictionEnd: predictionEnd) else {
            return !(constrained && ChsModelStore.loadLegacyOnline(gate.id)?.blocks.contains { $0.end >= today } == true)
        }
        let end = today.addingTimeInterval(Timeline.onlineFetchDays * 86_400).timeIntervalSince1970
        let missingBearings = !constrained && dayLocal(block.fetchedAt, gate.tz) < today
            && block.times.indices.contains { index in
                guard let magnitudes = block.magnitudes, let directions = block.directions,
                      index < magnitudes.count, index < directions.count else { return false }
                return block.times[index] >= today.timeIntervalSince1970 && block.times[index] <= end
                    && magnitudes[index] > 0 && directions[index] == nil
            }
        return onlineRefreshedOn[gate.id] != today
            && (missingBearings || store.needsRefresh(today: today, lowData: constrained, predictionEnd: predictionEnd))
    }

    func markOnlineRefresh(_ gate: ChsCurrentGateInfo) {
        onlineRefreshedOn[gate.id] = todayLocal(gate.tz)
    }

    /// Idle releases pending-week retries, so preserve the state until the new fetch starts.
    func prepareOnlineUpdate(_ gate: ChsCurrentGateInfo) -> Bool {
        retainRequests([gate.id])
        guard onlineState(gate.id) != .fetching else { return false }
        onlineDesired[gate.id] = gate
        if cancelledDownloads.remove(gate.id) != nil {
            AppGroup.defaults.set(cancelledDownloads.sorted(), forKey: AppGroup.cancelledDownloadsKey)
        }
        onlineRetryTimers[gate.id]?.cancel()
        onlineRetryTimers[gate.id] = nil
        onlinePending.removeAll { $0.id == gate.id }
        onlineAttempts[gate.id] = 0
        onlineIncompleteAttempts[gate.id] = 0
        onlineIncompleteRetryAfter[gate.id] = nil
        return true
    }

    func retainOnline(_ gate: ChsCurrentGateInfo) {
        if onlineNeedsDownload(gate) { retainRequests([gate.id]) }
        onlineDesired[gate.id] = gate
    }

    private func onlineNeedsDownload(_ gate: ChsCurrentGateInfo) -> Bool {
        if case .failed = onlineState(gate.id) { return false }
        return onlineState(gate.id) == .fetching
            || ChsModelStore.loadOnline(gate.id)?.block(covering: todayLocal(gate.tz),
                                                       predictionEnd: onlinePredictionEnds[gate.id]) == nil
    }

    func onlineFetchCancelled(_ gate: ChsCurrentGateInfo) {
        onlineStates.removeValue(forKey: gate.id)
        if onlineDesired[gate.id] != nil { prefetchOnlineGates([gate]) }
    }

    func onlineCooldownActive(_ id: String, at now: Date = appNow()) -> Bool {
        onlineIncompleteRetryAfter[id].map { $0 > now } ?? false
    }

    /// An opened station refreshes the way the download set does, even when
    /// nothing else would have queued it.
    func refreshOnline(_ gate: ChsCurrentGateInfo) { prefetchOnlineGates([gate], resumeCancelled: true) }

    func fetchOnline(_ gate: ChsCurrentGateInfo) {
        guard Connectivity.shared.online, prepareOnlineUpdate(gate) else { return }
        Self.startOnlineWork(for: gate) { _ = try? await Self.fetchOnlineWindow(for: gate, from: todayLocal(gate.tz)) }
    }

    func beginOnlineFetch(_ gate: ChsCurrentGateInfo) {
        if onlineIncompleteRetryAfter.removeValue(forKey: gate.id) != nil {
            onlineAttempts[gate.id] = 0
            onlineIncompleteAttempts[gate.id] = 0
        }
        onlineRetryTimers[gate.id]?.cancel()
        onlineRetryTimers[gate.id] = nil
        onlineDesired[gate.id] = gate
        onlineProgress[gate.id] = 0
        onlineStates[gate.id] = .fetching
    }

    func finishOnlineFetch(_ id: String) {
        releaseRequest(id)
        onlineProgress[id] = 10
        onlineStates[id] = .idle
        onlineAttempts[id] = 0
        onlineIncompleteAttempts[id] = 0
        onlineIncompleteRetryAfter[id] = nil
    }

    func setOnlineProgress(_ id: String, done: Int, total: Int) {
        onlineProgress[id] = total > 0 ? min(10, max(0, Double(done) / Double(total) * 10)) : 0
    }

#if DEBUG
    func resetOnlineStateForTesting() {
        for timer in onlineRetryTimers.values { timer.cancel() }
        onlineStates = [:]
        onlineProgress = [:]
        onlineAttempts = [:]
        onlineIncompleteAttempts = [:]
        onlineIncompleteRetryAfter = [:]
        onlineRetryTimers = [:]
        onlineDesired = [:]
        onlineRefreshedOn = [:]
        onlinePredictionEnds = [:]
        requestedDownloads.subtract(ChsCurrentGateInfo.all.filter(\.isOnline).map(\.id))
        AppGroup.defaults.set(requestedDownloads.sorted(), forKey: AppGroup.requestedDownloadsKey)
        onlinePending = []
        onlineHolds = [:]
    }

    var onlineRunningForTesting: Bool {
        get { onlineRunning }
        set { onlineRunning = newValue }
    }

    /// Unit tests run with `networkKillSwitch`, so the prefetch never queues.
    var onlinePendingForTesting: [ChsCurrentGateInfo] {
        get { onlinePending }
        set { onlinePending = newValue }
    }
#endif

    /// Adds online gates to the serial prefetch queue; transient failures schedule themselves again.
    private func prefetchOnlineGates(_ candidates: [ChsCurrentGateInfo], resumeCancelled: Bool = false) {
#if os(watchOS)
        // The watch detail requires harmonics; online gates have no fitted model.
        return
#else
        let gates = resumeCancelled ? candidates : candidates.filter { !cancelledDownloads.contains($0.id) }
        // Guarded: every fix re-enters here with the same gates, and a
        // published write that changes nothing still redraws the list.
        for gate in gates where onlineDesired[gate.id] == nil { onlineDesired[gate.id] = gate }
        let resumed = cancelledDownloads.intersection(gates.map(\.id))
        if !resumed.isEmpty {
            cancelledDownloads.subtract(resumed)
            AppGroup.defaults.set(cancelledDownloads.sorted(), forKey: AppGroup.cancelledDownloadsKey)
        }
        for gate in gates {
            if let due = onlineIncompleteRetryAfter[gate.id], due > appNow() {
                scheduleIncompleteRetry(gate, due: due)
            }
        }
        retainRequests(gates.filter { cohort.ids.contains($0.id) && onlineNeedsDownload($0) }.map(\.id))
        guard Connectivity.shared.online, !networkKillSwitch else { return }
        let due = onlineGatesDue(gates)
        for gate in due { onlinePending.removeAll { $0.id == gate.id } }
        onlinePending.append(contentsOf: due)
        drainOnlinePending()
#endif
    }

    /// The idle gates to queue, once each. A held gate already has a caller
    /// about to fetch it; it is marked so its last release queues it
    /// (`onlineHolds`). Internal only so a test can reach it past
    /// `networkKillSwitch`.
    func onlineGatesDue(_ gates: [ChsCurrentGateInfo]) -> [ChsCurrentGateInfo] {
        var due: [ChsCurrentGateInfo] = []
        for gate in gates where onlineState(gate.id) == .idle {
            if let hold = onlineHolds[gate.id] {
                if !hold.requeue { onlineHolds[gate.id] = (hold.gate, hold.count, true) }
                continue
            }
            if !due.contains(where: { $0.id == gate.id }) { due.append(gate) }
        }
        return due
    }

    /// Orders the queue and starts the loop if it is not running.
    private func drainOnlinePending() {
#if !os(watchOS)
        guard Connectivity.shared.online, !networkKillSwitch else { return }
        let preferred = onlinePreferred.compactMap { id in onlinePending.first { $0.id == id } }
        var tail = onlinePending.filter { !onlinePreferred.contains($0.id) }
        if let onlineOrigin {
            tail.sort {
                let a = distanceKm($0.latitude, $0.longitude, onlineOrigin.lat, onlineOrigin.lon)
                let b = distanceKm($1.latitude, $1.longitude, onlineOrigin.lat, onlineOrigin.lon)
                return a == b ? $0.id < $1.id : a < b
            }
        }
        onlinePending = preferred + tail
        guard !onlinePending.isEmpty else { return }
        guard !onlineRunning else { return }
        onlineRunning = true
        Task {
            while !onlinePending.isEmpty {
                let gate = onlinePending.removeFirst()
                guard onlineRefreshDue(gate) else { continue }
                markOnlineRefresh(gate)
                _ = try? await Self.fetchOnlineWindow(for: gate, from: nil, automatic: true)
            }
            onlineRunning = false
            pump()
        }
#endif
    }

    /// The station the user just opened jumps the queue — ahead of proximity
    /// order — and retries if it had failed. It also JOINS the queue
    /// if it wasn't in it: outside the auto-fit set, opening a station is how
    /// it gets downloaded, and a tap must never be a dead tap.
    /// Kicks the loop in case it had run dry (every job done or failed).
    func promote(_ id: String) {
        if queue.job(id) == nil, let job = Self.candidates.first(where: { $0.id == id }) {
            addDownloads([job])
        }
        if let status = queue.status(id), status != .ready { retainRequests([id]) }
        queue.promote(id)
        pump()
    }

    func retryNow() {
        queue.retryNow()
        for id in Array(onlineStates.keys) where onlineState(id) != .fetching {
            onlineRetryTimers[id]?.cancel()
            onlineRetryTimers[id] = nil
            onlineIncompleteRetryAfter[id] = nil
            onlineStates[id] = .idle
            onlineAttempts[id] = 0
            onlineIncompleteAttempts[id] = 0
        }
        pump()
        prefetchOnlineGates(Array(onlineDesired.values))
    }

    /// A background entry into the existing run loop, without `retryNow()`'s
    /// online-state reset.
    func resumeForBackground() {
        pump()
        prefetchOnlineGates(Array(onlineDesired.values))
    }

    func resumeForForeground() {
        resumeForBackground()
        #if os(iOS)
        BackgroundDownloads.submitIfPossible()
        #endif
    }

    func setDownloadsActive(_ active: Bool) {
        downloadsActive = active
        if active {
            #if os(watchOS)
            queue.clearBackoffs()
            ChsModelTransfer.shared.resetAvailability()
            #endif
            pump()
        } else {
            fitTask?.cancel()
            retryTimer?.cancel()
            retryTimerDue = nil
        }
    }

    /// `releasing` is the due time a fired retry timer slept until. Its jobs
    /// become eligible only when downloads can run, so a timer that wakes
    /// offline or under the kill switch leaves their backoff in place. A run
    /// still claiming jobs takes them on its next pass; one already winding
    /// down leaves them eligible for the next pump.
    private func pump(releasing due: Date? = nil) {
        guard downloadsActive, !networkKillSwitch, Connectivity.shared.online else { return }
        if let due { queue.releaseRetries(dueBy: due) }
        guard !running else { return }
        guard queue.nextPending() != nil || nextRefit() != nil else { return scheduleRetryPump() }
        running = true
        fitTask = Task.detached(priority: .utility) { [self] in await run() }
    }

    /// Refits replace data that still works, so they wait for every download and skip Low Data Mode.
    func nextRefit(constrained: Bool = refitsConstrained) -> ChsJob? {
        constrained || onlineDownloadsWaiting ? nil : queue.nextRefit()
    }

    private var onlineDownloadsWaiting: Bool { onlineRunning || !onlinePending.isEmpty || !onlineFetches.isEmpty }

    static var refitsConstrained: Bool {
        #if os(watchOS)
        // The watch always reads as constrained, to keep its auto-fit set small. Its few refits still run.
        false
        #else
        Connectivity.shared.constrained
        #endif
    }

    /// Stop a refit between requests once a download is waiting or Low Data Mode
    /// starts. Its cached chunks survive, so the next attempt picks up from here.
    func yieldRefit(_ id: String, constrained: Bool = refitsConstrained) throws {
        guard queue.job(id)?.outdated == true,
              queue.nextPending() != nil || onlineDownloadsWaiting || constrained else { return }
        throw RefitYielded()
    }
    private struct RefitYielded: Error {}

    private func scheduleRetryPump() {
        guard downloadsActive, let due = queue.earliestRetry() else {
            retryTimer?.cancel()
            retryTimerDue = nil
            return
        }
        if retryTimerDue == due, let timer = retryTimer, !timer.isCancelled { return }
        retryTimer?.cancel()
        retryTimerDue = due
        retryTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ChsQueue.retryWait(until: due)))
            guard !Task.isCancelled else { return }
            self?.retryTimerDue = nil
            self?.pump(releasing: due)
        }
    }

    private func observeConnectivity(_ onlineStatus: Published<Bool>.Publisher) {
        connectivity = onlineStatus
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] online in
                guard online else { return }
                Task { @MainActor in
                    self?.queue.clearBackoffs()
                    self?.pump()
                    guard let self else { return }
                    let deferred = self.onlineStates.compactMap { id, state in
                        if case .deferred = state { return id }
                        return nil
                    }
                    for id in deferred {
                        self.onlineRetryTimers[id]?.cancel()
                        self.onlineRetryTimers[id] = nil
                        self.onlineStates[id] = .idle
                        self.onlineAttempts[id] = 0
                    }
                    self.prefetchOnlineGates(Array(self.onlineDesired.values))
                }
            }
    }

    private func observeDataMode() {
        dataMode = Connectivity.shared.$constrained
            .removeDuplicates()
            .dropFirst()
            .filter { !$0 }
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let origin = self.onlineOrigin { self.adopt(lat: origin.lat, lon: origin.lon) }
                    self.pump()
                    let selected = self.allCurrentsSelected
                        ? ChsCurrentGateInfo.all.filter(\.isOnline) : self.tierOnlineGates[self.tier] ?? []
                    self.prefetchOnlineGates(Array(self.onlineDesired.values) + selected, resumeCancelled: self.allCurrentsSelected)
                }
            }
    }

    /// Claim the head of the queue. Sync find-then-mark on the main actor, so
    /// the loop can never hand the same job out twice (web offlineSync.worker).
    private func claimNext() -> ChsJob? {
        #if os(iOS)
        let previewed = Set(tidePreviews.filter { $0.value.coverage?.contains(appNow()) == true }.keys)
        let pending = queue.nextPending(previewedIDs: previewed)
        #else
        let pending = queue.nextPending()
        #endif
        guard downloadsActive else { return nil }
        // A refit's job stays ready: the station works throughout.
        guard let job = pending else { return nextRefit() }
        queue.set(job.id, .downloading)
        return job
    }

    /// The fast answer landed: publish it, keep the job queued (it is not done).
    private func publishProvisional(_ gate: ChsCurrentGateInfo, _ model: ChsModel) {
        guard (try? ChsModelStore.saveCurrent(model)) != nil else { return }
        currentRecords[gate.id] = gate.record(with: model)
        provisional.insert(gate.id)
        modelRevision += 1
    }

    /// Internal, and takes a session, so a test can run the loop past `networkKillSwitch`.
    nonisolated func run(testSession: URLSession? = nil) async {
        let fetcher = testSession.map { IwlsFetcher(killSwitch: false, session: $0) } ?? IwlsFetcher()
        let fitter = ChsFitter()
        #if os(watchOS)
        var checked: Set<String> = []
        let pending = await MainActor.run {
            self.queue.jobs.filter { $0.outdated || $0.status == .pending && ($0.retryAfter ?? .distantPast) <= appNow() }
        }
        checked.formUnion(pending.map(\.id))
        try? await copyPhoneModels(pending)
        let hasPending = await MainActor.run { self.queue.nextPending() != nil || self.nextRefit() != nil }
        if Task.isCancelled || !hasPending {
            await MainActor.run { self.finishRun() }
            return
        }
        #endif
        while let job = await MainActor.run(body: { self.claimNext() }) {
            do {
                try Task.checkCancellation()
                #if os(watchOS)
                if checked.insert(job.id).inserted {
                    try await copyPhoneModels([job])
                    if await MainActor.run(body: {
                        self.queue.job(job.id).map { $0.status == .ready && !$0.outdated } == true
                    }) { continue }
                }
                #endif
                if job.isCurrent {
                    guard let gate = ChsCurrentGateInfo.all.first(where: { $0.id == job.id })
                    else { throw ChsError.permanent("no bundled gate \(job.id)") }
                    let model = try await fitCurrent(gate, fetcher: fetcher, fitter: fitter)
                    try await land(model, for: job)
                } else {
                    guard let info = ChsStationInfo.all.first(where: { $0.id == job.id })
                    else { throw ChsError.permanent("no bundled port \(job.id)") }
                    let station = try await fetcher.station(code: info.stationCode, name: info.name, latitude: info.latitude,
                                                            longitude: info.longitude, series: "wlp")
                    #if os(iOS)
                    // A port that already shows a fit has no use for a preview.
                    let hasPreview = await MainActor.run {
                        job.outdated || self.tidePreviews[job.id]?.coverage?.contains(appNow()) == true
                    }
                    if !hasPreview {
                        do {
                            let start = todayLocal(info.tz).addingTimeInterval(-Timeline.backHours * 3600)
                            let end = start.addingTimeInterval(7 * 24 * 3600)
                            // Preview samples are persisted only after coverage validation.
                            let samples = try await fetcher.wlp(stationID: station.id, chunk: ChsChunk(start: start, end: end), cache: false)
                            let preview = ChsTidePreview(stationID: info.id, fetchedAt: appNow(), samples: samples.map {
                                .init(time: Date(timeIntervalSince1970: $0.t / 1000), height: $0.v)
                            })
                            guard let coverage = preview.coverage, coverage.contains(appNow()),
                                  coverage.upperBound >= todayLocal(info.tz).addingTimeInterval(48 * 3600) else {
                                throw ChsError.transient("Incomplete tide preview")
                            }
                            try ChsModelStore.saveTidePreview(preview)
                            await MainActor.run {
                                self.tidePreviews[info.id] = preview
                                self.queue.set(info.id, .pending)
                                self.modelRevision += 1
                            }
#if DEBUG
                            if IwlsFetcher.fixtureScenario == "tide-preview-final" {
                                try await IwlsFetcher.waitForFixtureRelease("after-tide-preview")
                            }
#endif
                            continue
                        } catch {
                            try Task.checkCancellation()
                            print("CHS preview \(info.id): \(error)")
                        }
                    }
                    #endif
                    let model = try await fit(info, station: station, fetcher: fetcher, fitter: fitter)
                    try await land(model, for: job)
                }
            } catch {
                // Read now, not at the claim: a model copied from the phone since may have made this a refit.
                let refit = await MainActor.run { self.queue.interrupt(job.id) }
                if Task.isCancelled { break }
                if error is RefitYielded { continue }
                if refit {
                    print("CHS refit waits \(job.id): \(error)")
                    await MainActor.run {
                        // A permanent failure drops only this station's refit, until the next launch.
                        if ChsError.isPermanent(error) { self.queue.setOutdated(job.id, false) } else { self.queue.deferRefit(job.id) }
                    }
                    continue
                }
                print("CHS fit FAILED \(job.id): \(error)")
                await MainActor.run {
                    let reason = Self.reason(error)
                    if ChsError.isPermanent(error) {
                        self.releaseRequest(job.id)
                        self.queue.set(job.id, .failed)
                        self.queue.note(job.id, error: reason)
                    } else {
                        self.queue.deferRetry(job.id, error: reason)
                    }
                }
            }
        }
        await MainActor.run { self.finishRun() }
    }

    /// A download added after the last claim found this run still going, so
    /// check once more for work, or it would wait for the next event.
    private func finishRun() {
        running = false
        fitTask = nil
        scheduleRetryPump()
        pump()
    }

    private nonisolated func land(_ model: ChsModel, for job: ChsJob) async throws {
        try Task.checkCancellation()
        if job.isCurrent { try ChsModelStore.saveCurrent(model) }
        else { try ChsModelStore.save(model) }
        // Only a paired phone's model can land outdated: use it now, and still fit this station here.
        let outdated = Self.isOutdated(model, for: job)
        await MainActor.run {
            if job.isCurrent, let gate = ChsCurrentGateInfo.all.first(where: { $0.id == job.id }) {
                self.currentRecords[job.id] = gate.record(with: model)
                self.provisional.remove(job.id)
                if outdated { self.outdatedGates.insert(job.id) } else { self.outdatedGates.remove(job.id) }
            } else if let info = ChsStationInfo.all.first(where: { $0.id == job.id }) {
                self.tideRecords[job.id] = info.record(with: model)
                self.tidePreviews.removeValue(forKey: job.id)
            }
            self.queue.set(job.id, .ready)
            self.queue.setOutdated(job.id, outdated)
            self.releaseRequest(job.id)
            self.modelRevision += 1
        }
        if !outdated { IwlsFetcher.chunkCache.purge(model.iwlsID) }
    }

    nonisolated static func isOutdated(_ model: ChsModel, for job: ChsJob) -> Bool {
        job.isCurrent ? ChsCurrentGateInfo.all.first { $0.id == job.id }?.isOutdated(model) == true : model.isOutdatedTide
    }

    /// Whether a paired phone's model is better than what this device shows. One
    /// from an earlier recipe beats nothing, or a 60-day answer, but not a full fit.
    func improves(_ model: ChsModel, for job: ChsJob) -> Bool {
        !Self.isOutdated(model, for: job) || provisional.contains(job.id)
            || (tideRecords[job.id] == nil && currentRecords[job.id] == nil)
    }

    #if os(watchOS)
    private nonisolated func copyPhoneModels(_ jobs: [ChsJob]) async throws {
        let requests = jobs.map { ChsModelRequest(stationID: $0.id, isCurrent: $0.isCurrent) }
        let models = try await ChsModelTransfer.shared.models(for: requests)
        for job in jobs {
            guard let model = models[job.id] else { continue }
            guard await MainActor.run(body: { self.improves(model, for: job) }) else { continue }
            try await land(model, for: job)
            print("CHS model copied from phone: \(job.id)")
        }
    }
    #endif

    nonisolated static func reason(_ error: Error) -> String {
        switch error {
        case let chs as ChsError:
            switch chs {
            case .permanent(let reason), .transient(let reason), .incomplete(let reason): return reason
            case .networkDisabled: return "no connection"
            }
        case let iwls as IwlsError: return iwls.localizedDescription
        case let url as URLError: return url.localizedDescription
        default: return (error as NSError).localizedDescription
        }
    }

    /// The engine's validated tide window, ending yesterday. Deliberately
    /// not per-gate: per-gate windows are a currents-only concern.
    nonisolated static let tideFitDays = Double(ChsTideFit.days)

    private nonisolated func fit(_ info: ChsStationInfo, station: IwlsStation,
                                 fetcher: IwlsFetcher, fitter: ChsFitter) async throws -> ChsModel {
        // The STATION's today, on the app clock — not the device's. A phone
        // set to UTC, or a traveller outside Pacific time, would otherwise
        // anchor the window a day off (#230).
        let end = IwlsFetch.localMidnight(now: appNow(), timeZone: info.tz)
        let plan = Self.chunkPlan(days: Self.tideFitDays, end: end)
        await MainActor.run { self.queue.setProgress(info.id, done: 0, total: plan.count) }
        var samples: [ChsSample] = []
        for (index, chunk) in plan.enumerated() {
            try await MainActor.run { try self.yieldRefit(info.id) }
            samples += try await fetcher.wlp(stationID: station.id, chunk: chunk)
            await MainActor.run {
                self.queue.setProgress(info.id, done: index + 1, total: plan.count)
            }
        }
        samples.sort { $0.t < $1.t }
        // IWLS advertises wlp on stations it serves no water for, and can retire
        // one after this build's bundle was minted. Say so, rather than handing
        // the fitter nothing.
        guard !samples.isEmpty else {
            throw ChsError.permanent("\(info.name): IWLS served no wlp samples over \(Int(Self.tideFitDays)) d")
        }
        let start = plan.last?.start ?? end
        try await requireFullWindow(samples, for: info.id, name: info.name, start: start, end: end,
                                    sampleMinutes: ChsTideFit.sampleMinutes)
        let fit = try await fitter.fit(samples: samples, basis: ChsFitter.tideBasis)
        print("CHS fit \(info.id): \(samples.count) samples, \(Int(fit.fitMs)) ms, rms \(String(format: "%.1f", fit.rms * 100)) cm")
        return ChsModel(
            stationID: info.id, iwlsID: station.id, iwlsName: station.officialName,
            fittedAt: .now, fitStartMs: start.timeIntervalSince1970 * 1000,
            fitEndMs: end.timeIntervalSince1970 * 1000, recipe: ChsModel.tideRecipe,
            offset: fit.offset, rms: fit.rms, constituents: translatedLegacyFitPhases(fit.constituents))
    }

    /// A fit from part of its window can be far off, and nothing would replace it
    /// once it is stamped current. So a station already showing a fit from an
    /// earlier recipe keeps that one until CHS serves the whole window. Read at
    /// the end of the download: a model can arrive from the phone during it.
    func requireFullWindow(_ samples: [ChsSample], for id: String, name: String, start: Date, end: Date,
                           sampleMinutes: Int) throws {
        guard queue.job(id)?.outdated == true || outdatedGates.contains(id),
              !Self.coversWindow(samples, start: start, end: end, sampleMinutes: sampleMinutes) else { return }
        throw ChsError.transient("\(name): IWLS served only part of the fit window")
    }

    /// No day without a sample, and at least nine in ten of those expected.
    nonisolated static func coversWindow(_ samples: [ChsSample], start: Date, end: Date, sampleMinutes: Int) -> Bool {
        let day = 86_400_000.0
        let from = start.timeIntervalSince1970 * 1000, to = end.timeIntervalSince1970 * 1000
        let times = Set(samples.lazy.map(\.t).filter { $0 >= from && $0 <= to }).sorted()
        guard Double(times.count) >= 0.9 * (to - from) / (Double(sampleMinutes) * 60_000) else { return false }
        return zip([from] + times, times + [to]).allSatisfy { $1 - $0 <= day }
    }

    /// wcsp1+wcdp1 over the gate's OWN validated window, projected onto the CHS
    /// flood axis, fitted with the same native path as the tides. Most gates
    /// need 210 d — Rayleigh separation of K1/P1, which drive PNW diurnal
    /// inequality, needs ≥183 d — but four meet the full bar at 60 d and are
    /// final on their first fit (docs/validation/chs-currents.md).
    ///
    /// Chunks are fetched NEWEST FIRST, so the trailing 60 days land first and
    /// a 210-day gate can publish its fast answer at ~45 s and keep going. The
    /// 60-day chunks are the same chunks the 210-day fetch needs: no request is
    /// made twice, and nothing is thrown away.
    private nonisolated func fitCurrent(_ gate: ChsCurrentGateInfo, fetcher: IwlsFetcher,
                                        fitter: ChsFitter) async throws -> ChsModel {
        let station = try await fetcher.station(code: gate.stationCode, name: gate.name, latitude: gate.latitude,
                                                longitude: gate.longitude, series: "wcsp1")
        let end = IwlsFetch.localMidnight(now: appNow(), timeZone: gate.tz)
        let plan = Self.chunkPlan(days: gate.fitDays, end: end)
        let total = plan.count * 2 + 1
        try await MainActor.run {
            self.queue.setProgress(gate.id, done: 0, total: total)
            try self.yieldRefit(gate.id)
        }
        let meta = try await fetcher.metadata(stationID: station.id)
        await MainActor.run { self.queue.setProgress(gate.id, done: 1, total: total) }
        guard let flood = meta.floodDirection, let ebb = meta.ebbDirection else {
            throw ChsError.permanent("\(gate.name): IWLS metadata has no flood axis")
        }
        let provisionalCut = end.addingTimeInterval(-ChsCurrentGateInfo.provisionalDays * 86_400)
        var speeds: [ChsSample] = [], dirs: [ChsSample] = []
        // A gate already showing a full fit from an earlier recipe keeps it until the new full fit lands.
        let showsFullFit = await MainActor.run { self.currentRecords[gate.id] != nil && !self.provisional.contains(gate.id) }
        var fastAnswerDone = !gate.offersProvisional || showsFullFit

        for (index, chunk) in plan.enumerated() {
            try await MainActor.run { try self.yieldRefit(gate.id) }
            speeds += try await fetcher.series("wcsp1", stationID: station.id, chunk: chunk)
            await MainActor.run {
                self.queue.setProgress(gate.id, done: index * 2 + 2, total: total)
            }
            try await MainActor.run { try self.yieldRefit(gate.id) }
            dirs += try await fetcher.series("wcdp1", stationID: station.id, chunk: chunk)
            await MainActor.run {
                self.queue.setProgress(gate.id, done: index * 2 + 3, total: total)
            }
            // The trailing 60 days are in: publish the fast answer and carry on.
            guard !fastAnswerDone, chunk.start <= provisionalCut else { continue }
            fastAnswerDone = true
            let model = try await model(gate: gate, station: station, flood: flood, ebb: ebb,
                                        start: chunk.start, end: end,
                                        fitDays: ChsCurrentGateInfo.provisionalDays,
                                        speeds: speeds, dirs: dirs, fitter: fitter)
            try Task.checkCancellation()
            await MainActor.run { self.publishProvisional(gate, model) }
#if DEBUG
            if IwlsFetcher.fixtureScenario == "provisional-final" {
                try await IwlsFetcher.waitForFixtureRelease("after-provisional")
            }
#endif
        }
        return try await model(gate: gate, station: station, flood: flood, ebb: ebb,
                               start: plan.last?.start ?? end, end: end, fitDays: gate.fitDays,
                               speeds: speeds, dirs: dirs, fitter: fitter)
    }

    /// Project + fit + wrap. Refitting the widened sample set is 19–106 ms —
    /// cheap enough that the provisional stage costs nothing but the fit.
    nonisolated func model(gate: ChsCurrentGateInfo, station: IwlsStation,
                           flood: Double, ebb: Double, start: Date, end: Date,
                           fitDays: Double, speeds: [ChsSample], dirs: [ChsSample],
                           fitter: ChsFitter) async throws -> ChsModel {
        let samples = Self.project(speeds: speeds.sorted { $0.t < $1.t }, dirs: dirs, floodDirection: flood)
        guard !samples.isEmpty else {
            throw ChsError.permanent("\(gate.name): IWLS served no wcsp1/wcdp1 samples over \(Int(fitDays)) d")
        }
        // After the projection, which drops speeds without a direction.
        try await requireFullWindow(samples, for: gate.id, name: gate.name, start: start, end: end,
                                    sampleMinutes: ChsCurrentFit.sampleMinutes)
        let fit = try await fitter.fit(samples: samples, basis: ChsFitter.currentBasis)
        print("CHS current fit \(gate.id) @ \(Int(fitDays)) d: \(samples.count) samples, \(Int(fit.fitMs)) ms, rms \(String(format: "%.2f", fit.rms)) kn")
        return ChsModel(
            stationID: gate.id, iwlsID: station.id, iwlsName: station.officialName,
            fittedAt: .now, fitStartMs: start.timeIntervalSince1970 * 1000,
            fitEndMs: end.timeIntervalSince1970 * 1000, fitDays: fitDays, recipe: ChsCurrentFit.stamp,
            floodDirection: flood, ebbDirection: ebb,
            offset: fit.offset, rms: fit.rms, constituents: fit.constituents)
    }

    nonisolated static func chunkPlan(days: Double, end: Date) -> [ChsChunk] {
        IwlsFetch.chunkPlan(days: days, end: end)
    }

    /// Signed along-channel velocity: speed · cos(direction − floodDirection).
    /// The chs-constituents pipeline's own projection — linear, so equivalent
    /// to a full 2D fit projected onto the same axis. Samples without a
    /// matching direction stamp are dropped.
    nonisolated static func project(speeds: [ChsSample], dirs: [ChsSample],
                                    floodDirection: Double) -> [ChsSample] {
        ChsCurrentFit.project(speeds: speeds.map {
            HarmonicSample(time: Date(timeIntervalSince1970: $0.t / 1000), value: $0.v)
        }, directions: dirs.map {
            HarmonicSample(time: Date(timeIntervalSince1970: $0.t / 1000), value: $0.v)
        }, floodDirection: floodDirection).map {
            ChsSample(t: $0.time.timeIntervalSince1970 * 1000, v: $0.value)
        }
    }

    nonisolated static let resolveToleranceKm = IwlsFetch.resolveToleranceKm

    nonisolated static func resolve(_ info: ChsStationInfo, in list: [IwlsStation]) throws -> IwlsStation {
        try resolve(name: info.name, latitude: info.latitude, longitude: info.longitude,
                    series: "wlp", in: list)
    }

    nonisolated static func resolve(name: String, latitude: Double, longitude: Double,
                                    series: String, in list: [IwlsStation]) throws -> IwlsStation {
        try IwlsFetch.resolve(name: name, latitude: latitude, longitude: longitude,
                              series: series, in: list)
    }
}


enum ChsError: Error {
    case networkDisabled
    case permanent(String)
    case transient(String)
    case incomplete(String)

    static func isPermanent(_ error: Error) -> Bool {
        if case .permanent = error as? ChsError { return true }
        if case .incomplete = error as? ChsError { return true }
        if case .permanent = error as? IwlsError { return true }
        return false
    }
}

extension CurrentStationRecord {
    /// The paired reference tide port: a bundled NOAA record, or — for a CHS
    /// gate — the reference port's on-device fitted record (pending ports pair
    /// once their fit lands; until then the gate renders current-only).
    @MainActor var pairedTide: TideStationRecord? {
        tideReference.flatMap { rid in
            if let bundled = TideStationRecord.record(id: rid) { return bundled }
            if case .fitted(let record) = ChsFitService.shared.state(rid) { return record }
            return nil
        }
    }
}

extension ChsModelStore {
    /// UI-test hook: `-chsResetModels` wipes the store for a clean first run —
    /// including the fetched chunks and station list, or "first run" would
    /// silently be a resume.
    static func resetIfRequested() {
        guard CommandLine.arguments.contains("-chsResetModels") else { return }
        #if os(iOS)
        CurrentCalendarInvalidations.reset()
        #endif
        // The accepted tier is persisted now, and a simulator keeps App Group
        // defaults across an uninstall — without this a run that flipped the
        // switch on would leave every later run downloading the 150 km set.
        AppGroup.defaults.removeObject(forKey: AppGroup.downloadTierKey)
        AppGroup.defaults.removeObject(forKey: AppGroup.answeredDownloadAreasKey)
        AppGroup.defaults.removeObject(forKey: AppGroup.downloadAllCurrentsKey)
        AppGroup.defaults.removeObject(forKey: AppGroup.cancelledDownloadsKey)
        AppGroup.defaults.removeObject(forKey: AppGroup.requestedDownloadsKey)
        UserDefaults.standard.removeObject(forKey: ChsFitService.incompleteRetryKey)
        try? FileManager.default.removeItem(at: dir)
        IwlsFetcher.chunkCache.reset()
        try? FileManager.default.removeItem(at: IwlsFetcher.stationListCache)
    }
}

/// Where a fittable CHS station stands, in precedence order: what is happening
/// right now beats what is merely true. Replaces the five sentences
/// `chsPendingMessage` used to build.
@MainActor func cardStatus(id: String) -> CardStatus {
    cardStatus(ChsFitService.shared.queue.job(id), online: Connectivity.shared.online)
}

func cardStatus(_ job: ChsJob?, online: Bool, now: Date = appNow()) -> CardStatus {
    guard let job else { return online ? .notQueued : .notDownloaded }
    switch job.status {
    // A job stays `.downloading` after the signal drops, until its request
    // times out, so offline wins, as it does in `onlineGateStatus`.
    case .downloading: return online ? .downloading : .offline
    case .failed: return .failed
    case .ready: return .queued
    case .pending:
        guard online else { return .offline }
        if (job.retryAfter ?? .distantPast) > now { return .retrying }
        return .queued
    }
}
