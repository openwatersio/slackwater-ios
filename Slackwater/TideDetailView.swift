// Slackwater — GPL v3. Tide detail: a continuous strip beneath a fixed
// centerline and a rolling schedule anchored to the selected local week.
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import SwiftUI
import SlackwaterKit

/// The tide schedule's turns, each with its height; also the Premium sheet's print example.
func tideScheduleEntries(_ tl: TimelineData, imperial: Bool) -> [ScheduleEntry] {
    let unit = heightUnit(imperial: imperial)
    return tl.tideExtremes
        .filter { tl.scheduleRange.contains($0.time) }
        .map { ScheduleEntry(time: $0.time, pill: $0.kind == .high ? .high : .low,
                             value: "\(formatHeight($0.height, imperial: imperial)) \(unit)") }
        .sorted { $0.time < $1.time }
}

struct TideDetailView: View {
    let record: TideStationRecord
    var preview: ChsTidePreview? = nil
    @AppStorage(unitsKey, store: AppGroup.defaults) private var units = heightUnits()
    @AppStorage(AppGroup.skyBodiesKey, store: AppGroup.defaults) private var showsSkyBodies = true

    @State private var live = appNow()
    /// The single scrub time — whatever sits under the centerline.
    @State private var scrubTime = Timeline.introStart(for: appNow())
    /// Chunk cache + merged window + governed y-scale (TimelineChunks.swift).
    @State private var store: TimelineWindowStore?
    /// The ±15-day scan the Range tile's mark and its sheet both read. One per
    /// station, loaded off the main actor, deliberately not re-anchored by the
    /// scrub — see `TideStandingStore`.
    @State private var standings = TideStandingStore()
    @State private var previewTimeline: TimelineData?
    @State private var displayedPreview: ChsTidePreview?
    @State private var previewGate = ScrollGate()
    @State private var chsFittedAt: Date?
    /// The nearest current-series station inside `nearbyStationRadiusKm`, or
    /// nil. Computed once on appear — a catalog scan has no place in a body
    /// that re-evaluates on every scrub tick.
    @State private var nearbyCurrent: (item: StationItem, km: Double)?
    /// The local midnight the schedule week hangs from. `returnToNow`, the
    /// range bar's picker, and the settle-follow below move it.
    @State private var anchor = Date.distantPast
    /// The strip viewport's width, reported by the strip — the span the
    /// scale governor fits the curve against.
    @State private var viewportPts: CGFloat = 0
    /// Bumped when a preview clamp moves the selection, so the strip moves for it.
    @State private var clampRequests = 0
    /// The Range bars' week: the local midnight `RangeOutlook.week` moves.
    @State private var outlookWeek: Date?
    /// The opening slide, Now, and a picked date ride the strip through days
    /// on the way to a week already chosen for them; the bars ignore the ride
    /// until the scrub next rests.
    @State private var outlookHeld = true
    @ObservedObject private var premium = PremiumStore.shared
    @Environment(\.scenePhase) private var scenePhase
    /// This visit's live gauge readings (LiveReadings.swift), kept while the app is away so a return refreshes them.
    @State private var gauge: LiveReadingsStore?
    @State private var currentGauge: LiveGauge?
    @State private var liveLevels: LiveLevels?
    @State private var liveDrawing: LiveDrawing?
    /// Counts the live builds asked for, so one that finishes late is not adopted over a newer one.
    @State private var liveBuild = 0

    private var timeline: TimelineData? { store?.timeline ?? previewTimeline }
    private var activePreview: ChsTidePreview? { store == nil ? preview ?? displayedPreview : nil }

