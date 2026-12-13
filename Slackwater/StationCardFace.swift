// Slackwater — GPL v3. The station card shell and its trailing reading
// block, shared by the list and the home-screen widget.
import SwiftUI
import SlackwaterKit

/// The one card shell. Every variant renders through it, so the chrome and
/// the ViewThatFits shed step have a single place to live and cannot drift.
///
/// `trailing` is the reading block (a big value, a phase pill, or nothing at
/// all for a pending card). `status` is the strip below it.
///
/// Two layouts, one shed step: the distance drops when the width can't hold
/// it (the list's grouping already answers "near me"). The name, region and
/// reading are load-bearing at every size and render unconditionally — the
/// region is the one field disambiguating same-named stations, so it must
/// never shed.
///
/// No kind mark. A wave or dome glyph is not a universal symbol: it teaches a
/// new reader nothing, and a returning reader scans the names. Nothing
/// announces kind, VoiceOver included — an `accessibilityLabel` naming a kind
/// the card shows no one would tell a VoiceOver user something the card tells
/// nobody else. Parity, not preservation.
struct StationCard<Trailing: View>: View {
    let name: String
    let region: String
    var km: Double? = nil
    /// What this card is waiting on. Automatic work occupies the otherwise
    /// empty reading slot; offline and failure states sit below the row. Kept
    /// as its own slot rather than a flag
    /// on `detail`: the two differ in opacity, width, and font treatment, and
    /// conflating them regresses both.
    var status: CardStatus? = nil
    var usableWhileDownloading = false
    @ScaledMetric(relativeTo: .caption) private var downloadStatusInset = 54
    var statusDetail: String? = nil
    var downloadProgress: Double? = nil
    var opacity: Double = 1
    /// The context curve (`StationCardGraph.window` wide) behind the content.
    var graph: StationCardGraph? = nil
    /// The list's rounded clip and shadow. The widget passes false: its own
    /// container clips, and a shadow inside a widget is a smear. Without
    /// chrome the card also fills its container, so the widget's family
    /// sets the height and the curve gets the room under the header.
    var chrome = true
    /// The list's card heights by default; the widget lets the card fill
    /// its family instead.
    var minHeight: CGFloat? = nil
    /// The location-arrow glyph before the region, in place of the words
    /// "Current Location" — the widget has no room to spell it out
    /// (MyLocationTile carries the same mark in the list).
    var locationMark = false
    var showsGauge = false
    @ViewBuilder var trailing: () -> Trailing

