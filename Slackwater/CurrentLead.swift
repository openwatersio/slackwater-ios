// Slackwater — GPL v3. The current track's lead and commentary, one anatomy
// for every station with real velocities, harmonic or CHS-published: the
// speed as the hero, the set arrow and phase word above it, the time below,
// and the next significant stop the commentary pill walks to.
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import SwiftUI
import SlackwaterKit

struct CurrentLead: View {
    let timeline: TimelineData
    let scrubTime: Date
    let now: Date
    /// The water under the centerline: engine-exact for a predicted
    /// station, the fetched series for a gate.
    let point: CurrentPoint
    /// The published bearings, for a one-axis point that carries no set of its own.
    let floodDeg: Double?
    let ebbDeg: Double?
    let speedUnit: String
    let tz: TimeZone
    var ink: Color = .white
    /// A fast answer marks every number with a tilde and paints them amber.
    var provisional = false
    var bounded = false
    #if STILLWELL_COMPARISON
    var stillwellComparison = false
    var showStationZone = false
    var drawer: StillwellDemo?
    #endif
    /// Where the next maximum stands among its own direction's maxima over the
    /// fortnight. Nil on an online gate, which has no fortnight to rank against.
    var standing: PeakStanding? = nil
    /// Sunrise and sunset compete for the commentary only while their marks are drawn.
    var showsSun = true
    @AppStorage(setFormatKey, store: AppGroup.defaults) private var setFormat = "compass"

    private var isSlack: Bool { timeline.isSlack(at: scrubTime) }
    private var phase: CurrentPhase { currentPhase(signed: point.speed, inWindow: isSlack) }
    private var tilde: String { (provisional || bounded) ? "~" : "" }
    private var readingColor: Color { (provisional || bounded) ? SN.amber : ink }

    /// The stops the commentary walks: a slack window's opening, the slack
    /// inside it, the window's closing, each maximum or minimum, and the sun's
    /// next rise or set when it beats all of them. The slack is its core's
    /// opening, or one stop at a core dot's centre or at a slack no core holds.
    /// A window too short to draw has no stops; the slack inside it does.
    var nextSignificant: CommentaryStop? {
        var slacks: [Date] = []
        for core in timeline.coreRuns {
            slacks.append(core.isDot ? core.centre : core.start)
        }
        slacks += timeline.bareSlackTimes
        var stops: [(time: Date, text: String)] = slacks.map { ($0, "Slack") }
        let seriesEnd = timeline.currentPoints.last?.time ?? .distantPast
        for run in timeline.windowRuns where !run.isDot {
            // A window and its core opening together are one stop, the slack.
            if !slacks.contains(run.start) {
                stops.append((run.start, "Slack window"))
            }
            // A run that reaches the series' end never closes.
            if run.end < seriesEnd && !timeline.isSlack(at: run.end) {
                stops.append((run.end, "Slack window closes"))
            }
        }
        for e in timeline.currentEvents where e.kind != .slack {
            let label: String
            switch e.kind {
            case .maxFlood: label = "Max flood"
            case .maxEbb: label = "Max ebb"
            case .minFlood: label = "Minimum flood"
            case .minEbb: label = "Minimum ebb"
            case .slack: continue
            }
            stops.append((e.time, label))
        }
        let drawn = timeline.drawnSpan
        // The tilde belongs to the water's numbers, not to the sun's clock,
        // so it goes on here rather than in `commentary`.
        let water = stops.filter { commentaryCanName($0.time, after: scrubTime, drawn: drawn) }
            .min { $0.time < $1.time }
            .map { commentaryEventStop($0.text, at: $0.time, prefix: tilde) }
        return nextCommentaryStop(water, sun: showsSun ? timeline.days : [], after: scrubTime, drawn: drawn)
    }

    var commentary: CommentaryContent? {
        nextSignificant.map { commentaryContent($0, from: scrubTime) }
    }

    /// The summary tile's number: the maximum the water is heading for. A
    /// current's swing is the peak ahead, not a peak-to-peak span — the
    /// reader is deciding whether to go now, and the number that answers that
    /// is how hard it will be running when they get there.
    var nextMax: (label: String, value: String, caption: String)? {
        guard let e = nextMaxEvent else { return nil }
        var label = String(localized: "Next max", comment: "Current summary label for the next maximum speed.")
        #if STILLWELL_COMPARISON
        if stillwellComparison { label = String(localized: "Next axis peak") }
        #endif
        return (label,
                "\(tilde)\(formatSpeed(abs(e.speed), unit: speedUnit))\u{00a0}\(speedUnitLabel(speedUnit))",
                maxCaption(standing: standing, kind: e.kind, time: chartTime(e.time, tz)))
    }

