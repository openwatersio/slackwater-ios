// Slackwater — GPL v3. Current detail: a continuous current-only strip
// beneath a fixed centerline, with a rolling schedule and paired tide link.
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import SwiftUI
import SlackwaterKit

/// One schedule for every real-velocity current strip (harmonic or fetched
/// official samples): slack rows bare, turning points with speed + set bearing.
func scheduleEntries(_ tl: TimelineData, floodDeg: Double, ebbDeg: Double, speedUnit: String) -> [ScheduleEntry] {
    // `scheduleRange` hangs off the ANCHOR, not `today` — the list a September
    // window shows is September's. Never re-derive it from `tl.today` here.
    let out: [ScheduleEntry] = tl.currentEvents
        .filter { tl.scheduleRange.contains($0.time) }
        .map { e in
            switch e.kind {
            case .slack:
                ScheduleEntry(time: e.time, pill: .slack)
            case .maxFlood, .minFlood:
                ScheduleEntry(time: e.time, pill: e.kind.isMaximum ? .flood : .minFlood,
                              value: "\(formatSpeed(abs(e.speed), unit: speedUnit)) \(speedUnitLabel(speedUnit))",
                              arrowDeg: floodDeg)
            case .maxEbb, .minEbb:
                ScheduleEntry(time: e.time, pill: e.kind.isMaximum ? .ebb : .minEbb,
                              value: "\(formatSpeed(abs(e.speed), unit: speedUnit)) \(speedUnitLabel(speedUnit))",
                              arrowDeg: ebbDeg)
            }
        }
    return out.sorted { $0.time < $1.time }
}

// A comparison fit can draw a curve without claiming a passage window.
// Zero is the existing window-off setting. Keep the saved preference intact.
func currentDetailSource(_ record: CurrentStationRecord, experimental: Bool, windowSpeed: Double) -> TimelineSource {
    .current(record, threshold: experimental ? 0 : normalizedSlackThresholdKn(windowSpeed))
}

func subordinateCurrentFooter(stationName: String, referenceName: String) -> String {
    stationName == referenceName
        ? String(localized: "NOAA subordinate station: slacks and maxima, corrected by published offsets", comment: "Station provenance. Keep NOAA exact.")
        : String(localized: "NOAA subordinate station: \(referenceName)'s slacks and maxima, corrected by published offsets", comment: "Station provenance. The value is the reference-station name; keep NOAA exact.")
}

struct CurrentDetailView: View {
    private let station: CurrentStationRecord
    #if STILLWELL_COMPARISON
    private let comparisonAvailable: Bool
    #endif

    init(record: CurrentStationRecord) {
        station = record
        #if STILLWELL_COMPARISON
        comparisonAvailable = ComparisonReference.matchesBin33(record)
        #endif
    }

    #if STILLWELL_COMPARISON
    @State private var selection: CurrentStationRecord?
    private var experiment: CurrentStationRecord? { comparisonAvailable ? selection : nil }
    @State private var pickerVisible = false
    @State private var comparisonSchedule = ComparisonSchedule()
    @State private var comparisonStandings = CurrentStandingStore()
    private var record: CurrentStationRecord { experiment ?? station }
    private var experimental: Bool { experiment != nil }
    #else
    private var record: CurrentStationRecord { station }
    private var experimental: Bool { false }
    #endif

    @ViewBuilder private var modelPicker: some View {
        #if STILLWELL_COMPARISON
        if comparisonAvailable {
            StillwellDemo(referenceStation: station, selection: $selection, instant: scrubTime)
                .id(record.id)
                .onScrollVisibilityChange(threshold: 0.98) { pickerVisible = $0 }
        }
        #endif
    }

    @AppStorage(speedUnitKey, store: AppGroup.defaults) private var speedUnit = "kn"
    @AppStorage(AppGroup.slackWindowSpeedKey, store: AppGroup.defaults)
    private var slackWindowSpeed = defaultSlackThresholdKn
    @ObservedObject private var service = ChsFitService.shared