    private var imperial: Bool { units == "imperial" }
    private var tz: TimeZone { record.tz }
    private var unit: String { heightUnit(imperial: imperial) }
    private var scrubHeight: Double { exactHeight(at: scrubTime) }
    /// The live level under the centerline, while the gauge speaks for that moment.
    private var scrubLive: Double? {
        liveLevels?.level(at: scrubTime) { exactHeight(at: $0) }
    }
    private var nextExtreme: TideExtreme? {
        timeline?.tideExtremes.first { $0.time > scrubTime }
    }
    private var prevExtreme: TideExtreme? {
        timeline?.tideExtremes.last { $0.time <= scrubTime }
    }
    /// Metres per hour under the centerline, signed.
    private var scrubRate: Double { timeline?.rateAt(scrubTime) ?? 0 }
    /// The lead over the centerline, nil until a timeline is loaded.
    private var lead: TideLead? {
        timeline.map {
            TideLead(timeline: $0, scrubTime: scrubTime, height: scrubLive ?? scrubHeight, rate: scrubRate,
                     imperial: imperial, tz: tz, live: scrubLive != nil)
        }
    }
    /// The lead wearing the sky's ink and ground.
    private func shownLead(_ lead: TideLead?, sky: SkyState) -> TideLead? {
        guard var shown = lead else { return nil }
        shown.ink = sky.ink
        shown.chromeGround = sky.chromeGround
        return shown
    }
    /// The stop the pill names and its tap walks to: the next turn, a fast
    /// run's peak before it, or the sun's next rise or set when that comes
    /// first.
    private var nextStop: CommentaryStop? {
        guard let timeline else { return nil }
        return nextCommentaryStop(tideWaterStop(in: timeline, after: scrubTime),
                                  sun: showsSkyBodies ? timeline.days : [],
                                  after: scrubTime, drawn: timeline.drawnSpan)
    }
    private var commentary: CommentaryContent? {
        nextStop.map { commentaryContent($0, from: scrubTime) }
    }
    /// The fast-run peak the pill names, if that is its stop: the pill still
    /// leads to a warning, so it wears the peak's ramp colour.
    private var commentaryPeak: TideRatePoint? {
        guard let timeline, let stop = nextStop else { return nil }
        return tideFlowArrows(timeline.tideRates).first { $0.time == stop.time }
    }
    private func scrubToCommentary() {
        guard let target = nextStop?.time else { return }
        scrubTime = target
    }

