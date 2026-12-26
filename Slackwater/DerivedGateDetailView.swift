// Slackwater — GPL v3. Derived-gate detail (Malibu Rapids): the gate's
// schematic current strip with phase readout and slack times, one-tap link to
// the reference port's tide. A derived gate has honest slack times and phase,
// but no speed prediction.
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import SwiftUI
import SlackwaterKit

struct DerivedGateDetailView: View {
    let record: DerivedGateRecord

    @State private var live = appNow()
    @AppStorage(AppGroup.skyBodiesKey, store: AppGroup.defaults) private var showsSkyBodies = true
    @State private var scrubTime = Timeline.introStart(for: appNow())
    /// Chunk cache + merged window (TimelineChunks.swift). The schematic ±1
    /// shape needs no governed scale — its fit never moves.
    @State private var store: TimelineWindowStore?
    /// The local midnight the schedule week hangs from. `returnToNow`, the
    /// picker, and the settle-follow below move it.
    @State private var anchor = Date.distantPast
    @State private var viewportPts: CGFloat = 0
    /// The strip window's slacks with their HW/LW origin (the phase call needs
    /// the flags; timeline.currentEvents carries only times).
    @State private var slacks: [DerivedSlackEvent] = []

    private var timeline: TimelineData? { store?.timeline }

    private var gate: ChsGateInfo { record.gate }
    private var port: TideStationRecord { record.port }
    private var tz: TimeZone { gate.tz }
    private var phase: DerivedPhase { record.engineGate.phase(at: scrubTime, slacks: slacks) }
    /// The stop the pill names and its tap walks to: the next slack, or the
    /// sun's next rise or set when that comes first.
    private var nextStop: CommentaryStop? {
        let drawn = timeline?.drawnSpan
        return nextCommentaryStop(firstCommentaryStop(slacks, at: \.time, after: scrubTime, drawn: drawn)
                                    .map { commentaryEventStop("Slack", at: $0.time) },
                                  sun: showsSkyBodies ? timeline?.days ?? [] : [],
                                  after: scrubTime, drawn: drawn)
    }