    @State private var live = appNow()
    @State private var scrubTime = Timeline.introStart(for: appNow())
    /// Chunk cache + merged window + governed y-scale (TimelineChunks.swift).
    @State private var store: TimelineWindowStore?
    /// The fortnight of maxima the Next max tile's mark and its sheet read.
    /// One scan per station, off the main actor — see `CurrentStandingStore`.
    @State private var standings = CurrentStandingStore()
    /// The local midnight the schedule week hangs from. `returnToNow`, the
    /// picker, and the settle-follow below move it.
    @State private var anchor = Date.distantPast
    @State private var viewportPts: CGFloat = 0
    /// This gate's stored model, for the station details' fit rows — how many
    /// days it was fitted from and when that download happened. Re-read
    /// whenever the record changes, since a refinement replaces both.
    @State private var chsModel: ChsModel?
    /// The nearest tide-series station inside `nearbyStationRadiusKm` — the
    /// discovery fallback when no curated `tideReference` pairs this station.
    /// Computed once on appear; the body re-evaluates on every scrub tick.
    @State private var nearbyTide: (item: StationItem, km: Double)?
    private var activeStandings: CurrentStandingStore {
        #if STILLWELL_COMPARISON
        if experimental { return comparisonStandings }
        #endif
        return standings
    }
    private var timeline: TimelineData? { store?.timeline }

    /// The gate identity behind a provisional fast answer — nil for a final
    /// model, which is what every readout below keys on.
    private var provisionalGate: ChsCurrentGateInfo? {
        service.isProvisional(record.id) ? record.chsGate : nil
    }

    private var pairedTide: TideStationRecord? { record.pairedTide }
    private var tz: TimeZone { record.tz }
    /// The engine-exact water under the centerline, the same call the
    /// committed readout has always made.
    private func lead(_ tl: TimelineData, ink: Color = .white) -> CurrentLead {
        var l = CurrentLead(timeline: tl, scrubTime: scrubTime, now: live, point: exactPoint(at: scrubTime),
                            floodDeg: record.floodDirection, ebbDeg: record.ebbDirection,
                            speedUnit: speedUnit, tz: tz, ink: ink, provisional: provisionalGate != nil, bounded: record.chsGate?.isBounded == true)
        #if STILLWELL_COMPARISON
        l.stillwellComparison = experimental
        l.showStationZone = comparisonAvailable
        #endif
        // The tile ranks the maximum it prints, against its own direction's.
        l.standing = l.nextMaxEvent.flatMap {
            activeStandings.standing(speed: $0.speed, time: $0.time, kind: $0.kind)
        }
        return l
    }

    private func detailSchedule(_ tl: TimelineData) -> [ScheduleEntry] {
        #if STILLWELL_COMPARISON
        if let experiment {
            return comparisonSchedule.entries(tl, record: experiment, unit: speedUnit)
        }
        #endif
        return scheduleEntries(tl, floodDeg: record.floodDirection,
                               ebbDeg: record.ebbDirection, speedUnit: speedUnit)
    }