    /// The maximum the tile is describing, and where it stands among its own
    /// direction's. Nil until the scan lands, and on an online gate for good:
    /// its detail holds about nine and a half days and a fortnight either side
    /// needs thirty.
    var nextMaxEvent: CurrentEvent? {
        timeline.currentEvents
            .filter { $0.kind.isMaximum && $0.time > scrubTime }
            .min { $0.time < $1.time }
    }

    private var atTurn: CurrentEvent? {
        timeline.currentEvents.first { $0.kind != .slack && abs($0.time.timeIntervalSince(scrubTime)) < 1 }
    }

    private var state: String {
        if isSlack { return String(localized: "Slack", comment: "Current phase: water is near zero speed.") }
        if let turn = atTurn { return turn.turnLabel }
        return phase.word
    }

    /// What the lead shows and says, apart from its clock and tilde.
    var reading: CurrentLeadReading {
        #if STILLWELL_COMPARISON
        if stillwellComparison && !isSlack && point.magnitude > 0 && !ComparisonReading.showsSet(at: point.magnitude) {
            let warning = String(localized: "Direction uncertain")
            let value = formatSpeed(point.magnitude, unit: speedUnit)
            return CurrentLeadReading(state: warning, value: value, setDegrees: nil, set: nil,
                                      tint: point.speed >= 0 ? .flood : .ebb,
                                      spoken: spokenReading(warning, value, unit: speedUnitLabel(speedUnit)),
                                      rotaryDirectionUnknown: true)
        }
        #endif
        return currentLeadReading(state, isSlack: isSlack, point: point, floodDeg: floodDeg, ebbDeg: ebbDeg,
                                  speedUnit: speedUnit, setFormat: setFormat)
    }

    // The strip draws a single fixed arrow for every event on a given axis.
    // A rotary comparison needs the instantaneous set shown in its schedule.
    func stripBearing(_ degrees: Double) -> Double? {
        #if STILLWELL_COMPARISON
        if stillwellComparison { return nil }
        #endif
        return degrees
    }

    /// The lead in words, for the strip's spoken value.
    var spoken: String {
        #if STILLWELL_COMPARISON
        if stillwellComparison {
            return "NOAA. \(reading.spoken). Stillwell. \(ComparisonPeriod.warning). \(ComparisonPeriod.depth)."
        }
        #endif
        return reading.spoken
    }

    private var leadTime: String {
        #if STILLWELL_COMPARISON
        if showStationZone { return ComparisonReference.clock(scrubTime, zone: tz) }
        #endif
        return leadWhen(scrubTime, tz)
    }

    var body: some View {
        let reading = reading
        let tint = (provisional || bounded) ? SN.amber : reading.rotaryDirectionUnknown ? SN.foam : CurrentDetailView.phaseColor(reading.tint)
        let card = LeadCard(value: "\(tilde)\(reading.value)",
                 unit: speedUnitLabel(speedUnit),
                 time: leadTime,
                 valueColor: readingColor,
                 timeColor: ink) {
            if !reading.state.isEmpty { leadState(reading.state, ink: ink) }
            // The set is the hero (#59), arrow and point together after the
            // word. With no set to claim, the slack glyph goes both ways.
            HStack(spacing: 4) {
                if let setDegrees = reading.setDegrees {
                    LeadGlyph(systemName: reading.glyph, degrees: setDegrees)
                    // Unpinned, the eyebrow truncated "282°" to "28…" on iPhone 17.
                    Text(formatSet(setDegrees, format: setFormat)).fixedSize()
                } else {
                    LeadGlyph(systemName: reading.glyph)
                }
            }
            .foregroundStyle(tint)
        }
        #if STILLWELL_COMPARISON
        if let drawer {
            VStack(spacing: 1) {
                HStack(spacing: 6) { card.eyebrow() }
                    .font(.footnote.weight(.semibold))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .reservesPlanetSpace()
                drawer
                Text(leadTime).font(.caption.monospacedDigit())
                    .foregroundStyle(ink)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .reservesPlanetSpace()
            }
            .tourAnchor(.read)
            .id(TourStep.read)
        } else {
            card
        }
        #else
        card
        #endif
    }
}

/// What the measured-current lead shows and says at an instant, apart from its clock: plain values, so a unit test can read what the lead renders (scrubber §9.2).
struct CurrentLeadReading: Equatable {
    let state: String
    /// The speed as printed, unsigned and without a provisional `~`.
    let value: String
    /// The set in degrees true, or nil when the lead claims no set.
    let setDegrees: Double?
    /// The set as printed and spoken, in the chosen format.
    let set: String?
    /// The eyebrow's colour role: the flood or ebb colour, or the go colour for `.slack`.
    let tint: CurrentPhase
    /// The lead in words: the state, the speed with its unit written out, then the set where one is shown.
    let spoken: String

