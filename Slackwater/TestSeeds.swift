// Slackwater — GPL v3. UI-test seed hooks: the -seed*/-reset* launch
// arguments SlackwaterApp.init honours, and the synthetic state they write.
import Foundation

#if DEBUG
/// The launch-argument hooks a UI test drives the app with, applied once from
/// `SlackwaterApp.init` before anything reads the state they write.
@MainActor func applySeedHooksIfRequested() {
    // UI-test hooks, like -chsResetModels: -resetLocationAsk makes the list
    // ask for location on appear, as a first run does; -seedLocationAsk
    // marks it already asked (arguments-domain values would mask the in-app
    // write, so tests set persisted state explicitly instead).
    if CommandLine.arguments.contains("-resetLocationAsk") {
        UserDefaults.standard.removeObject(forKey: locationAskedKey)
    }
    if CommandLine.arguments.contains("-seedLocationAsk") {
        UserDefaults.standard.set(true, forKey: locationAskedKey)
    }
    // Same shape as -resetLocationAsk/-seedLocationAsk: a UI test forces or
    // suppresses the first-run tour by writing the persisted flag, because an
    // arguments-domain value would mask the in-app write. The reset clears the
    // iCloud copy too, even under -noCloudSync: a deep link cold-launches the app
    // without the test's arguments, and that launch uploads the -seedTour flag
    // the earlier tests left behind.
    if CommandLine.arguments.contains("-resetTour") {
        UserDefaults.standard.removeObject(forKey: seenTourKey)
        NSUbiquitousKeyValueStore.default.removeObject(forKey: seenTourKey)
    }
    if CommandLine.arguments.contains("-seedTour") {
        UserDefaults.standard.set(true, forKey: seenTourKey)
    }
    if CommandLine.arguments.contains("-resetSeriesFilter") {
        UserDefaults.standard.removeObject(forKey: seriesFilterKey)
    }
    if CommandLine.arguments.contains("-resetUnits") {
        AppGroup.defaults.removeObject(forKey: unitsKey)
        AppGroup.defaults.removeObject(forKey: speedUnitKey)
        AppGroup.defaults.removeObject(forKey: setFormatKey)
    }
    if CommandLine.arguments.contains("-resetComfortCurrent") {
        AppGroup.defaults.removeObject(forKey: AppGroup.slackWindowSpeedKey)
    }
    if CommandLine.arguments.contains("-resetSkyBodies") {
        AppGroup.defaults.removeObject(forKey: AppGroup.skyBodiesKey)
    }
    if CommandLine.arguments.contains("-skyBodiesOff") {
        AppGroup.defaults.set(false, forKey: AppGroup.skyBodiesKey)
    }
    // -comfortCurrent <kn> writes the setting, so a shot can match the
    // Settings frame it sits beside.
    if let at = CommandLine.arguments.firstIndex(of: "-comfortCurrent"),
       CommandLine.arguments.indices.contains(at + 1),
       let kn = Double(CommandLine.arguments[at + 1]) {
        AppGroup.defaults.set(kn, forKey: AppGroup.slackWindowSpeedKey)
    }
    if CommandLine.arguments.contains("-resetChosenStations") {
        AppGroup.defaults.removeObject(forKey: AppGroup.chosenStationsKey)
    }
    // Through the store, not the key: `SlackwaterApp.init` wires `AlertRuleStore.shared` before
    // this runs, so the store already holds whatever the key held (docs/alerts.md §7.1).
    if CommandLine.arguments.contains("-resetAlerts") {
        AlertRuleStore.shared.rules.map(\.id).forEach { AlertRuleStore.shared.remove($0) }
    }
    // -seedTideModel <id> (UserDefaults argument domain): writes a
    // synthetic fitted model for one bundled CHS tide port, so a derived
    // gate whose reference it is (Malibu Rapids ← Point Atkinson) renders
    // its detail offline in the fast plan. Opposite ordering trap to
    // -seedOnlineWindow below: ChsFitService.shared's init reads the model
    // directory ONCE into `tideRecords`, so this seed must be on disk
    // BEFORE anything touches `.shared` — and never combined with
    // -chsResetModels, whose wipe runs inside that same later init and
    // would delete the seed. The hook wipes the store itself instead.
    if let id = UserDefaults.standard.string(forKey: "seedTideModel") {
        seedTideModel(stationID: StationSuccessors.resolve(id))
    }
    if let id = UserDefaults.standard.string(forKey: "seedCurrentModel") {
        seedCurrentModel(stationID: StationSuccessors.resolve(id),
                         provisional: CommandLine.arguments.contains("-seedCurrentProvisional"))
    }
    // -seedOnlineWindow <id> (UserDefaults argument domain): writes a
    // fetched-looking ChsOnlineWindow for one of the online (fit-reject)
    // gates, so a UI test can land on OnlineGateDetailView's fetched
    // single-track detail with no network.
    if let id = UserDefaults.standard.string(forKey: "seedOnlineWindow") {
        // Trap: ChsFitService.shared's own init calls
        // ChsModelStore.resetIfRequested(), which wipes ChsModelStore.dir
        // — the same directory the seed file below lands in. `shared` is a
        // lazy `static let`, so if nothing has touched it yet, its init
        // (and the wipe) fires the first time something does — e.g. the
        // list view's `.task` — which would run AFTER this seed write and
        // silently delete it. Touch `.shared` now so the one-time
        // init/reset happens before the write, never after.
        _ = ChsFitService.shared
        seedOnlineWindow(stationID: StationSuccessors.resolve(id))
    }
    // -seedOnlineFarWindow <id>: same trap, same fix — a second, DISJOINT
    // seeded block (#67 item 4) for the hermetic two-block UI proof.
    if let id = UserDefaults.standard.string(forKey: "seedOnlineFarWindow") {
        _ = ChsFitService.shared
        seedOnlineFarWindow(stationID: StationSuccessors.resolve(id))
    }
    // -seedOnlineMonth <id>: same trap, same fix — a fresh download's month
    // from two days back, so the status reads "Through <date>" and no daily
    // refresh is due.
    if let id = UserDefaults.standard.string(forKey: "seedOnlineMonth") {
        _ = ChsFitService.shared
        seedOnline(stationID: StationSuccessors.resolve(id), offsetDays: -2, spanDays: Int(Timeline.onlineFetchDays) + 2)
    }
    // Clears the iCloud copy even under -noCloudSync, as -resetTour does: a cold launch
    // without the test's arguments would otherwise adopt an earlier test's free day.
    if CommandLine.arguments.contains("-resetFreeDay") {
        FreeDayStore.shared.reset()
        NSUbiquitousKeyValueStore.default.removeObject(forKey: AppGroup.freeDayStartKey)
    }
    if CommandLine.arguments.contains("-seedFreeDay") {
        FreeDayStore.shared.seed(lastStart: appNow())
    }
    // -seedFreeDayCalendar <id>: a subscription a free day turned on, as it reads once that
    // day has ended. After -resetCalendars, which the store applies when first read.
    if let i = CommandLine.arguments.firstIndex(of: "-seedFreeDayCalendar"),
       CommandLine.arguments.indices.contains(i + 1) {
        let id = StationSuccessors.resolve(CommandLine.arguments[i + 1])
        StationCalendarStore.shared.subscribe(id, notify: false, freeDay: true)
    }
    // This month's free day, used and over: a day ago, or the month's first instant when that
    // falls in last month. On the 1st that start is still running unless the test also passes
    // -freeDayLength 1, which ends it a second after it starts.
    if CommandLine.arguments.contains("-seedFreeDayUsed") {
        let now = appNow()
        let monthStart = Calendar.current.dateInterval(of: .month, for: now)?.start ?? now
        FreeDayStore.shared.seed(lastStart: max(now - FreeDay.length, monthStart))
    }
}