    var body: some View {
        let sky = SkyState(time: scrubTime, latitude: record.latitude, longitude: record.longitude,
                           days: timeline?.days ?? [],
                           eclipses: timeline?.eclipses ?? [])
        ScrubDetailScaffold(name: station.name, region: station.region,
                            favoriteId: station.itemId, tz: tz,
                            timeline: timeline,
                            entries: detailSchedule,
                            scrubTime: $scrubTime,
                            anchor: $anchor,
                            onPicked: { picked in store?.jump(to: scrubTime, anchor: picked) },
                            topBackdrop: AnyView(SkyBackdrop(sky: sky)),
                            alertOffer: experimental ? nil : currentAlertOffer(
                                maxIsFlood: timeline?.currentEvents.first {
                                    $0.kind.isMaximum && abs($0.time.timeIntervalSince(scrubTime)) < 1
                                }.map { $0.kind == .maxFlood },
                                onEclipseContact: isOnEclipseContact(scrubTime, timeline?.eclipses ?? [])),
                            printable: experimental ? nil : printable,
                            offersCalendar: !experimental,
                            allowsSharing: !experimental,
                            above: { modelPicker },
                            card: { tl in
                                CurrentScrubCard(lead: lead(tl, ink: sky.ink), data: tl,
                                                 speedUnit: speedUnit, now: live,
                                                 floodDeg: record.floodDirection, ebbDeg: record.ebbDirection,
                                                 sky: sky,
                                                 scrubTime: $scrubTime, onReturn: returnToNow,
                                                 onResumeScrubbedAway: { live = appNow() },
                                                 scale: store?.scale,
                                                 scrollGate: store?.gate,
                                                 onViewportWidth: { viewportPts = $0 })
                            },
                            links: { tl, jump in
                                VStack(spacing: 12) {
                                    if let gate = provisionalGate {
                                        ChsDownloadNotice(stationID: gate.id, tz: tz, gate: gate)
                                    } else if let gate = record.chsGate, let bound = service.slackBound(gate) {
                                        Text(gate.boundHeadline(minutes: bound))
                                            .font(.caption).foregroundStyle(SN.foam.opacity(0.7))
                                            .multilineTextAlignment(.center)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityIdentifier("chs-bound-notice")
                                    }
                                    SummaryTiles(primary: lead(tl).nextMax,
                                                 primaryDetail: maxDetail(tl, jump: jump),
                                                 primarySymbol: maxSymbol(tl),
                                                 primaryValueColor: (provisionalGate != nil || record.chsGate?.isBounded == true) ? SN.amber : .white,
                                                 moon: sky.illumination,
                                                 at: scrubTime, sunDays: tl.days,
                                                 moonAngle: sky.moonLightAngle,
                                                 eclipse: tl.eclipses.first { $0.underway(at: scrubTime) },
                                                 solarEclipse: tl.solarEclipses.first { $0.underway(at: scrubTime) },
                                                 solarObscuration: sky.obscuration,
                                                 onJump: jump,
                                                 latitude: record.latitude, longitude: record.longitude)
                                        #if STILLWELL_COMPARISON
                                        // Changing the fit invalidates the previous peak sheet.
                                        .id(record.id)
                                        #endif
                                    StationLinksRow(stationId: station.itemId) {
                                        if let port = pairedTide {
                                            TideAtPortLink(port: port)
                                        } else if let nearby = nearbyTide {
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
                if store == nil {
                    // A shared link that landed first has placed the anchor and
                    // the scrub (ScrubDetailScaffold.jump): open on its moment,
                    // or the first build covers now and the strip clamps it away.
                    let linked = anchor != .distantPast
                    if !linked { anchor = todayLocal(tz) }
                    resetStore(focus: linked ? scrubTime : FoldHandoff.pending(station.itemId))
                }
                RecentsStore.shared.record(station.itemId)
                if record.isChs { chsModel = ChsModelStore.usableCurrent(record.id) }
                if pairedTide == nil, nearbyTide == nil,
                   let n = StationItem.nearest(.tide, toLat: record.latitude, lon: record.longitude),
                   n.km <= nearbyStationRadiusKm {
                    nearbyTide = n
                }
            }
            #if STILLWELL_COMPARISON
            .environment(\.showComparisonAfterDatePick, comparisonAvailable)
            .onChange(of: LinkedInstant.shared.request) { _, request in
                if request?.station == station.itemId { selection = nil }
            }
            // Keep the source visible while the schedule is scrolled away from the picker.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let experiment, !pickerVisible {
                    Text(verbatim: "Stillwell \(experiment.constituents.count) · " + ComparisonPeriod.warning)
                        .font(.caption.bold())
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.black)
                        .accessibilityIdentifier("stillwell-pinned-warning")
                }
            }
            #endif
            .onChange(of: scrubTime) { _, t in store?.focus(t, viewportPts: viewportPts) }
            .onChange(of: live) { _, now in store?.setNow(now) }
            // The schedule follows a scrub that has settled outside its window —
            // the strip is endless now. A cancelled sleep is a scrub still in
            // motion, same rest rule as the chrome row's.
            .task(id: scrubTime) {
                guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                // `Timeline.window`, not `scheduleRange`: the look-back is this anchor's own ink.
                if let tl = timeline,
                   let next = Timeline.reanchor(settledAt: scrubTime, anchor: tl.anchor, tz: tz) {
                    anchor = next
                    store?.setAnchor(anchor)
                }
            }
            // The refinement lands under an open page: same station, new model. The
            // curve, the schedule and the amber marking all have to follow it —
            // a fresh store, parked where the scrub already is.
            .onChange(of: record) { _, r in
                #if STILLWELL_COMPARISON
                comparisonSchedule = ComparisonSchedule()
                if experimental { comparisonStandings = CurrentStandingStore() }
                #endif
                resetStore(focus: scrubTime)
                if r.isChs { chsModel = ChsModelStore.usableCurrent(r.id) }
            }
            .onChange(of: slackWindowSpeed) { _, _ in resetStore(focus: scrubTime) }
            // After the strip, never before it: the scan only feeds a tile
            // caption and the sheet behind it, and the curve is what the
            // reader is waiting for.
            .task(id: record) {
                #if STILLWELL_COMPARISON
                // A month of measurements cannot establish seasonal patterns.
                if experimental {
                    await comparisonStandings.load(record: record, around: live)
                    return
                }
                #endif
                await standings.load(record: record, around: live)
                // The year costs about a second and only the sheet shows it.
                guard !Task.isCancelled else { return }
                await standings.loadYear(record: record, around: live)
            }
    }

    // MARK: - Colour

    /// Kept as the tests' named binding (ColourAndFormTests); the palette
    /// itself lives in `StationGlyph.colour(for:)`. Slack is the app's "go"
    /// colour — the moment the app is named for, the same on every surface.
    static func phaseColor(_ phase: CurrentPhase) -> Color {
        StationGlyph.colour(for: phase == .flood ? .flood : phase == .ebb ? .ebb : .slack)
    }

    private var footer: some View {
        DetailFooter(stationID: station.itemId, scrubTime: scrubTime, tz: tz, allowsReporting: !experimental) {
            #if STILLWELL_COMPARISON
            if experimental {
                Text("Stillwell · NOAA CO-OPS · 2017 · " + ComparisonPeriod.warning + "\n" + ComparisonPeriod.axis)
                    .font(.caption).foregroundStyle(.yellow)
            } else {
                standardProvenance
            }
            #else
            standardProvenance
            #endif
        }
    }

    @ViewBuilder private var standardProvenance: some View {
        if record.isChs {
            // Same register as the CHS tide footer (TideDetailView).
            Text("Downloaded from CHS (IWLS), then fitted and computed on this device. These are not CHS-published predictions. Flood direction \(Int(record.floodDirection.rounded()))°T.")
                .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                .multilineTextAlignment(.center)
        } else if let ref = record.referenceRecord {
            // A different accuracy class: NOAA's table offsets against the
            // reference's events, with a drawn curve between them.
            Text("\(subordinateCurrentFooter(stationName: record.name, referenceName: ref.name)). Flood direction \(Int(record.floodDirection.rounded()))°T.")
                .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                .multilineTextAlignment(.center)
        } else {
            Text("NOAA harmonic current prediction. Flood direction \(Int(record.floodDirection.rounded()))°T. Speeds use \(footerSpeedUnit(speedUnit)).")
                .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
        }
    }

    /// The nod to the nerds (#170): the axis, the net flow the fit found under
    /// the tide, and — for a subordinate — NOAA's table itself. Collapsed, so
    /// none of it costs the reader who only wants the next slack anything.
    private var stationDetails: some View {
        StationDetails {
            StationDetailRow("Station", station.id)
            #if STILLWELL_COMPARISON
            if experimental {
                StationDetailRow(String(localized: "Bin 33"), ComparisonPeriod.depth)
            }
            #endif
            StationDetailRow("Position", formatCoord(lat: record.latitude, lon: record.longitude))
            StationDetailRow("Time zone", record.timezone)
            // Localized here, unlike the rows around them: the other
            // platforms read these labels from the catalog (#977).
            StationDetailRow(String(localized: "Flood direction", comment: "Station details row label on a current's detail. The value beside it is the direction the flood current flows toward, in degrees true."), "\(Int(record.floodDirection.rounded()))°T")
            StationDetailRow(String(localized: "Ebb direction", comment: "Station details row label on a current's detail. The value beside it is the direction the ebb current flows toward, in degrees true."), "\(Int(record.ebbDirection.rounded()))°T")
            // Z0 belongs to a harmonic fit. A subordinate has no fit of its
            // own — its record carries no meaningful mean flow to report.
            if !record.isSubordinate {
                StationDetailRow("Mean flow", record.detailsMeanFlow(unit: speedUnit))
                StationDetailNote("Mean flow is the net drift remaining after the tide averages out.")
            }
            if let ref = record.referenceRecord {
                StationDetailRow("Reference", "\(ref.name), \(Int(distanceKm(record.latitude, record.longitude, ref.latitude, ref.longitude).rounded())) km away")
            }
            #if STILLWELL_COMPARISON
            if experimental {
                StationDetailRow(String(localized: "Predictions"), "Stillwell \(record.constituents.count)")
            } else {
                StationDetailRow("Prediction", record.detailsPrediction)
            }
            #else
            StationDetailRow("Prediction", record.detailsPrediction)
            #endif
            if let offsets = record.detailsOffsets {
                StationDetailRow("Time offsets", offsets.times)
                StationDetailRow("Speed ratios", offsets.ratios)
            }
            if let model = chsModel {
                // The model's own window, not the gate's target: a provisional
                // fit is 60 days of a gate whose final window is 210.
                StationDetailRow("Fit window", "\(Int(model.fitDays ?? record.chsGate?.fitDays ?? 0)) days of CHS observations")
                HStack(alignment: .firstTextBaseline) {
                    Text("Data downloaded")
                    Spacer()
                    Text(model.fittedAt, style: .relative)
                }
                .font(.caption)
            }
        }
    }

    // MARK: - Data

    /// The engine-exact sample at `t`: signed speed, full speed and set — same call as the old committed readout.
    private func exactPoint(at t: Date) -> CurrentPoint {
        record.engineStation.speeds(from: t, to: t.addingTimeInterval(1), step: 1).first ?? CurrentPoint(time: t, speed: 0)
    }

    private func returnToNow() {
        live = appNow()
        // The anchor too: return-to-now from a September window has to bring
        // the whole schedule week back. The scrubber rides home animated
        // within `Timeline.snapJumpHours` and lands unanimated past it.
        anchor = todayLocal(tz)
        store?.jump(to: live, anchor: anchor)
        scrubTime = live
    }

    /// One place the store is created from, so the record and the slack
    /// threshold can never be applied by two different code paths. `focus`
    /// The Next max tile's sheet, where there is a fortnight to rank against.
    /// An online gate never has one, so its tile stays inert as before.
    private func maxDetail(_ tl: TimelineData, jump: @escaping (Date) -> Void) -> (() -> AnyView)? {
        let l = lead(tl)
        guard let standing = l.standing, let e = l.nextMaxEvent, let value = l.nextMax?.value
        else { return nil }
        let place = record.name, months = activeStandings.months(e.kind), tz = tz, now = live
        let speedUnit = speedUnit
        // Slack itself, which the sentence names and which survives the window being off.
        let slackRuns = tl.slackCores
        #if STILLWELL_COMPARISON
        let selectedFit = experiment
        #endif
        let direction = e.kind == .maxFlood
            ? String(localized: "Flood", comment: "Current direction, used in a sentence.")
            : String(localized: "Ebb", comment: "Current direction, used in a sentence.")
        return {
            // Inside the closure: the Almanac searches run only while the
            // sheet is shown, not on the timeline's ticks while it is closed.
            let phases = SwingFigure.moonPhases(in: standing.window)
            let seasons = YearFigure.seasonsAround(TideStanding.yearWindow(around: now, tz: tz), tz: tz)
            var sheet = MaxDetailSheet(value: value, direction: direction, place: place,
                                   standing: standing, phases: phases, months: months, seasons: seasons,
                                   slackRuns: slackRuns, maximumAt: e.time,
                                   speedUnit: speedUnit, tz: tz, now: now, onJump: jump)
            #if STILLWELL_COMPARISON
            if let selectedFit {
                let speed = ComparisonReading(selectedFit, at: e.time).map {
                    formatSpeed($0.knots, unit: speedUnit) + " " + speedUnitLabel(speedUnit)
                }
                sheet.comparison = (selectedFit.constituents.count, speed)
            }
            #endif
            return AnyView(sheet)
        }
    }

    /// A span glyph on a marked tile, the same sense the Range tile uses: the
    /// mark is about size, not about which way the water is going.
    private func maxSymbol(_ tl: TimelineData) -> String? {
        lead(tl).standing?.marks == true ? "arrow.up.and.down" : nil
    }

    private var printable: PrintableConfig {
        let speedUnit = speedUnit, flood = record.floodDirection, ebb = record.ebbDirection
        return PrintableConfig(
            source: .computed(.current(record, threshold: normalizedSlackThresholdKn(slackWindowSpeed))),
            kind: .current(floodDeg: flood, ebbDeg: ebb),
            facts: PrintFacts(name: record.name, region: record.region,
                              units: printableUnitName(speedUnitLabel(speedUnit)), datum: nil,
                              source: printSourceLabel(id: record.id),
                              link: shareURL(forStationID: station.itemId, at: nil, tz: tz)),
            entries: { scheduleEntries($0, floodDeg: flood, ebbDeg: ebb, speedUnit: speedUnit) })
    }

    /// nil opens around now (the intro); a focus keeps a parked scrub parked.
    private func resetStore(focus: Date?) {
        let s = TimelineWindowStore(source: currentDetailSource(record, experimental: experimental, windowSpeed: slackWindowSpeed))
        s.start(anchor: anchor, now: live, focus: focus)
        store = s
    }
}

#Preview {
    NavigationStack {
        CurrentDetailView(record: CurrentStationRecord.all.first { $0.name == "Deception Pass (Narrows)" }!)
    }
}

/// The footer's speed unit: knots written out in the reader's language (#981),
/// km/h and m/s as their symbols. Its own key, not `spokenUnit`'s: the spoken
/// word follows a number, and some languages inflect it there (Finnish
/// "2 solmua", where the footer needs "solmu").
func footerSpeedUnit(_ unit: String) -> String {
    guard unit == "kn" else { return speedUnitLabel(unit) }
    return String(localized: "current.footer.unit.kn", defaultValue: "knots",
                  comment: "Write out the nautical speed unit as a standalone name. It follows the speed label in the NOAA footer and appears between the time and bearing unit in the comparison sheet.")
}