    var body: some View {
        let lead = lead
        let downloadNotice = activePreview?.coverage.map { coverage in
            AnyView(ChsDownloadNotice(stationID: record.id, end: coverage.upperBound, tz: tz))
        }
        let sky = SkyState(time: scrubTime, latitude: record.latitude, longitude: record.longitude,
                           days: timeline?.days ?? [],
                           eclipses: timeline?.eclipses ?? [])
        ScrubDetailScaffold(name: record.name, region: record.region,
                            favoriteId: record.id, tz: tz,
                            timeline: timeline, entries: scheduleEntries,
                            scrubTime: $scrubTime,
                            anchor: $anchor,
                            canPickDate: activePreview == nil,
                            onPicked: { picked in
                                if let coverage = activePreview?.coverage {
                                    anchor = todayLocal(tz)
                                    clamp(into: coverage)
                                } else { store?.jump(to: scrubTime, anchor: picked) }
                                holdOutlook(anchor)
                            },
                            topBackdrop: AnyView(SkyBackdrop(sky: sky)),
                            alertOffer: activePreview == nil ? lead.map { shown in
                                let reading = shown.reading
                                return tideAlertOffer(
                                    scrubbedAway: scrubbedAway(scrubTime, from: live),
                                    turnIsHigh: reading.atTurn ? reading.rising : nil,
                                    onEclipseContact: isOnEclipseContact(scrubTime, timeline?.eclipses ?? []),
                                    heightM: scrubHeight, rising: reading.rising, imperial: imperial)
                            } : nil,
                            downloadNotice: timeline?.isAtFogEnd(scrubTime) == true ? nil : downloadNotice,
                            edgeDownloadNotice: downloadNotice,
                            printable: printable,
                            above: { EmptyView() },
                            card: { tl in
                                let geo = TimelineGeo(data: tl, scale: store?.scale)
                                TimelineScrubStrip(data: tl, geo: geo,
                                                   imperial: imperial, now: live,
                                                   chromeInk: sky.ink,
                                                   scrubTime: $scrubTime,
                                                   onReturn: returnToNow,
                                                   onResumeScrubbedAway: { live = appNow() },
                                                   spokenLead: lead?.spoken ?? "",
                                                   commentary: commentary,
                                                   commentaryTint: commentaryPeak.flatMap { tideRateWarning($0.rate, over: sky.chromeGround) },
                                                   onCommentary: scrubToCommentary,
                                                   scrollGate: store?.gate ?? previewGate,
                                                   onViewportWidth: { viewportPts = $0 },
                                                   moveRequests: clampRequests,
                                                   live: liveDrawing)
                                    .overlay(alignment: .top) { shownLead(lead, sky: sky) }
                            },
                            links: { tl, jump in
                                VStack(spacing: 12) {
                                    liveLegend
                                    SummaryTiles(primary: range,
                                                 primaryDetail: rangeDetail(jump: jump),
                                                 primaryOutlook: AnyView(RangeOutlook(timeline: tl,
                                                     week: outlookWeek ?? dayLocal(scrubTime, tz), at: scrubTime)),
                                                 primarySymbol: rangeSymbol,
                                                 moon: sky.illumination, at: scrubTime, sunDays: tl.days,
                                                 moonAngle: sky.moonLightAngle,
                                                 eclipse: tl.eclipses.first { $0.underway(at: scrubTime) },
                                                 solarEclipse: tl.solarEclipses.first { $0.underway(at: scrubTime) },
                                                 solarObscuration: sky.obscuration,
                                                 onJump: jump,
                                                 latitude: record.latitude, longitude: record.longitude)
                                    StationLinksRow(stationId: record.id) {
                                        if let nearby = nearbyCurrent {
                                            NearbyStationLink(item: nearby.item, km: nearby.km)
                                        }
                                    }
                                }
                            },
                            bottom: {
                                VStack(spacing: 14) {
                                    footer
                                    stationDetails
                                }
                            })
            .onAppear {
                let linked = anchor != .distantPast
                if anchor == .distantPast { anchor = todayLocal(tz) }
                // Not the scrub's day: the opening slide starts two hours back, which after midnight is yesterday.
                if outlookWeek == nil { outlookWeek = linked ? dayLocal(scrubTime, tz) : todayLocal(tz) }
                if preview == nil, store == nil {
                    let s = TimelineWindowStore(source: .tide(record))
                    s.start(anchor: anchor, now: live, focus: linked ? scrubTime : FoldHandoff.pending(record.id))
                    store = s
                }
                RecentsStore.shared.record(record.id)
                if record.isChs {
                    chsFittedAt = ChsModelStore.load(record.id)?.fittedAt
                }
                if nearbyCurrent == nil,
                   let n = StationItem.nearest(.current, toLat: record.latitude, lon: record.longitude),
                   n.km <= nearbyStationRadiusKm {
                    nearbyCurrent = n
                }
            }
            .task(id: preview?.fetchedAt) {
                if anchor == .distantPast { anchor = todayLocal(tz) }
                if let preview, let coverage = preview.coverage {
                    displayedPreview = preview
                    anchor = todayLocal(tz)
                    clamp(into: coverage)
                    let record = record, now = live, day = anchor
                    let built = await Task.detached(priority: .userInitiated) {
                        TimelineData.build(preview: preview, tide: record, now: now, anchor: day)
                    }.value
                    guard !Task.isCancelled else { return }
                    previewTimeline = built
                } else if store == nil {
                    while !previewGate.isQuiet {
                        guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
                    }
                    guard !Task.isCancelled else { return }
                    let s = TimelineWindowStore(source: .tide(record))
                    s.start(anchor: anchor, now: live, focus: scrubTime)
                    store = s
                    previewTimeline = nil
                    chsFittedAt = record.isChs ? ChsModelStore.load(record.id)?.fittedAt : nil
                }
                // After the timeline, never before it: the strip is what the
                // reader is waiting for, and this scan only feeds a tile
                // caption and the sheet behind it.
                await standings.load(record: record, around: live)
                // The year costs about a second and only the sheet shows it,
                // so it comes after the fortnight and never blocks the strip.
                await standings.loadYear(record: record, around: live)
            }
            .task(id: LiveVisit(gauge: liveGaugeLink, active: scenePhase == .active)) { await followGauge() }
            .onChange(of: gauge?.revision) { rebuildLive() }
            .onChange(of: gauge?.asked) { followNow() }
            .task(id: chsExpiry) {
                guard let expiry = chsExpiry else { return }
                let remaining = expiry.timeIntervalSince(appNow())
                do {
                    if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                    while store?.gate.isQuiet == false { try await Task.sleep(for: .milliseconds(250)) }
                    try Task.checkCancellation()
                    followNow()
                } catch { return }
            }
            .onChange(of: scrubTime) { _, t in
                if !outlookHeld { outlookWeek = RangeOutlook.week(from: outlookWeek, scrub: t, tz: tz) }
                if let coverage = activePreview?.coverage {
                    clamp(into: coverage)
                } else { store?.focus(t, viewportPts: viewportPts) }
            }
            .onChange(of: live) { _, now in
                store?.setNow(now)
                // The gauge speaks up to now and no further, so a moved clock is a new reading of what is held.
                rebuildLive()
                // A preview is built once per fetch, so only a rebuild relabels its days.
                guard store == nil, let preview = displayedPreview, let built = previewTimeline,
                      built.today != dayLocal(now, tz) else { return }
                let record = record, day = built.anchor
                Task {
                    let relabelled = await Task.detached(priority: .userInitiated) {
                        TimelineData.build(preview: preview, tide: record, now: now, anchor: day)
                    }.value
                    if let relabelled, previewTimeline?.revision == built.revision { previewTimeline = relabelled }
                }
            }
            // The schedule follows a scrub that has settled somewhere outside
            // its window — the strip is endless now, and a list still describing
            // three weeks ago would be a lie. A cancelled sleep is a scrub
            // still in motion, same rest rule as the chrome row's.
            .task(id: scrubTime) {
                guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                if outlookHeld {
                    outlookHeld = false
                    outlookWeek = RangeOutlook.week(from: outlookWeek, scrub: scrubTime, tz: tz)
                }
                guard activePreview == nil else { return }
                // `Timeline.window`, not `scheduleRange`: the look-back is this anchor's own ink.
                if let tl = timeline,
                   let next = Timeline.reanchor(settledAt: scrubTime, anchor: tl.anchor, tz: tz) {
                    anchor = next
                    store?.setAnchor(anchor)
                }
            }
    }