private func resetSeedDownloadChoices() {
    UserDefaults.standard.removeObject(forKey: ChsFitService.incompleteRetryKey)
    for key in [AppGroup.answeredDownloadAreasKey, AppGroup.downloadTierKey, AppGroup.downloadAllCurrentsKey,
                AppGroup.cancelledDownloadsKey, AppGroup.requestedDownloadsKey] {
        AppGroup.defaults.removeObject(forKey: key)
    }
}

/// UI-test hook (`-seedTideModel <id>`): a plausible M2+K1 harmonic model for
/// one bundled CHS tide port, stored as if fitted on this device — the
/// reference-port fit a derived gate's slacks derive from, with no network
/// (issue #38). Amplitudes/offset are Point-Atkinson-ish metres; any
/// plausible shape gives SlackwaterKit real highs and lows to lag into slacks.
/// Wipes the model store AND the chunk store first, so the seed is the WHOLE
/// state `ChsFitService.init` finds — determinism without `-chsResetModels`,
/// which this hook must never be combined with (see the init comment). The
/// chunk store matters as much as the model one: a leftover chunk from a
/// full-plan run lets the derived gate render off cached CHS predictions
/// instead of this fit, and the test then passes without exercising what it
/// names.
private func seedTideModel(stationID: String) {
    guard ChsStationInfo.all.contains(where: { $0.id == stationID }) else { return }
    try? FileManager.default.removeItem(at: ChsModelStore.dir)
    resetSeedDownloadChoices()
    IwlsFetcher.chunkCache.reset()
    let now = appNow()
    let model = ChsModel(
        stationID: stationID, iwlsID: "seeded", iwlsName: "\(stationID) (seeded)",
        fittedAt: now, fitStartMs: (now.timeIntervalSince1970 - 60 * 86_400) * 1000,
        fitEndMs: now.timeIntervalSince1970 * 1000,
        // `-seedOutdatedFit`: as a version before tide fits recorded a recipe saved it.
        recipe: CommandLine.arguments.contains("-seedOutdatedFit") ? nil : ChsModel.tideRecipe,
        offset: 3.0, rms: 0.05,
        constituents: [Con(name: "M2", amplitude: 1.5, phase: 0),
                       Con(name: "K1", amplitude: 0.9, phase: 90)])
    try? ChsModelStore.save(model)
}

