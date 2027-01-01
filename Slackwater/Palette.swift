// Slackwater — GPL v3. Shared palette, typography, chart geometry, and unit formatting.
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    /// A pale tint of `hex`, blended toward white — for small text on a
    /// near-black chart, where plain `.opacity()` just reads as dim rather
    /// than pale. Takes the hex, not a Color, so callers stay one edit away
    /// from the base token instead of a second hand-picked literal.
    static func hex(_ hex: UInt32, lightenedBy t: Double) -> Color {
        let r = Double((hex >> 16) & 0xFF), g = Double((hex >> 8) & 0xFF), b = Double(hex & 0xFF)
        return Color(red: (r + (255 - r) * t) / 255,
                     green: (g + (255 - g) * t) / 255,
                     blue: (b + (255 - b) * t) / 255)
    }
}

struct SkyPaint: Equatable {
    let top: UInt32
    let bottom: UInt32
}

private let skyPaintAnchors: [(altitude: Double, top: UInt32, bottom: UInt32)] = [
    (10, 0x2F7FD4, 0xBDE3FB),
    (0, 0x2B4A7A, 0xF8A15F),
    (-6, 0x17264A, 0x8D4A63),
    (-12, 0x0B1430, 0x2A2A52),
    (-18, 0x04060F, 0x0B1023),
]

func skyPaint(sunAltitude: Double) -> SkyPaint {
    let first = skyPaintAnchors[0]
    if sunAltitude >= first.altitude { return SkyPaint(top: first.top, bottom: first.bottom) }
    for (high, low) in zip(skyPaintAnchors, skyPaintAnchors.dropFirst())
        where sunAltitude > low.altitude {
        let t = (high.altitude - sunAltitude) / (high.altitude - low.altitude)
        return SkyPaint(top: mixedHex(high.top, low.top, t),
                        bottom: mixedHex(high.bottom, low.bottom, t))
    }
    let last = skyPaintAnchors.last!
    return SkyPaint(top: last.top, bottom: last.bottom)
}

func skyOpacity(sunAltitude: Double) -> Double {
    1 - max(0, min(1, (sunAltitude + 6) / 6)) * 0.45
}

func mixedHex(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
    func channel(_ shift: UInt32) -> UInt32 {
        let x = Double((a >> shift) & 0xFF)
        let y = Double((b >> shift) & 0xFF)
        return UInt32((x + (y - x) * t).rounded())
    }
    return channel(16) << 16 | channel(8) << 8 | channel(0)
}