    // MARK: - The lead reading, fixed over the centerline

    /// This swing's range: the extreme behind the scrub to the one ahead.
    private var range: (label: String, value: String, caption: String)? {
        guard let prev = prevExtreme, let next = nextExtreme else { return nil }
        return (String(localized: "Range", comment: "Tide-range summary label."),
                "\(formatHeight(abs(next.height - prev.height), imperial: imperial)) \(unit)",
                // One line, three claimants: `rangeCaption` owns the order.
                rangeCaption(record: record, swing: swingStanding, direction: rangeDirection))
    }

    /// Where THIS SWING sits among the fortnight's swings. The tile prints a
    /// swing, so the tile's mark ranks a swing: a station can have a big range
    /// on a day whose low is unremarkable, and ranking the level on a tile
    /// whose value is a range read as a conflation on screen.
    private var swingStanding: PeakStanding? {
        guard let prev = prevExtreme, let next = nextExtreme else { return nil }
        return standings.swing(abs(next.height - prev.height), time: next.time)
    }

    /// Where the turn ahead sits between the station's own floor and ceiling.
    /// A different question from the swing's, and it belongs to the sheet's
    /// max/min section rather than to the tile.
    private var standing: TideStanding? {
        nextExtreme.flatMap(standings.standing(at:))
    }

    /// The glyph beside the tile's label. A calendar where the water follows a
    /// year, otherwise a to-bar arrow for a marked turn — the same `⤒`/`⤓`
    /// sense the tile's own value carries: a swing is a distance between two
    /// turns, not a direction of travel.
    ///
    /// Seasonal outranks the mark here for the reason it outranks it in the
    /// caption: it changes how the whole screen should be read.
    private var rangeSymbol: String? {
        if record.seasonalRatio != nil { return "calendar" }
        guard let swingStanding, swingStanding.marks else { return nil }
        return "arrow.up.and.down"
    }

    /// Which way this swing runs, when there is nothing more pressing to say.
    private var rangeDirection: String {
        prevExtreme?.kind == .low
            ? String(localized: "low to high", comment: "Tide-range direction.")
            : String(localized: "high to low", comment: "Tide-range direction.")
    }

    /// The Range tile's sheet. It opens wherever there is something behind the
    /// number: a fortnight to rank this swing against, or water that follows a
    /// year. A station with neither keeps the inert tile it had.
    private func rangeDetail(jump: @escaping (Date) -> Void) -> (() -> AnyView)? {
        guard let range, record.seasonalRatio != nil || swingStanding != nil else { return nil }
        let place = record.name, ratio = record.seasonalRatio
        let standing = standing, swing = swingStanding, record = record
        let months = standings.months
        let imperial = imperial, unit = unit, now = live
        return {
            // Inside the closure, so the two Almanac searches run only while
            // the sheet is shown (the host re-evaluates this as it redraws)
            // and never on the timeline's ticks while it is closed, which
            // rebuild this builder.
            let phases = swing.map { SwingFigure.moonPhases(in: $0.window) } ?? []
            let seasons = YearFigure.seasonsAround(TideStanding.yearWindow(around: now, tz: record.tz), tz: record.tz)
            return AnyView(RangeDetailSheet(
                value: range.value, direction: self.rangeDirection,
                seasonalRatio: ratio, place: place,
                standing: standing, swing: swing, phases: phases, months: months, seasons: seasons,
                latDatum: record.latDatum, hatDatum: record.hatDatum,
                imperial: imperial, unit: unit, tz: record.tz, now: now, onJump: jump))
        }
    }