/// A stored current model. Service init classifies it through the production
/// `isProvisional` rule, so the seed supplies data, not a second state machine.
private func seedCurrentModel(stationID: String, provisional: Bool) {
    guard let gate = ChsCurrentGateInfo.all.first(where: { $0.id == stationID }) else { return }
    try? FileManager.default.removeItem(at: ChsModelStore.dir)
    resetSeedDownloadChoices()
    IwlsFetcher.chunkCache.reset()
    let now = appNow()
    let days = provisional ? ChsCurrentGateInfo.provisionalDays : gate.fitDays
    let model = ChsModel(
        stationID: stationID, iwlsID: "seeded", iwlsName: "\(gate.name) (seeded)",
        fittedAt: now, fitStartMs: (now.timeIntervalSince1970 - days * 86_400) * 1000,
        fitEndMs: now.timeIntervalSince1970 * 1000, fitDays: days, recipe: gate.recipe,
        floodDirection: 45, ebbDirection: 225, offset: 0, rms: 0.08,
        constituents: [Con(name: "M2", amplitude: 2.0, phase: 0),
                       Con(name: "K1", amplitude: 0.5, phase: 90)])
    try? ChsModelStore.saveCurrent(model)
}

/// UI-test hook (`-seedOnlineWindow <id>`): writes a
/// synthetic `ChsOnlineWindow` covering exactly `Timeline.window(anchor:)`'s
/// span for today — the same definition `ChsFitService.fetchOnlineWindow` uses
/// for a real fetch (`covers`'s neighborhood, ChsCurrentGate.swift) — so
/// `OnlineGateDetailView` reads it as
/// current and renders the fetched detail on first launch, no network
/// involved. An M2-ish sine (12.42h period, ~2 kn amplitude) at official-sample cadence
/// gives the strip real slacks and maxima to assert against, not a flat line.
///
/// `-chsResetModels` (ChsStation.swift) already clears this file too: it
/// removes the whole `ChsModelStore.dir`, the same directory online downloads
/// files live in beside the fitted `.json`/`-current.json` ones
/// (`ChsModelStore.onlineUrl`) — nothing extra to wipe there.
private func seedOnlineWindow(stationID: String) {
    seedOnline(stationID: stationID, offsetDays: nil, spanDays: nil)
}