    var rotaryDirectionUnknown = false
    var glyph: String {
        if rotaryDirectionUnknown { return "arrow.triangle.2.circlepath" }
        return setDegrees == nil ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.up"
    }
}

/// The value is the water's full speed and the set its direction. A one-axis point takes the published flood or ebb bearing for its sign through the kit, and a zero vector has no set. At `Slack` the lead points only at water still crossing the major axis fast enough to print above zero, in the go colour (`currentSet`); a one-axis station never crosses, so its slack keeps the slack glyph.
func currentLeadReading(_ state: String, isSlack: Bool, point: CurrentPoint, floodDeg: Double?, ebbDeg: Double?, speedUnit: String, setFormat: String) -> CurrentLeadReading {
    let value = formatSpeed(point.magnitude, unit: speedUnit)
    let direction = [point].vector(at: point.time, flood: floodDeg, ebb: ebbDeg)?.direction
    let setDegrees = currentSet(direction: direction, isSlack: isSlack, speed: point.speed,
                                magnitude: point.magnitude, speedUnit: speedUnit)
    let set = setDegrees.map { formatSet($0, format: setFormat) }
    let rotaryUnknown = !isSlack && direction == nil && point.magnitude > 0 &&
        (point.magnitudeIsKnown || rotaryDirectionIsUnknown(speed: point.speed, magnitude: point.magnitude, direction: direction))
    let words = rotaryUnknown ? spokenReading("", value, unit: speedUnitLabel(speedUnit)).trimmingCharacters(in: .whitespacesAndNewlines) : spokenReading(state, value, unit: speedUnitLabel(speedUnit))
    return CurrentLeadReading(state: rotaryUnknown ? "" : state, value: value, setDegrees: setDegrees, set: set,
                              tint: isSlack || (setDegrees == nil && !rotaryUnknown) ? .slack : point.speed >= 0 ? .flood : .ebb,
                              spoken: set.map { "\(words) \($0)" } ?? words, rotaryDirectionUnknown: rotaryUnknown)
}

/// The scrub card both current details draw: the strip, the lead overlaid on
/// it, and the commentary walking to the next significant stop. One view, so
/// a harmonic station and an online gate can never drift a redesign apart the
/// way they did in #55.
struct CurrentScrubCard: View {
    let lead: CurrentLead
    let data: TimelineData
    let speedUnit: String
    let now: Date
    let floodDeg: Double
    let ebbDeg: Double
    let sky: SkyState
    @Binding var scrubTime: Date
    let onReturn: () -> Void
    let onResumeScrubbedAway: () -> Void
    /// Infinite-strip plumbing, nil on a fixed window (the online gate):
    /// governed y-scale, the store's scroll gate, viewport report.
    var scale: TimelineScale? = nil
    var scrollGate: ScrollGate? = nil
    var onViewportWidth: ((CGFloat) -> Void)? = nil
    @AppStorage(AppGroup.skyBodiesKey, store: AppGroup.defaults) private var showsSkyBodies = true

    private var shownLead: CurrentLead {
        var shown = lead
        shown.showsSun = showsSkyBodies
        return shown
    }

    #if STILLWELL_COMPARISON
    @State private var drawerHeight: CGFloat = 0
    #endif

    var body: some View {
        let lead = shownLead
        #if STILLWELL_COMPARISON
        // A wrapped comparison must clear the strip's glass controls.
        let pad = lead.drawer == nil ? TimelineGeo.scaledPadTop : max(TimelineGeo.scaledPadTop, drawerHeight + 44)
        #else
        let pad = TimelineGeo.scaledPadTop
        #endif
        // Asked once and captured: `nextSignificant` walks every window and
        // event, and the pill's label and its tap target must name the same
        // stop anyway.
        let next = lead.nextSignificant
        TimelineScrubStrip(data: data, geo: TimelineGeo(data: data, scale: scale, padTop: pad),
                           speedUnit: speedUnit, now: now,
                           chromeInk: sky.ink,
                           floodDeg: lead.stripBearing(floodDeg), ebbDeg: lead.stripBearing(ebbDeg),
                           scrubTime: $scrubTime, onReturn: onReturn,
                           onResumeScrubbedAway: onResumeScrubbedAway,
                           spokenLead: lead.spoken,
                           commentary: lead.commentary,
                           onCommentary: { if let next { scrubTime = next.time } },
                           scrollGate: scrollGate,
                           onViewportWidth: onViewportWidth)
            .overlay(alignment: .top) {
                #if STILLWELL_COMPARISON
                if lead.drawer != nil {
                    lead.fixedSize(horizontal: false, vertical: true)
                        .preference(key: DrawerExtraHeight.self, value: pad - TimelineGeo.scaledPadTop)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { drawerHeight = $0 }
                } else {
                    lead
                }
                #else
                lead
                #endif
            }
    }
}