    /// A preview port prints only the fetched coverage, never `.computed(.tide(previewIdentity))`:
    /// the preview identity has no constituents, so that would be a month of empty days.
    private var printable: PrintableConfig? {
        let source: PrintableSource
        var moreHint: String?
        if let preview = activePreview {
            guard let coverage = preview.coverage else { return nil }
            let record = record, now = live
            source = .fetched(covered: [coverage.lowerBound..<coverage.upperBound], timeline: { w in
                TimelineData.build(preview: preview, tide: record, now: now, anchor: w)
            })
            moreHint = String(localized: "To print more days, close this and download the full predictions from the notice above.",
                              comment: "Printable tables sheet, under the note saying which days have predictions, for a tide place that shows only an online preview. The notice above the schedule offers the download.")
        } else {
            source = .computed(.tide(record))
        }
        let facts = PrintFacts(name: record.name, region: record.region,
                               units: printableUnitName(unit),
                               datum: record.chartDatum,
                               source: printSourceLabel(id: record.id, publisher: record.source),
                               link: shareURL(forStationID: record.id, at: nil, tz: tz))
        return PrintableConfig(source: source, kind: .tide(heightUnit: unit), facts: facts,
                               entries: scheduleEntries, moreHint: moreHint)
    }

    // MARK: - Rolling multi-day schedule (turns, day-grouped)

    private func scheduleEntries(_ tl: TimelineData) -> [ScheduleEntry] {
        tideScheduleEntries(tl, imperial: imperial)
    }

    // The provenance/confidence marking (chs-online spec §2d, §7d — simplified
    // to plain language, design pass M4.3): lead with where the data came
    // from, keep the honesty clause that the numbers are device-computed. The
    // full clause-10 licence statement carries its weight in Settings.
    private var footer: some View {
        DetailFooter(stationID: record.id, scrubTime: scrubTime, tz: tz) {
            if activePreview != nil {
                Text("Official CHS tide predictions, downloaded to this device. Heights are above LLWLT chart datum.")
                    .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                    .multilineTextAlignment(.center)
            } else if record.isChs {
                Text("\(record.chartDatum) chart datum. Downloaded from CHS (IWLS), then fitted and computed on this device. These are not CHS-published predictions.")
                    .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                    .multilineTextAlignment(.center)
            } else if let ref = record.referenceRecord {
                // A different accuracy class, and the reference can be far
                // away (Nurse Channel sits 600 km from Settlement Point).
                Text("\(record.chartDatum) chart datum. Based on \(ref.name) tides and NOAA's published offsets; computed on this device.")
                    .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                    .multilineTextAlignment(.center)
            } else if record.id.hasPrefix("noaa/") {
                Text("\(record.chartDatum) chart datum. NOAA harmonic prediction.")
                    .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                    .multilineTextAlignment(.center)
            } else if let source = record.source {
                // Kartverket's terms ask to be named wherever its data is used.
                Text(tideSourceNotice(chartDatum: record.chartDatum, source: source))
                    .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                    .multilineTextAlignment(.center)
            }
            liveCreditLine
        }
    }

    @ViewBuilder private var liveCreditLine: some View {
        if liveDrawing != nil, let gauge {
            credit(currentGauge?.isCHS == true ? gauge.attribution.joined(separator: " · ") : liveCredit(attribution: gauge.attribution))
        } else {
            withCHSReading { _, attribution in credit(attribution) }
        }
    }

    private func credit(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("detail-live-credit")
    }

    // MARK: - Live readings

    private var chsExpiry: Date? {
        guard currentGauge?.isCHS == true else { return nil }
        return gauge?.readings.last?.time.addingTimeInterval(stillwellReach)
    }