extension SkyPaint {
    func gradient(horizon: Double = 1) -> LinearGradient {
        LinearGradient(stops: [.init(color: Color(hex: top), location: 0),
                               .init(color: Color(hex: bottom), location: horizon),
                               .init(color: Color(hex: bottom), location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}

enum SN {
    static let navyDeep = Color(hex: 0x00183C)
    static let canvasHex: UInt32 = 0x05122A  // duplicated in LaunchBackground.colorset — the launch screen renders before code
    static let canvas = Color(hex: canvasHex)
    static let canvasGlow = Color(hex: 0x0A2140)  // radial glow at top of a screen
    static let leaf = Color(hex: 0x88B868)
    static let steelHex: UInt32 = 0x5888A8
    static let steel = Color(hex: steelHex)
    static let foamHex: UInt32 = 0xE4F0E4
    static let foam = Color(hex: foamHex)
    static let paper = Color(hex: 0xFCFCFC)
    // Direction is one signed diverging axis (colourblind-safe amber/blue);
    // green means only slack — never colour anything by station kind.
    // Raw hexes too: MapLibre style dicts hold strings, so MapStyleBuilder
    // formats these into "#rrggbb" rather than hand-maintaining a second
    // palette.
    static let floodHex: UInt32 = 0x4A9FD8
    static let ebbHex: UInt32 = 0xE8A33D
    static let goHex: UInt32 = 0x88B868
    static let flood = Color(hex: floodHex)
    static let ebb = Color(hex: ebbHex)
    static let go = Color(hex: goHex)
    /// A measured current's line outside every comfort-current window
    /// (current-charts §6.1). The speed ramp's first stop,
    /// so the water beyond the window reads warm on the same scale (#821).
    static let beyondWindowHex: UInt32 = 0xF5C96B
    static let beyondWindow = Color(hex: beyondWindowHex)
    /// A slack window: water under the person's slack-window speed that is
    /// still moving, in the curve's own blue. Green stays for slack itself.
    static let slackWindow = graphLine
    static let rising = flood
    static let falling = ebb
    /// Pale flood/ebb for small chart text on near-black — derived from the
    /// same hex so retargeting a token keeps its label in lockstep.
    static let floodLabel = Color.hex(floodHex, lightenedBy: 0.6)
    static let ebbLabel = Color.hex(ebbHex, lightenedBy: 0.6)
    /// The station-card curve's palette (Slackwater dark mode, packages/react
    /// styles.css) — full saturation for the card's hero element, unlike
    /// flood/floodLabel, which are muted to sit inside the timeline strip.
    /// high/low double as the TIDE TREND pair: a rising tide is not a flood
    /// current, so it wears the ink of the curve it is climbing, never the
    /// direction axis (`testTurnInksAgreeAcrossChartPillAndLead`). Raw hexes
    /// for the same reason flood/ebb carry them — MapStyleBuilder formats
    /// them into the map's colour strings.
    static let graphLine = Color(hex: 0x38BDF8)  // sky-400
    static let graphHighHex: UInt32 = 0x2DD4BF   // teal-400
    static let graphLowHex: UInt32 = 0xFBBF24    // amber-400
    static let graphHigh = Color(hex: graphHighHex)
    static let graphLow = Color(hex: graphLowHex)
    static let cardStroke = leaf.opacity(0.16)
    static let cardFill = Color.white.opacity(0.05)
    static let night = Color(hex: 0x00101F)        // prototype night band
    static let sunNow = Color(hex: 0x63E6BE)
    static let sun = Color(hex: 0xF0C860)
    /// Attention, never alarm: deliberately red-leaning so it cannot be
    /// misread as `ebb`. Same value the web app uses. (The retired literal is
    /// not spelled here — `testNoSourceFileSpellsARetiredColour` bans it.)
    static let amber = Color(hex: 0xEF6F4A)
    static let sunrise = Color(hex: 0xF0D890)      // every sun time: its symbol, not its ink, says rise or set
    static let shadow = Color(hex: 0x001432)       // every drop shadow; sites pick the opacity
    static let moonLimb = Color(hex: 0x00122C, opacity: 0.92)  // the moon's dark limb, glyph and strip
    static let umbra = Color(hex: 0x6B2A18, opacity: 0.94)     // the eclipse shadow — copper, not black
    static let umbraLabel = Color(hex: 0xD98A66)               // its text and its strip mark
    // MARK: - Speed magnitude (#97)

    /// The shared speed scale: yellow at the comfort threshold, orange beyond
    /// it, red at the fast end. It deliberately never enters green: green is
    /// reserved for slack.
    static let speedRampStops: [(t: Double, hex: UInt32)] = [
        (0.0, SN.beyondWindowHex), (1.0 / 3.0, SN.beyondWindowHex),
        (2.0 / 3.0, 0xE8763C), (1.0, 0xC93A32),
    ]

    /// An sRGB hex as 0...255 channels.
    static func channels(_ hex: UInt32) -> (r: Double, g: Double, b: Double) {
        (Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF))
    }

    /// WCAG relative luminance of 0...255 sRGB channels.
    static func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double {
        let lin = { (v: Double) -> Double in
            let s = v / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The ramp sampled at `t`, clamped to 0...1. Piecewise-linear in sRGB:
    /// the stops sit close enough together that a perceptual space buys
    /// nothing a reader could see.
    static func speedRGB(_ t: Double) -> (r: Double, g: Double, b: Double) {
        let t = min(max(t, 0), 1)
        let stops = speedRampStops
        for i in 0..<(stops.count - 1) {
            let a = stops[i], b = stops[i + 1]
            guard t >= a.t, t <= b.t else { continue }
            let f = b.t == a.t ? 0 : (t - a.t) / (b.t - a.t)
            let lo = channels(a.hex)
            let hi = channels(b.hex)
            return (lo.0 + (hi.0 - lo.0) * f, lo.1 + (hi.1 - lo.1) * f, lo.2 + (hi.2 - lo.2) * f)
        }
        let (r, g, b) = channels(stops[stops.count - 1].hex)
        return (r, g, b)
    }

    static func speedColour(_ t: Double) -> Color {
        let c = speedRGB(t)
        return Color(red: c.r / 255, green: c.g / 255, blue: c.b / 255)
    }

    /// Small semibold text's floor. The chrome over a daylight sky cannot
    /// reach it — white itself measures 3.8:1 there — so this is the target
    /// the lift below aims at, not a guarantee it can always keep.
    static let smallTextContrast = 4.5

    /// The ramp as text over `ground` — the sky the chrome floats on, not the
    /// canvas. Lifted toward white until it clears `smallTextContrast`: a
    /// quarter of the way is enough on the dark water (what this was
    /// calibrated to), and a sunrise puts a tan behind the pill where the red
    /// end measured 2.1:1. Where no tint clears the ground it lands on white,
    /// which is the answer `skyUsesDarkInk` already gives the chrome beside it.
    static func speedLabelColour(_ t: Double, over ground: UInt32) -> Color {
        let c = speedRGB(t)
        let groundL = luminance(channels(ground))
        // Rounded to the 8-bit channel that actually renders: measuring the
        // unrounded value lands a step short of the floor at some grounds.
        func lifted(_ f: Double) -> (r: Double, g: Double, b: Double) {
            ((c.r + (255 - c.r) * f).rounded(), (c.g + (255 - c.g) * f).rounded(),
             (c.b + (255 - c.b) * f).rounded())
        }
        // ponytail: a 5% scan, not a solve — the gamma curve has no closed
        // form worth the algebra, and the step is finer than the eye.
        let f = stride(from: 0.25, to: 1.0, by: 0.05)
            .first { contrast(luminance(lifted($0)), groundL) >= smallTextContrast } ?? 1
        let out = lifted(f)
        return Color(red: out.r / 255, green: out.g / 255, blue: out.b / 255)
    }

    /// Ink for a label drawn ON the ramp fill — whichever of white or `canvas`
    /// has more contrast against it. Chosen from the ramp position rather
    /// than from how far the label sits off the zero line: the curve's shape
    /// stays auto-fitted, so a quiet station puts a label deep inside a dark
    /// fill just as a violent one puts one inside a bright fill.
    static func speedInk(_ t: Double) -> Color {
        let l = luminance(speedRGB(t))
        // `canvas` is 0x05122A — relative luminance 0.00632, so 0.05632 is its
        // contrast denominator. The crossover lands at t ≈ 0.90, where both
        // inks measure ≈4.3:1; that is the ramp's worst point and it clears
        // WCAG's 3:1 for the 14pt semibold mark this styles.
        return (1.05 / (l + 0.05)) >= ((l + 0.05) / 0.05632) ? .white : canvas
    }
}

/// The curve as the station cards draw it, shared with the detail strip so
/// the page a card opens into is the same drawing at larger scale. Every knob
/// both surfaces read lives here; a value only one of them uses stays local.
enum CurveStyle {
    static let lineWidth: CGFloat = 2.5
    /// Live readings over the tide, as slackwater.xyz draws them (@slackwater/react, TideGraph's live layer).
    /// The share of each stretch, oldest end, over which the live line eases in and the prediction out.
    static let liveFadeIn: CGFloat = 0.3
    static let liveLineWidth: CGFloat = 2.5
    static let liveBehindWidth: CGFloat = 1.5
    static let liveBehindOpacity = 0.55
    static let liveFillTop = 0.22
    static let liveFillBottom = 0.02
    static let liveGhostOpacity = 0.3
    static let liveGhostWidth: CGFloat = 1.25
    static let liveGhostDash: [CGFloat] = [2, 5]
    static let liveDropOpacity = 0.7
    static let liveDropDash: [CGFloat] = [1, 4]
    static let liveEndRadius: CGFloat = 4
    /// The line left of now, and the labels of moments already passed.
    static let pastLineOpacity = 0.35
    static let pastLabelFade = 0.45
    /// Extreme and window-start dots; the now dot is its own size.
    static let dotRadius: CGFloat = 2.5
    /// The slack run's stroke: a step fatter than the line, so the go mark
    /// reads as a segment laid over it rather than a recolour of it.
    static let runWidth: CGFloat = 3.5
    /// A run narrower than a turn dot would read as a blot. A window that
    /// short is not drawn; a slack run that short is one moment, with one
    /// magnetic target and one time, and draws at `shortestSlackStroke`.
    static func runDrawsAsDot(width: CGFloat) -> Bool { width < dotRadius * 2 }
    /// The least green a slack draws, centred on it: past a dot's width, so
    /// a stretched run is never itself taken for one (#821).
    static let shortestSlackStroke: CGFloat = dotRadius * 2 + 1
    static let nowDotDiameter: CGFloat = 7
    /// Clearance beyond a dot or slack run's end.
    static let haloGap: CGFloat = 2.5
    /// The area gradient at full intensity, and the tide fill's floor.
    static let fillOpacity = 0.5
    static let tideFillFloor = 0.05
    /// The dotted datum/zero reference line.
    static let referenceLineOpacity = 0.35
    static let referenceLineDash: [CGFloat] = [1, 3]
    /// The reading hangs off a turn or peak on its preferred side: the
    /// pointer glyph nearest the dot, the value beyond it. The two gaps are
    /// applied as ± around `hangOffset` in the direction the reading hangs,
    /// so neither one names a fixed screen direction. Both tracks and the
    /// card read these, so tuning one cannot silently unpair the others.
    static let hangOffset: CGFloat = 23
    static let hangValueGap: CGFloat = 7
    static let hangGlyphGap: CGFloat = 8
    static let hangValueFontSize: CGFloat = 14
    /// The detail strip's values: larger than the card's, it has the room.
    static let stripValueFontSize: CGFloat = 18
    /// The speed thread down the middle of the current line.
    static let speedCore: CGFloat = 2
    static let hangGlyphFontSize: CGFloat = 12
}

/// The one full-screen background: canvas navy with the prototype's radial
/// glow falling from the top. Use it for whole screens; flat `SN.canvas` is
/// for toolbars, pills and scrims that sit on it.
struct CanvasBackground: View {
    var body: some View {
        RadialGradient(colors: [SN.canvasGlow, SN.canvas], center: .top,
                       startRadius: 0, endRadius: 500)
            .ignoresSafeArea()
    }
}

/// The uppercase mono section-label role. Sizes 9/10/11 used to be passed per
/// call site; under Dynamic Type they all collapse to `.caption2` and scale
/// with the reader's setting instead.
struct MonoLabel: View {
    let text: String
    var color: Color = SN.leaf
    var tracking: CGFloat = 1.6
    /// Whether this label NAMES A SECTION, which is what the headings rotor
    /// moves between. Opt-in, not the default: the role draws tile eyebrows,
    /// row labels and the "Predictions — not for navigation" disclaimer too,
    /// and a rotor full of those is no better than none (#602). `.textCase`
    /// is a visual transform, so a heading is still heard in its written
    /// case (list §12).
    var isHeader = false
    var body: some View {
        Text(text)
            .textCase(.uppercase)
            .font(.caption2.monospaced().weight(.medium))
            .tracking(tracking)
            .foregroundStyle(color)
            .accessibilityAddTraits(isHeader ? [.isHeader] : [])
    }
}

// MARK: - App clock

/// Real time, or shifted by `-nowOffsetDays N` (read via UserDefaults'
/// argument domain) — the UI-test hook behind the M3 airplane-mode
/// day-after check (relaunch offline "tomorrow").
private let appNowOffset: TimeInterval =
    UserDefaults.standard.double(forKey: "nowOffsetDays") * 86_400
#if DEBUG
private let appNowEpoch = UserDefaults.standard.double(forKey: "nowEpoch")
#endif

func appNow() -> Date {
#if DEBUG
    if appNowEpoch != 0 {
        return Date(timeIntervalSince1970: appNowEpoch).addingTimeInterval(appNowOffset)
    }
#endif
    return Date.now.addingTimeInterval(appNowOffset)
}

/// Today's local midnight in `tz`, on the app clock. The anchor every detail
/// view starts on, and the `today` half of every `Timeline.window` call.
func todayLocal(_ tz: TimeZone) -> Date { dayLocal(appNow(), tz) }

/// Local midnight of the day `t` falls in, in `tz`.
func dayLocal(_ t: Date, _ tz: TimeZone) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    return cal.startOfDay(for: t)
}

/// Local noon of the day `day` falls in — through `Calendar`, because on a
/// DST day `midnight + 12h` is 11:00 or 13:00 (see "Calendar days are not
/// 86,400 seconds").
func noonLocal(_ day: Date, _ tz: TimeZone) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    return cal.date(bySettingHour: 12, minute: 0, second: 0, of: day)!
}

// MARK: - Station-local time formatting

/// NSCache, not a Dictionary: thread-safe (Canvas draws can run off-main) and
/// bounded. DateFormatter itself is thread-safe for formatting since iOS 7.
nonisolated(unsafe) private let formatterCache = NSCache<NSString, DateFormatter>()

func formatter(_ pattern: String, _ tz: TimeZone) -> DateFormatter {
    let key = ("pattern|" + pattern + "|" + tz.identifier) as NSString
    if let cached = formatterCache.object(forKey: key) { return cached }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = tz
    f.dateFormat = pattern
    formatterCache.setObject(f, forKey: key)
    return f
}

func localizedFormatter(_ template: String, _ tz: TimeZone,
                        locale: Locale = .autoupdatingCurrent) -> DateFormatter {
    let key = "localized|\(template)|\(tz.identifier)|\(locale.identifier)" as NSString
    if let cached = formatterCache.object(forKey: key) { return cached }
    let f = DateFormatter()
    f.locale = locale
    f.timeZone = tz
    f.setLocalizedDateFormatFromTemplate(template)
    formatterCache.setObject(f, forKey: key)
    return f
}

/// The card/readout style. The same string `chartTime` prints:
/// one clock across cards, readouts, charts and the schedule, so a time never
/// changes shape between the surface you read it on and the one you tapped.
func cardTime(_ date: Date, _ tz: TimeZone,
              locale: Locale = .autoupdatingCurrent) -> String {
    chartTime(date, tz, locale: locale)
}

/// The app's clock, in the reader's locale and the station's time zone.
func chartTime(_ date: Date, _ tz: TimeZone,
               locale: Locale = .autoupdatingCurrent) -> String {
    localizedFormatter("jm", tz, locale: locale).string(from: date)
}

/// The strip's spoken date, time and station time zone.
func spokenWhen(_ date: Date, _ tz: TimeZone,
                locale: Locale = .autoupdatingCurrent) -> String {
    localizedFormatter("MMMMdjmz", tz, locale: locale).string(from: date)
}

/// The strip's localized non-relative day label.
func shortWeekday(_ date: Date, _ tz: TimeZone,
                  locale: Locale = .autoupdatingCurrent) -> String {
    localizedFormatter("EEE", tz, locale: locale).string(from: date)
}

/// The web's CompassArrow: ↑ rotated to a true bearing, "sets this way".
struct CompassArrow: View {
    let deg: Double
    var body: some View {
        // The SF Symbol, not the "↑" text glyph: a text arrow at the same
        // point size renders visibly smaller than its symbol neighbours.
        Image(systemName: "arrow.up").rotationEffect(.degrees(deg))
    }
}
