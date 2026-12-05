// Slackwater — GPL v3. The shared illuminated moon disc.
import SwiftUI

/// Observer orientation overrides the upright waxing/waning convention used by phase symbols.
struct MoonGlyph: View {
    let fraction: Double
    let waxing: Bool
    var size: CGFloat = 20
    /// Fraction of the moon's diameter inside the umbra — `WindowEclipse.shadow(at:)`.
    /// Zero draws exactly what this glyph has always drawn.
    var umbra: Double = 0
    /// Penumbral shading, 0…1 — `WindowEclipse.wash(at:)`. The whole disc
    /// warms and dims, which for a penumbral eclipse is the ONLY mark there
    /// is: it has no umbral contact, so `umbra` stays 0 throughout.
    var wash: Double = 0
    /// Observer tilt is cancelled here so Earth's eclipse shadow stays screen-stable.
    var shadowTilt: Angle = .zero
    var orientation: Double? = nil

    var body: some View {
        let r = size / 2 - 1
        ZStack {
            Circle().fill(SN.moonLimb.opacity(0.18))
            moonLitPath(fraction: fraction, radius: r).offsetBy(dx: r, dy: r)
                .fill(SN.foam)
                .scaleEffect(x: orientation != nil || waxing ? 1 : -1)
            if wash > 0 || umbra > 0 {
                // The eclipse sits OVER the lit region, not inside it: the
                // penumbra dims whatever the phase left lit, and the umbra is a
                // deeper shadow inside the penumbra rather than a separate
                // event. Clipped to the disc, so neither escapes the moon.
                ZStack {
                    if wash > 0 {
                        Circle().fill(SN.umbra.opacity(0.42 * min(max(wash, 0), 1)))
                    }
                    if umbra > 0 {
                        Circle().fill(SN.umbra)
                            .offset(x: moonUmbraShift(coverage: umbra, radius: r))
                    }
                }
                .rotationEffect(shadowTilt - .radians(orientation ?? 0))
                .clipShape(Circle())
            }
        }
        .frame(width: 2 * r, height: 2 * r)
        .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.75))
        .frame(width: size, height: size)
        .rotationEffect(.radians(orientation ?? 0))
        .accessibilityHidden(true)
    }
}

/// The lit region of a disc of radius `r`, lit from +x. The terminator is
/// the ellipse the lit hemisphere's edge projects to, with half-width
/// r·cos(phase angle): the near half-disc plus that ellipse when gibbous,
/// minus it when crescent. Almanac's `fraction` is (1 + cos i) / 2, so the
/// cosine is 2·fraction − 1 and no angle is needed.
func moonLitPath(fraction: Double, radius r: CGFloat) -> Path {
    let c = CGFloat(2 * fraction - 1)
    let disc = Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
    let near = disc.intersection(Path(CGRect(x: 0, y: -r, width: r, height: 2 * r)))
    let terminator = Path(ellipseIn: CGRect(x: -r * abs(c), y: -r, width: 2 * r * abs(c), height: 2 * r))
    return c >= 0 ? near.union(terminator) : near.subtracting(terminator)
}

/// The umbral shadow's offset for a disc of radius `r`: tangent at zero
/// coverage (2r), concentric once the moon is covered. `coverage` is a
/// fraction of the moon's DIAMETER — what Almanac's `magUmbral` means — and
/// runs above 1 for a total eclipse, where the disc is clamped: there is
/// nowhere further to slide.
///
/// The shadow is an equal-radius disc sliding across, which is the same shape
/// the phase used before #306 replaced it with a real terminator
/// (`moonLitPath`). It stays a disc deliberately: Earth's umbra at the moon's
/// distance really is a circle roughly 2.6 times the moon's diameter, so a
/// straight-edged terminator would be the wrong curve here.
func moonUmbraShift(coverage: Double, radius: CGFloat) -> CGFloat {
    (1 - CGFloat(min(max(coverage, 0), 1))) * 2 * radius
}