    // The timestamp belongs to the latest measurement even when scrubbing through history.
    @ViewBuilder private func withCHSReading<Content: View>(
        @ViewBuilder content: @escaping (LiveReading, String) -> Content
    ) -> some View {
        if currentGauge == liveGaugeLink, currentGauge?.isCHS == true, let gauge,
           !gauge.attribution.isEmpty, gauge.freshReading(at: appNow()) != nil {
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                if let fresh = gauge.freshReading(at: appNow()) {
                    content(fresh, gauge.attribution.joined(separator: " · "))
                }
            }
        }
    }

    @ViewBuilder private var liveLegend: some View {
        if liveDrawing != nil || chsExpiry != nil {
            VStack(spacing: 4) {
                if liveDrawing != nil { LiveLegend() }
                withCHSReading { reading, _ in
                    HStack(spacing: 6) {
                        Text(verbatim: "\(formatHeight(reading.level, imperial: imperial)) \(unit)")
                            .font(.caption.monospacedDigit()).foregroundStyle(SN.paper)
                        Text("Measured at \(cardTime(reading.time, tz))",
                             comment: "Tide detail legend. The time is when the gauge measured the water level, in the station’s time zone.")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SN.foam.opacity(0.7))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("detail-measured-height")
                }
            }
        }
    }

    /// The gauge this detail asks, nil for everyone the readings are not for.
    private var liveGaugeLink: LiveGauge? {
        #if PREMIUM_ENABLED
        liveGauge(for: record, premium: premium.isPremium, preview: activePreview != nil)
        #else
        nil
        #endif
    }

    /// Asks for readings while this detail is on screen with the app active; the task is cancelled when either ends.
    private func followGauge() async {
        if currentGauge != liveGaugeLink {
            gauge = nil
            currentGauge = liveGaugeLink
            rebuildLive()
        }
        guard let link = currentGauge, scenePhase == .active else { return }
        if gauge == nil {
            guard let source = liveSource(link) else { return }
            gauge = LiveReadingsStore(source: source, overlap: stillwellLate,
                                      scope: link.isCHS ? .chsDetail : .stillwellDetail)
        }
        // Predictions first: the strip's opening frames are drawn before any reading is asked for.
        guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
        await gauge?.run()
    }

    private func liveSource(_ link: LiveGauge) -> (any LiveSource)? {
        #if DEBUG
        if FixtureLiveSource.enabled { return FixtureLiveSource(station: record.engineStation) }
        #endif
        return networkKillSwitch ? nil : link.appSource
    }

    /// A request came back, answered or not: carry a reader resting at now forward, so a gauge that has gone
    /// quiet stops speaking for now even when no new answer arrives. A strip in motion is left to its reader.
    private func followNow() {
        guard gauge?.readings.isEmpty == false, !scrubbedAway(scrubTime, from: live),
              store?.gate.isQuiet != false else { return }
        live = appNow()
        clampRequests += 1
        scrubTime = live
    }

    /// Reads the readings in hand against the prediction as of the detail's clock. The prediction work runs
    /// off the main actor; only the newest build is adopted.
    private func rebuildLive() {
        liveBuild &+= 1
        let build = liveBuild
        guard let gauge, !gauge.attribution.isEmpty, !gauge.readings.isEmpty else { return setLive(nil) }
        let measured = currentGauge?.isCHS == true
        let readings = gauge.readings, now = live, station = record.engineStation
        Task {
            let built = await Task.detached(priority: .userInitiated) { () -> (LiveLevels, LiveDrawing)? in
                let predicted: (Date) -> Double? = { t in
                    station.heights(from: t, to: t.addingTimeInterval(1), step: 1).first?.height
                }
                guard let levels = LiveLevels(readings: readings, predicted: predicted, now: now, reach: stillwellReach, measured: measured),
                      let first = levels.stretches.first?.from else { return nil }
                // The strip's own prediction samples, so the live line bends where the drawn prediction does.
                let step: TimeInterval = 600
                let samples = stride(from: (first.timeIntervalSince1970 / step).rounded(.up) * step,
                                     through: now.timeIntervalSince1970, by: step).map(Date.init(timeIntervalSince1970:))
                return (levels, LiveDrawing(levels: levels, predicted: predicted, samples: samples, revision: build))
            }.value
            guard build == liveBuild else { return }
            setLive(built?.0, built?.1)
        }
    }

    private func setLive(_ levels: LiveLevels?, _ drawing: LiveDrawing? = nil) {
        liveLevels = levels
        liveDrawing = drawing
        store?.live = drawing
    }

    private var stationDetails: some View {
        StationDetails {
            StationDetailRow("Datum", record.detailsDatum)
            StationDetailNote("Heights are measured from chart datum. A negative value predicts less water than the charted depth.")
            StationDetailRow("Station", record.id)
            StationDetailRow("Position", formatCoord(lat: record.latitude, lon: record.longitude))
            StationDetailRow("Time zone", record.timezone)
            if activePreview != nil {
                StationDetailRow("Prediction", String(localized: "Official CHS predictions"))
            } else if let ref = record.referenceRecord {
                StationDetailRow("Reference", "\(ref.name), \(Int(distanceKm(record.latitude, record.longitude, ref.latitude, ref.longitude).rounded())) km away")
                StationDetailRow("Prediction", "NOAA reference highs and lows, adjusted by published offsets and computed on this device")
            } else {
                StationDetailRow("Prediction", "\(record.constituents.count) harmonic constituents computed on this device")
            }
            if let chsFittedAt {
                HStack(alignment: .firstTextBaseline) {
                    Text("Data downloaded")
                    Spacer()
                    Text(chsFittedAt, style: .relative)
                }
                .font(.caption)
            }
        }
    }

    // MARK: - Data

    /// Engine-exact height — the same call the old model's committed readout
    /// made, so the now-readout is unchanged by the scrub rework.
    private func exactHeight(at t: Date) -> Double {
        if let preview = activePreview { return preview.height(at: t) ?? 0 }
        return record.engineStation.heights(from: t, to: t.addingTimeInterval(1), step: 1).first?.height ?? 0
    }

    private func clamp(into coverage: ClosedRange<Date>) {
        let clamped = min(max(scrubTime, coverage.lowerBound), coverage.upperBound)
        guard clamped != scrubTime else { return }
        clampRequests += 1
        scrubTime = clamped
    }

    private func returnToNow() {
        live = appNow()
        // The anchor too: return-to-now from a September window has to bring
        // the whole schedule week back, not just park the centerline. The
        // strip itself rides home animated within `Timeline.snapJumpHours`
        // and lands unanimated past it — the scrubber decides by distance;
        // the store only guarantees now's chunks exist.
        anchor = todayLocal(tz)
        holdOutlook(anchor)
        store?.jump(to: live, anchor: anchor)
        if let coverage = activePreview?.coverage {
            scrubTime = min(max(live, coverage.lowerBound), coverage.upperBound)
        } else { scrubTime = live }
    }

    private func holdOutlook(_ week: Date) {
        outlookWeek = week
        outlookHeld = true
    }
}