    /// The identity row — the only thing `extras` changes, and so the only
    /// thing `ViewThatFits` measures.
    @ViewBuilder
    func content(extras: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .allowsTightening(true)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if locationMark {
                        Image(systemName: "location.north.fill")
                            .font(.caption2)
                            .rotationEffect(.degrees(45))
                            .foregroundStyle(SN.foam)
                    }
                    // The widget has no room for a wrapped region line: caption2, one line.
                    Text(region)
                        .font(chrome ? .caption : .caption2)
                        .foregroundStyle(SN.foam)
                        .lineLimit(chrome ? nil : 1)
                        .fixedSize(horizontal: false, vertical: chrome)
                    if extras, let km {
                        Text(verbatim: "•")
                            .font(.caption)
                            // 0.7, not 0.5: under a pending card's 0.82 the
                            // separator has to keep 4.5:1 on the card fill.
                            .foregroundStyle(SN.foam.opacity(0.7))
                        Text(formatNm(km))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SN.foam)
                    }
                }
            }
            Spacer(minLength: 8)
            // Same rhythm as the identity column's name/region stack.
            VStack(alignment: .trailing, spacing: 2) {
                if let status, status.showsAutomaticStatus, !usableWhileDownloading {
                    CardStatusStrip(status: status, detail: statusDetail)
                } else {
                    trailing()
                }
            }
            #if PREMIUM_ENABLED
            if showsGauge {
                GaugeMarker()
            }
            #endif
        }
    }

    var body: some View {
        let statusInset = usableWhileDownloading && status != nil ? downloadStatusInset : 0
        let placeholder = status?.showsPlaceholder == true && !usableWhileDownloading
        VStack(alignment: .leading, spacing: 0) {
            // Which candidate wins is verified by screenshot, not by
            // unit test — ViewThatFits exposes no way to ask.
            ViewThatFits(in: .horizontal) {
                content(extras: true)
                content(extras: false)
            }
            // The dimming a pending card asks for is about its IDENTITY being
            // quieter than a station with numbers — not about its status. Left
            // on the whole card it also dims the strip, and amber at 0.82 over
            // the card measures ~4.1:1, under AA for caption text where the
            // full-strength 4.71:1 clears it (docs/testflight.md).
            .opacity(opacity)
            if let downloadProgress, !placeholder {
                StationDownloadWave(value: downloadProgress)
                    .frame(height: 20)
                    .padding(.top, 10)
            }
            // Offline and failure status sits OUTSIDE the ViewThatFits, and that
            // placement is load-bearing: `ViewThatFits` compares each
            // candidate's IDEAL width, and a `Text`'s ideal width is its
            // unwrapped single line — measured inside the candidates, a long
            // status line's ~470pt ideal dominates both, no candidate ever
            // "fits", and every card carrying one falls through to the
            // reduced layout regardless of width. The strip is identical in
            // both candidates, so it has no business being measured by the
            // picker — shorter copy does not change that, it only shrinks the
            // window in which the bug would be visible.
            if let status, status.showsIndicator, !status.showsAutomaticStatus || usableWhileDownloading {
                CardStatusStrip(status: status, detail: statusDetail)
                    .accessibilityLabel(usableWhileDownloading ? (statusDetail ?? status.label)
                                        : statusDetail.map { "\($0). \(status.accessibilityLabel)" } ?? status.accessibilityLabel)
                    .padding(.top, 10)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        // A curve or its loading placeholder is taller: an identity band up
        // top, then room for the curve and its extreme labels.
        .frame(maxWidth: .infinity, minHeight: minHeight ?? (graph == nil && !placeholder ? 96 : 168 + statusInset),
               maxHeight: chrome ? nil : .infinity, alignment: .topLeading)
        .background {
            ZStack {
                SN.cardFill
                // Top inset clears the two identity rows and the current
                // reading, so the curve owns the card's lower band. The
                // negative horizontal padding renders the canvas 3pt wider
                // than the card each side; the clipShape trims it, so the
                // curve exits through the edge on its own slope no matter
                // where any builder's last sample lands.
                if let graph {
                    graph.padding(.top, 54 + statusInset).padding(.horizontal, -3)
                        .accessibilitySortPriority(-1)
                } else if placeholder {
                    StationCardPlaceholder(progress: downloadProgress)
                        .padding(.top, 54).padding(.horizontal, -3)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: chrome ? 24 : 0, style: .continuous))
        .shadow(color: chrome ? SN.shadow.opacity(0.24) : .clear, radius: chrome ? 12 : 0, y: chrome ? 10 : 0)
    }
}

struct StationDownloadProgress: View {
    let value: Double

    var body: some View {
        ProgressView(value: value, total: 10)
            .progressViewStyle(.linear)
            .tint(SN.leaf)
            .accessibilityLabel(Text("Downloading"))
            .accessibilityValue(Text(""))
    }
}

private struct StationDownloadWave: View {
    let value: Double?

    var body: some View {
        GeometryReader { proxy in
            let wave = stationDownloadWave(width: proxy.size.width, height: proxy.size.height)
            wave.stroke(SN.foam.opacity(0.2), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            if let value {
                wave.trimmedPath(from: 0, to: min(1, max(0, value / 10)))
                    .stroke(SN.leaf, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .accessibilityRepresentation {
            if let value {
                ProgressView(value: value, total: 10)
                    .accessibilityLabel(Text("Downloading"))
                    .accessibilityValue(Text(""))
            }
        }
    }
}

private func stationDownloadWave(width: CGFloat, height: CGFloat) -> Path {
    Path { path in
        path.move(to: CGPoint(x: -4, y: height * 0.46))
        for x in stride(from: CGFloat.zero, through: width + 4, by: 4) {
            let y = height * (0.46 - 0.26 * sin(x / max(width, 1) * 4 * .pi))
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
}

/// A data-free echo of the card curve and its time axis.
private struct StationCardPlaceholder: View {
    var progress: Double? = nil

    var body: some View {
        marks.foregroundStyle(SN.foam.opacity(0.2))
    }

    private var marks: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            StationDownloadWave(value: progress)

            ForEach([0.22, 0.5, 0.78], id: \.self) { x in
                Capsule()
                    .frame(width: 34, height: 6)
                    .position(x: w * x, y: h - 10)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct GaugeMarker: View {
    var body: some View {
        Text(verbatim: "○")
            .font(.caption2)
            .foregroundStyle(SN.paper)
            .accessibilityLabel(Text("Has a live gauge", comment: "VoiceOver for a hollow dot on a tide station card. The station has a gauge, but the height is predicted."))
            .accessibilityIdentifier("card-live-gauge")
    }
}

/// The card's trailing reading block, one case per station kind.
///
/// `.tide`: current height plus the rising/falling indicator.
///
/// `.current`: the water's full speed + set arrow + word, Slack in the go
/// colour on the curve's slack marks. `speed` is the major-axis speed that
/// gives the word and colour; `direction` is the kit's set, the published
/// bearing for the sign on a one-axis station. `tilde` marks a provisional
/// (60-day) reading.
///
/// `.gate`: a derived gate's phase and flow arrow; no speed exists to show.
struct ConditionsItem: View {
    enum Reading {
        case tide(CardState, imperial: Bool)
        case current(magnitude: Double, direction: Double?, speed: Double, unit: String, tilde: Bool = false, inWindow: Bool = false, directionUnknown: Bool = false)
        case gate(DerivedPhase)
    }
    let reading: Reading
    /// One row instead of two — the small widget's hero (current-charts
    /// §15.5). The tide keeps its arrow and drops the word; the current keeps
    /// Slack, then the arrow before its cardinal. The phase word is spoken,
    /// not shown: the arrow's colour is the phase.
    var compact = false
    var liveHeight: Double? = nil
    var showsGauge = false
    var showLiveDot = false
    var pulseLiveDot = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(setFormatKey, store: AppGroup.defaults) private var setFormat = "compass"

    private var liveDot: some View {
        let dot = Text(verbatim: "●").font(.caption2).foregroundStyle(SN.paper)
        return Group {
            if pulseLiveDot && !reduceMotion {
                dot.phaseAnimator([1.0, 0.35]) { content, opacity in
                    content.opacity(opacity)
                } animation: { _ in .easeInOut(duration: 0.65) }
            } else {
                dot
            }
        }
        .accessibilityHidden(true)
    }

    var body: some View {
        switch reading {
        case .tide(let state, let imperial):
            // The detail lead's glyph and inks (testTurnInksAgreeAcrossChartPillAndLead):
            // rising wears the chart's high teal, not the flood blue — direction
            // colour belongs to currents.
            let tint = state.rising ? SN.graphHigh : SN.graphLow
            let arrow = Text(Image(systemName: state.rising ? "arrow.up.right" : "arrow.down.right"))
                .font(.caption).foregroundStyle(tint)
            let liveLabel = { (words: String) in
                String(localized: "\(words), live reading",
                       comment: "VoiceOver tide reading when the height is a live gauge level rather than a prediction. The value is the spoken reading, such as 'Rising 4.1 feet'.")
            }
            let height = formatHeight(liveHeight ?? state.height, imperial: imperial)
            let unit = heightUnit(imperial: imperial)
            let spoken = "\(height) \(unit), \(state.rising ? "rising" : "falling")"
            let value = Text(height)
                .font(.title3.monospacedDigit()).fontWeight(.bold)
             + Text(" \(unit)")
                .font(.body)
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if showLiveDot { liveDot }
                    (value + Text(verbatim: " ") + arrow)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(liveHeight == nil ? spoken : liveLabel(spoken))
            } else {
                if showLiveDot {
                    let words = "\(height) \(spokenUnit(unit))"
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        value.foregroundStyle(.white)
                        liveDot
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(liveHeight == nil ? words : liveLabel(words))
                    .accessibilityIdentifier("card-tide-reading")
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        value.foregroundStyle(.white)
                        #if PREMIUM_ENABLED
                        if showsGauge { GaugeMarker() }
                        #endif
                    }
                }
                HStack(spacing: 4) {
                    Text(state.rising ? "Rising" : "Falling").font(.caption)
                        .foregroundStyle(SN.foam.opacity(0.6))
                    arrow
                }
            }

        case .current(let magnitude, let direction, let speed, let unit, let tilde, let inWindow, let directionUnknown):
            // Always the speed and the set (current-charts §15.2): a pill
            // states a phase without either.
            let phase = reading.currentWord ?? .flood
            let slack = phase == .slack
            let unknown = !slack && (directionUnknown || rotaryDirectionIsUnknown(speed: speed, magnitude: magnitude, direction: direction))
            let face = currentCardFace(magnitude: magnitude, direction: direction, speed: speed, unit: unit, inWindow: inWindow, setFormat: setFormat, directionUnknown: unknown)
            let value = (Text((tilde ? "~" : "") + face.value)
                .font(.title3.monospacedDigit()).fontWeight(.bold)
             + Text(" \(speedUnitLabel(unit))")
                .font(.body))
                .foregroundStyle(tilde ? SN.amber : .white)
            // Direction-first (#59): a novice reads the arrow + cardinal;
            // the word demotes to a dimmer label. "Slack" wears the go
            // colour — the same meaning it has everywhere else, and the
            // colour of a set still crossing at a slack.
            let tint = tilde ? SN.amber : unknown ? SN.foam : slack ? SN.go : phase == .flood ? SN.flood : SN.ebb
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // The number never truncates; a tight row loses the set's words.
                    value.layoutPriority(1)
                    if slack { Text("Slack").font(.caption).foregroundStyle(tint) }
                    set(deg: face.markedSet, rotaryUnknown: unknown, tint: tint, font: .caption, arrowFirst: true)
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(face.spoken)
            } else {
                value
                HStack(spacing: 4) {
                    // The word stays neutral like the detail lead's; only the
                    // arrow speaks the phase colour. Slack keeps SN.go —
                    // testSlackIsGreenWhereverItAppears.
                    if !unknown {
                        Text(slack ? "Slack" : phase.word).font(.caption2)
                            .foregroundStyle(slack ? tint : SN.foam.opacity(0.6))
                    }
                    set(deg: face.markedSet, rotaryUnknown: unknown, tint: tint, font: .caption2, arrowFirst: false)
                }
            }
        case .gate(let phase):
            let tint = phase == .flood ? SN.flood : phase == .ebb ? SN.ebb : SN.go
            HStack(spacing: 4) {
                Text(phase.word).font(.caption2)
                Image(systemName: phase == .flood ? "arrow.forward" : phase == .ebb
                      ? "arrow.backward" : "arrow.right.and.line.vertical.and.arrow.left")
            }
            .foregroundStyle(tint)
        }
    }

    /// The set: cardinal and bearing arrow, or a neutral mark of the same
    /// footprint where the reading marks none (`CurrentCardFace.markedSet`).
    @ViewBuilder
    private func set(deg: Double?, rotaryUnknown: Bool, tint: Color, font: Font, arrowFirst: Bool) -> some View {
        if let deg {
            Group {
                if arrowFirst {
                    // A cut bearing reads as another bearing ("28…"), so a
                    // tight row drops the words and keeps the arrow.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 2) {
                            CompassArrow(deg: deg)
                            Text(formatSet(deg, format: setFormat))
                        }
                        CompassArrow(deg: deg)
                    }
                } else {
                    HStack(spacing: 4) {
                        Text(formatSet(deg, format: setFormat))
                        CompassArrow(deg: deg)
                    }
                }
            }.font(font).foregroundStyle(tint)
        } else if rotaryUnknown {
            Image(systemName: "arrow.triangle.2.circlepath").font(font).foregroundStyle(tint)
        } else {
            Text(verbatim: "•").font(font).foregroundStyle(SN.foam.opacity(0.6))
                .frame(width: 30)
        }
    }
}

extension ConditionsItem.Reading {
    /// Slack only on a mark the curve draws green (current-charts §6.1, §15.2), as the detail lead and the complication say it.
    var currentWord: CurrentPhase? {
        guard case .current(_, _, let speed, _, _, let inWindow, _) = self else { return nil }
        return currentPhase(signed: speed, inWindow: inWindow)
    }
}

/// What a current card's reading prints and says, apart from its tilde and colours: plain values, so a unit test can read what the card and the widget render (list §6.2).
struct CurrentCardFace: Equatable {
    /// The water's full speed as printed, unsigned.
    let value: String
    /// The set the arrow and its words point along, or nil where the neutral mark stands in for it.
    let markedSet: Double?
    /// The reading in words: the speed, Slack or the phase word, then the set wherever the reading has one.
    let spoken: String
}

/// The set is the lead's (`currentSet`). Under 0.05 kn of water the arrow gives way to a neutral mark of the same footprint so the header never resizes, though the label still speaks the set.
func currentCardFace(magnitude: Double, direction: Double?, speed: Double, unit: String, inWindow: Bool, setFormat: String, directionUnknown: Bool = false) -> CurrentCardFace {
    let phase = currentPhase(signed: speed, inWindow: inWindow)
    let set = currentSet(direction: direction, isSlack: phase == .slack, speed: speed, magnitude: magnitude, speedUnit: unit)
    let value = formatSpeed(magnitude, unit: unit)
    let noState = ""
    let said = directionUnknown ? String(localized: "\(noState) \(value) \(spokenUnit(speedUnitLabel(unit)))", comment: "VoiceOver tide or current reading. Values are the tide or current state, a formatted height or speed, and its spoken unit.").trimmingCharacters(in: .whitespacesAndNewlines) : "\(value) \(speedUnitLabel(unit)), \(phase == .slack ? "slack" : phase.word)"
    return CurrentCardFace(value: value, markedSet: magnitude < 0.05 ? nil : set,
                           spoken: set.map { "\(said), setting \(formatSet($0, format: setFormat))" } ?? said)
}