    var body: some View {
        let sky = SkyState(time: scrubTime, latitude: gate.latitude, longitude: gate.longitude,
                           days: timeline?.days ?? [],
                           eclipses: timeline?.eclipses ?? [])
        ScrubDetailScaffold(name: gate.name, region: gate.region,
                            favoriteId: gate.id, tz: tz,
                            timeline: timeline, entries: scheduleEntries,
                            scrubTime: $scrubTime,
                            anchor: $anchor,
                            onPicked: { picked in
                                store?.jump(to: scrubTime, anchor: picked)
                                refreshSlacks()
                            },
                            topBackdrop: AnyView(SkyBackdrop(sky: sky)),
                            alertOffer: derivedAlertOffer(
                                onEclipseContact: isOnEclipseContact(scrubTime, timeline?.eclipses ?? [])),
                            printable: PrintableConfig(
                                source: .computed(.gate(record)), kind: .derivedGate,
                                facts: PrintFacts(name: gate.name, region: gate.region, units: "", datum: nil,
                                                  source: printDerivedSourceLabel(portName: port.name),
                                                  link: shareURL(forStationID: gate.id, at: nil, tz: tz)),
                                entries: scheduleEntries),
                            above: { EmptyView() },
                            card: { tl in
                                let next = nextStop
                                TimelineScrubStrip(data: tl, geo: TimelineGeo(data: tl),
                                                   now: live, chromeInk: sky.ink,
                                                   scrubTime: $scrubTime,
                                                   onReturn: returnToNow,
                                                   onResumeScrubbedAway: { live = appNow() },
                                                   spokenLead: phase.word,
                                                   commentary: next.map {
                                                       commentaryContent($0, from: scrubTime)
                                                   },
                                                   onCommentary: { if let next { scrubTime = next.time } },
                                                   scrollGate: store?.gate,
                                                   onViewportWidth: { viewportPts = $0 })
                                    .overlay(alignment: .top) { lead(ink: sky.ink) }
                            },
                            links: { tl, jump in
                                VStack(alignment: .leading, spacing: 12) {
                                    SummaryTiles(primary: (String(localized: "Shape only", comment: "Derived-current summary label."),
                                                           String(localized: "No speed", comment: "Derived-current summary value."),
                                                           String(localized: "\(port.name) tides", comment: "Derived-current summary caption. The value is a reference tide-station name.")),
                                                 moon: sky.illumination, at: scrubTime, sunDays: tl.days,
                                                 moonAngle: sky.moonLightAngle,
                                                 eclipse: tl.eclipses.first { $0.underway(at: scrubTime) },
                                                 solarEclipse: tl.solarEclipses.first { $0.underway(at: scrubTime) },
                                                 solarObscuration: sky.obscuration,
                                                 onJump: jump,
                                                 latitude: gate.latitude, longitude: gate.longitude)
                                    if let note = gate.magnitudeNote {
                                        Text(note).font(.caption).foregroundStyle(SN.foam.opacity(0.7))
                                    }
                                    StationLinksRow(stationId: gate.id) { TideAtPortLink(port: port) }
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
                    let s = TimelineWindowStore(source: .gate(record))
                    s.start(anchor: anchor, now: live, focus: linked ? scrubTime : FoldHandoff.pending(gate.id))
                    store = s
                    refreshSlacks()
                }
                RecentsStore.shared.record(gate.id)
            }
            // The reference port was fitted again under an open page.
            .onChange(of: record) { _, r in
                guard store != nil else { return }
                let s = TimelineWindowStore(source: .gate(r))
                s.start(anchor: anchor, now: live, focus: scrubTime)
                store = s
                refreshSlacks()
            }
            .onChange(of: scrubTime) { _, t in store?.focus(t, viewportPts: viewportPts) }
            .onChange(of: live) { _, now in store?.setNow(now) }
            // Chunks landing widen the strip; the phase readout's slacks must
            // cover whatever it now spans.
            .onChange(of: timeline.map { $0.start...$0.end }) { _, _ in refreshSlacks() }
            // The schedule follows a scrub that has settled outside its window.
            .task(id: scrubTime) {
                guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                // `Timeline.window`, not `scheduleRange`: the look-back is this anchor's own ink.
                if let tl = timeline,
                   let next = Timeline.reanchor(settledAt: scrubTime, anchor: tl.anchor, tz: tz) {
                    anchor = next
                    store?.setAnchor(anchor)
                }
            }
    }

    // MARK: - The lead reading, fixed over the centerline

    /// Kept as the tests' named binding (ColourAndFormTests); the palette
    /// itself lives in `StationGlyph.colour(for:)`.
    static func phaseColor(_ phase: DerivedPhase) -> Color {
        StationGlyph.colour(for: ChsGateCardView.glyphTone(phase))
    }

    /// The same lead anatomy the other three details wear, minus its big
    /// line: no speed exists for this pass (spec §3), so the eyebrow's phase
    /// word sits straight above the time rather than over an invented number.
    ///
    /// A plain forward/back arrow, not a `CompassArrow`: a derived gate has no
    /// set bearing to point at — only which way through the pass the water is
    /// going. The word is the same one the measured leads use, so the four
    /// details read alike.
    private func lead(ink: Color) -> some View {
        let word = phase.word
        return LeadCard(time: leadWhen(scrubTime, tz), timeColor: ink) {
            leadState(word, ink: ink)
            LeadGlyph(systemName: glyph)
                .foregroundStyle(Self.phaseColor(phase))
        }
    }

    private var glyph: String {
        switch phase {
        case .flood: "arrow.forward"
        case .ebb: "arrow.backward"
        case .slack: "arrow.right.and.line.vertical.and.arrow.left"
        }
    }

    // MARK: - Rolling multi-day schedule (slack rows, sun in the day header)

    private func scheduleEntries(_ tl: TimelineData) -> [ScheduleEntry] {
        // Slack rows carry no value — "—", like the web's derived rows.
        tl.currentEvents
            .filter { tl.scheduleRange.contains($0.time) }
            .map { ScheduleEntry(time: $0.time, pill: .slack) }
            .sorted { $0.time < $1.time }
    }

    // The provenance footer (web App.tsx derived footer, in the app's CHS
    // register): derived on this device, no CHS current prediction exists.
    private var footer: some View {
        DetailFooter(stationID: gate.id, scrubTime: scrubTime, tz: tz) {
            Text("Slackwater estimates \(gate.name) slack times from high and low water at \(port.name), using a cruising rule of thumb. CHS does not publish current predictions for this pass.")
                .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                .multilineTextAlignment(.center)
        }
    }

    /// The nod to the nerds (#170). The lags are the whole model here — the
    /// two numbers every slack on this page is made of — and they exist
    /// nowhere else in the app.
    private var stationDetails: some View {
        StationDetails {
            StationDetailRow("Gate", gate.id)
            StationDetailRow("Position", formatCoord(lat: gate.latitude, lon: gate.longitude))
            StationDetailRow("Time zone", gate.timezone)
            StationDetailRow("Reference", "\(port.name), \(Int(distanceKm(gate.latitude, gate.longitude, port.latitude, port.longitude).rounded())) km away")
            StationDetailRow("Slack lags", "\(Int(gate.hwLagMinutes.rounded())) min after \(port.name) high · \(Int(gate.lwLagMinutes.rounded())) min after low")
            StationDetailRow("Prediction", "Estimated slack times only. No speed prediction is available for this pass.")
            StationDetailNote("The curve between slack times is a guide, not a speed measurement. Only its zero crossings represent predicted times.")
        }
    }

    // MARK: - Data

    private func returnToNow() {
        live = appNow()
        // The anchor too: return-to-now from a September window has to bring
        // the whole schedule week back. The scrubber rides home animated
        // within `Timeline.snapJumpHours` and lands unanimated past it.
        anchor = todayLocal(tz)
        store?.jump(to: live, anchor: anchor)
        scrubTime = live
        refreshSlacks()
    }

    /// Slacks over the merged strip plus the event pad, so the phase/readout
    /// and the drawn dots can never disagree about a slack near an edge.
    private func refreshSlacks() {
        guard let tl = timeline else { slacks = []; return }
        let pad = TimelineData.eventPad
        slacks = record.engineGate.slacks(from: tl.start.addingTimeInterval(-pad),
                                          to: tl.end.addingTimeInterval(pad))
    }
}