/// Progress stays local to this notice so each downloaded chunk does not rebuild the timeline.
struct ChsDownloadNotice: View {
    let stationID: String
    var end: Date? = nil
    let tz: TimeZone
    var gate: ChsCurrentGateInfo? = nil
    @ObservedObject private var downloads = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared

    var body: some View {
        let status = cardStatus(id: stationID)
        VStack(alignment: .center, spacing: 8) {
            Text("Additional data is required to improve accuracy")
            StationDownloadProgress(value: downloads.queue.job(stationID)?.downloadProgress ?? 0)
                .accessibilityValue(Text(status.label))
            if status == .offline || status == .notDownloaded {
                Text("More data will download when you reconnect")
            } else if status == .failed {
                Text("Additional download failed. Your downloaded predictions remain available.")
            } else if status == .retrying {
                CardStatusStrip(status: status)
            }
            if let end {
                Text("Predictions available through \(end.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: tz)))")
                    .foregroundStyle(SN.foam.opacity(0.7))
            }
            if let gate {
                Text(gate.provisionalHeadline)
                    .foregroundStyle(SN.foam.opacity(0.7))
            }
        }
        .font(.caption)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .accessibilityIdentifier("chs-download-notice")
    }
}

/// "Falling 5.2 ft/hr" while the water moves faster than the ramp's first
/// anchor — the reason the line is yellow — else nil. `rate` is metres per
/// hour, signed; the height formatter converts it like a height.
func tideRateReading(rate: Double, imperial: Bool) -> String? {
    guard abs(rate) >= tideMovementRampAnchorsMHr[0] else { return nil }
    let value = formatHeight(abs(rate), imperial: imperial)
    let unit = heightUnit(imperial: imperial)
    return rate < 0
        ? String(localized: "Falling \(value) \(unit)/hr", comment: "Fast tide movement. Values are a formatted rate and compact height unit; '/hr' remains notation.")
        : String(localized: "Rising \(value) \(unit)/hr", comment: "Fast tide movement. Values are a formatted rate and compact height unit; '/hr' remains notation.")
}

/// The tide's next stop: its next high or low, or a fast run's fastest
/// point before it. A fast run is one stop, so once the selection reaches
/// its peak the turn is next.
func tideWaterStop(in timeline: TimelineData, after time: Date) -> CommentaryStop? {
    let drawn = timeline.drawnSpan
    let turn = firstCommentaryStop(timeline.tideExtremes, at: \.time, after: time, drawn: drawn).map {
        let high = $0.kind == .high
        return CommentaryStop(time: $0.time,
                              label: high
                                ? String(localized: "High", comment: "High-tide event label.")
                                : String(localized: "Low", comment: "Low-tide event label."),
                              spokenLabel: high
                                ? String(localized: "High tide", comment: "VoiceOver tide-event label.")
                                : String(localized: "Low tide", comment: "VoiceOver tide-event label."),
                              systemImage: high ? "arrow.up" : "arrow.down")
    }
    let peak = firstCommentaryStop(tideFlowArrows(timeline.tideRates), at: \.time, after: time, drawn: drawn)
    return [turn, peak.map(tideRatePeakStop)].compactMap { $0 }.min { $0.time < $1.time }
}