/// UI-test hook (`-seedOnlineFarWindow <id>`): like
/// `seedOnlineWindow`, but a DISJOINT far block — [today+30d, today+85d],
/// wide enough that "two months out, cell 10" in the picker always lands a
/// whole strip inside it, and far enough that it can never merge with
/// today's block. Written through `saveOnline` so the test exercises the
/// real disjoint-save path (#67 item 4).
private func seedOnlineFarWindow(stationID: String) {
    seedOnline(stationID: stationID, offsetDays: 30, spanDays: 55)
}

/// nil offset = today's real window (`Timeline.window(anchor: today)`); an
/// offset seeds [today+offset, today+offset+span] instead.
private func seedOnline(stationID: String, offsetDays: Int?, spanDays: Int?) {
    guard let gate = ChsCurrentGateInfo.all.first(where: { $0.id == stationID }) else { return }
    let today = todayLocal(gate.tz)
    let start: Date, end: Date
    if let offsetDays, let spanDays {
        // Calendar days in the gate's zone, not seconds — a seeded window a
        // fixed 86,400 s off drifts an hour across a DST boundary.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = gate.tz
        start = cal.date(byAdding: .day, value: offsetDays, to: today)!
        end = cal.date(byAdding: .day, value: spanDays, to: start)!
    } else {
        let w = Timeline.window(anchor: today)
        start = w.start; end = w.end
    }
    let period = 12.42 * 3600.0   // M2 tidal period, seconds
    let amplitude = 2.0           // kn
    var times: [Double] = []
    var speeds: [Double] = []
    var t = start
    while t <= end {
        times.append(t.timeIntervalSince1970)
        speeds.append(amplitude * sin(2 * .pi * t.timeIntervalSince(start) / period))
        t = t.addingTimeInterval(ChsGrid.seconds)  // the official-sample cadence
    }
    let window = ChsOnlineWindow(
        axisOnly: true, stationID: gate.id, iwlsName: "\(gate.name) (seeded)", timezone: gate.timezone,
        fetchedAt: appNow(), start: start, end: end,
        floodDirection: 0, ebbDirection: 180, times: times, speeds: speeds)
    // `_ =` because `try?` re-wraps the merged window `saveOnline` returns,
    // and @discardableResult doesn't survive the Optional.
    _ = try? ChsModelStore.saveOnline(window)
}

#endif

/// `-scrubInstant <ISO 8601>` (UserDefaults argument domain): every detail
/// opened this run scrubs to that moment, the way a shared link's does
/// (`pendingScrubInstant`) — how the website screenshot walk lands on a
/// night, a sunrise and a noon (SlackwaterUITests/WebsiteScreenshots.swift).
#if DEBUG
let seededScrubInstant: Date? = UserDefaults.standard.string(forKey: "scrubInstant")
    .flatMap { ISO8601DateFormatter().date(from: $0) }
#else
let seededScrubInstant: Date? = nil
#endif

/// `-seedPremiumSheet [feature]`: the list presents the Premium sheet on launch, open on that
/// feature's card (a `PremiumFeature` raw value) or the first.
#if DEBUG
let seedsPremiumSheet = CommandLine.arguments.contains("-seedPremiumSheet")
let seededPremiumFeature: PremiumFeature? = CommandLine.arguments.firstIndex(of: "-seedPremiumSheet")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
    .flatMap(PremiumFeature.init(rawValue:))
#else
let seedsPremiumSheet = false
let seededPremiumFeature: PremiumFeature? = nil
#endif