/// "Rising, 2.3 feet per hour": the rate as VoiceOver reads it, after the
/// state or the whole reading, since "ft/hr" is notation.
func spokenTideRate(after spoken: String, rate: Double, imperial: Bool) -> String {
    let value = formatHeight(abs(rate), imperial: imperial)
    let unit = spokenUnit(heightUnit(imperial: imperial))
    return String(localized: "\(spoken), \(value) \(unit) per hour", comment: "VoiceOver tide reading while the water moves fast. Values are the spoken state or reading, a formatted rate, and its spoken height unit.")
}

/// A fast run's fastest point as a commentary stop. Its rate is the lead's
/// to say; the pill names the moment.
func tideRatePeakStop(_ peak: TideRatePoint) -> CommentaryStop {
    peak.rate < 0
        ? CommentaryStop(time: peak.time,
                         label: String(localized: "Fastest fall", comment: "Tide event: the falling tide's fastest point."),
                         spokenLabel: String(localized: "Fastest falling tide", comment: "VoiceOver tide-event label."),
                         systemImage: "arrow.down.right")
        : CommentaryStop(time: peak.time,
                         label: String(localized: "Fastest rise", comment: "Tide event: the rising tide's fastest point."),
                         spokenLabel: String(localized: "Fastest rising tide", comment: "VoiceOver tide-event label."),
                         systemImage: "arrow.up.right")
}

#Preview {
    NavigationStack {
        TideDetailView(record: TideStationRecord.record(id: TideStationRecord.fridayHarborID)!)
    }
}

/// Source transformations and required credits belong beside the prediction they describe.
func tideSourceNotice(chartDatum: String, source: String) -> String {
    let credit: String
    switch source {
    case "Danish Meteorological Institute":
        credit = String(localized: "Danish stations: harmonic constants fitted from Danish Meteorological Institute (DMI) predictions under CC BY 4.0 (dmi.dk).")
    case "Japan Meteorological Agency":
        credit = String(localized: "Japanese stations: Japan Meteorological Agency website (data.jma.go.jp/gmd/kaiyou/db/tide/suisan/station2026.php), under Public Data License 1.0 (digital.go.jp/resources/open_data/public_data_license_v1.0; CC BY 4.0: creativecommons.org/licenses/by/4.0/). Edited by Open Waters: constituent names, units and phases converted; tidal datums derived. Gauge positions: TICON-4 (Hart-Davis, Dettmering, Seitz, 2025; doi.org/10.17882/109129), CC BY 4.0.")
    case "Japan Coast Guard, Hydrographic and Oceanographic Department":
        credit = String(localized: "Japanese stations: Japan Coast Guard, Hydrographic and Oceanographic Department data under Government Standard Terms of Use 2.0 (www1.kaiho.mlit.go.jp/copyright.html). Edited by Open Waters: constituent names, units and phases converted; tidal datums derived.")
    default:
        return String(localized: "\(chartDatum) chart datum. Harmonic constants from \(source).")
    }
    let datum = String(localized: "\(chartDatum) chart datum", comment: "Station-detail datum. The value is a datum acronym.")
    return "\(datum). \(credit)"
}

#if DEBUG
/// `-liveFixture`: readings a little above the prediction, so the strip can be seen with no network.
struct FixtureLiveSource: LiveSource {
    let station: any TidePredicting
    var delay: Duration = .zero

    static var enabled: Bool { CommandLine.arguments.contains("-liveFixture") }

    func ask(_ ask: LiveAsk) async -> LiveAnswer {
        if delay > .zero {
            do {
                if let token = UserDefaults.standard.string(forKey: "liveFixtureToken") {
                    try await IwlsFetcher.waitForFixtureRelease("live-card", token: token)
                } else {
                    try await Task.sleep(for: delay)
                }
            } catch {
                return .failed
            }
        }
        let newest = min(ask.to, appNow().addingTimeInterval(-12 * 60))
        guard newest > ask.from else { return .readings([], attribution: ["Fixture gauge"]) }
        let start = Date(timeIntervalSince1970: (ask.from.timeIntervalSince1970 / 360).rounded(.up) * 360)
        let readings = station.heights(from: start, to: newest, step: 360).map { p in
            let s = p.time.timeIntervalSince1970
            return LiveReading(time: p.time, level: p.height + 0.45 + 0.08 * sin(s / 20_000) + 0.01 * sin(s / 700))
        }
        return .readings(readings, attribution: ["Fixture gauge"])
    }
}
#endif
