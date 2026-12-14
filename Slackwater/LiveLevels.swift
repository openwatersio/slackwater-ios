// Slackwater — GPL v3. Gauge readings as the prediction plus a gauge offset, read at any moment they cover.
// The Stillwell path ports `liveLevels` in @slackwater/react (packages/react/src/utils/live.ts), so the app and
// slackwater.xyz share the same smoothing model. iOS bridges short holes between readings.
import Foundation

/// One gauge reading, in metres above the station's chart datum.
struct LiveReading: Equatable, Hashable, Sendable {
    let time: Date
    let level: Double
}

/// Half-width of the triangular window the gap is smoothed over. A display choice, not fitted to gauge records.
let liveSmooth: TimeInterval = 45 * 60
/// How long a stretch can speak for the water past its newest reading.
let liveFresh: TimeInterval = 20 * 60
/// Avoid a brief jump to the prediction during a bounded upstream gap like https://github.com/openwatersio/stillwell/issues/862.
private let liveBridge: TimeInterval = 30 * 60
/// Readings closer than this are thinned to one; the smoothing window makes a denser feed no smoother.
private let liveThin: TimeInterval = 60

/// One unbroken run of readings.
struct LiveStretch: Equatable, Sendable {
    let from: Date
    let newest: Date
    /// The last moment the run speaks for: never past now.
    let to: Date
    /// Each kept reading's time, oldest first: where the offset changes slope.
    let times: [Date]
}

struct LiveLevels: Sendable {
    private struct Gap: Sendable { let t: TimeInterval; let gap: Double }

    let stretches: [LiveStretch]
    private let runs: [[Gap]]

    /// Stillwell smoothing needs two readings. A fresh CHS observation can stand alone. `predicted` is the station's prediction, nil where it has none;
    /// `reach` is how long past its newest reading the gauge speaks for, for a source whose readings arrive late.
    init?(readings: [LiveReading], predicted: (Date) -> Double?, now: Date, reach: TimeInterval = liveFresh,
          measured: Bool = false) {
        var byTime: [TimeInterval: Double] = [:]
        for r in readings where r.time <= now && r.level.isFinite {
            guard let p = predicted(r.time), p.isFinite else { continue }
            // Of two readings at one instant the later in the list stands, as a correction would.
            byTime[r.time.timeIntervalSince1970] = r.level - p
        }
        let sorted = byTime.map { Gap(t: $0.key, gap: $0.value) }.sorted { $0.t < $1.t }

        // Holes are judged between the readings as they came, before thinning could widen one.
        var whole: [[Gap]] = []
        for (i, p) in sorted.enumerated() {
            if i == 0 || p.t - sorted[i - 1].t > liveBridge { whole.append([]) }
            whole[whole.count - 1].append(p)
        }
        guard let last = sorted.last else { return nil }
        let tail = reach.isFinite && reach > 0 ? reach : liveFresh
        let fresh = now.timeIntervalSince1970 < last.t + tail
        let prepared = whole.filter { run in
            run.count > 1 || (measured && fresh && run.last?.t == last.t)
        }.map { run in
            // CHS keeps each observation's exact offset. Both sources carry the last offset
            // forward with the tide, so a delayed reading cannot create a false discrepancy.
            if measured { return run }
            let minute = { (p: Gap) in (p.t / liveThin).rounded(.down) }
            let thinned = run.enumerated().filter { i, p in
                i == 0 || i == run.count - 1 || minute(p) != minute(run[i - 1])
            }.map(\.element)
            return Self.smooth(thinned)
        }.filter { $0.allSatisfy { $0.gap.isFinite } }
        guard !prepared.isEmpty else { return nil }

        stretches = prepared.map { run in
            let newest = run[run.count - 1].t
            let speaks: TimeInterval
            if measured {
                speaks = newest == last.t && fresh ? tail : 0
            } else {
                speaks = newest == last.t ? tail : liveFresh
            }
            return LiveStretch(from: Date(timeIntervalSince1970: run[0].t),
                               newest: Date(timeIntervalSince1970: newest),
                               to: min(Date(timeIntervalSince1970: newest + speaks), now),
                               times: run.map { Date(timeIntervalSince1970: $0.t) })
        }
        runs = prepared
    }

    /// The gap at each reading, averaged over its neighbours in the same run with triangular weights.
    private static func smooth(_ run: [Gap]) -> [Gap] {
        var first = 0
        return run.map { p in
            while p.t - run[first].t >= liveSmooth { first += 1 }
            var weight = 0.0, sum = 0.0
            var i = first
            while i < run.count, run[i].t - p.t < liveSmooth {
                let k = 1 - abs(run[i].t - p.t) / liveSmooth
                weight += k
                sum += k * run[i].gap
                i += 1
            }
            return Gap(t: p.t, gap: sum / weight)
        }
    }

    /// Live minus predicted at `t`; nil outside every stretch.
    func gap(at t: Date) -> Double? {
        guard let s = lastIndex(atOrBefore: t.timeIntervalSince1970, in: stretches, key: { $0.from.timeIntervalSince1970 }),
              t <= stretches[s].to else { return nil }
        let run = runs[s]
        let i = lastIndex(atOrBefore: t.timeIntervalSince1970, in: run, key: \.t)!
        guard i + 1 < run.count else { return run[i].gap }
        let a = run[i], b = run[i + 1]
        return a.gap + (b.gap - a.gap) * (t.timeIntervalSince1970 - a.t) / (b.t - a.t)
    }

    /// The prediction plus the gap; nil outside every stretch or where there is no prediction.
    func level(at t: Date, predicted: (Date) -> Double?) -> Double? {
        guard let gap = gap(at: t), let p = predicted(t) else { return nil }
        return p + gap
    }

    /// The moments where `stretch`'s level changes slope: its readings, the prediction's own samples between
    /// them, and its two ends, kept within `from`…`to`. A line drawn through these matches the level read between.
    func times(in stretch: LiveStretch, samples: [Date], from: Date = .distantPast, to: Date = .distantFuture) -> [Date] {
        let first = max(stretch.from, from), last = min(stretch.to, to)
        guard last >= first else { return [] }
        var out = Set([first, last])
        for t in stretch.times where t > first && t < last { out.insert(t) }
        let start = (lastIndex(atOrBefore: first.timeIntervalSince1970, in: samples, key: \.timeIntervalSince1970) ?? -1) + 1
        for t in samples[start...] {
            if t >= last { break }
            if t > first { out.insert(t) }
        }
        return out.sorted()
    }
}

/// Live levels as the strip draws them: each stretch as a polyline through the times its level bends,
/// so the canvas, the riding dot and the scale read one line without asking the prediction again.
struct LiveDrawing: Sendable {
    struct HeatStop: Equatable, Sendable {
        let time: Date
        let ramp: Double?

        static func stops(_ gaps: [(time: Date, gap: Double)]) -> [Self] {
            let foot = 0.3048
            guard gaps.contains(where: { abs($0.gap) >= foot }) else { return [] }
            var result: [Self] = []
            for (i, point) in gaps.enumerated() {
                if i > 0 {
                    let previous = gaps[i - 1]
                    // A segment can cross both thresholds. Paired stops keep
                    // colour from bleeding into the interval between them.
                    let rising = point.gap > previous.gap
                    for sign in (rising ? [-1.0, 1.0] : [1.0, -1.0]) {
                        let wasHot = previous.gap * sign >= foot
                        guard wasHot != (point.gap * sign >= foot) else { continue }
                        let fraction = (sign * foot - previous.gap) / (point.gap - previous.gap)
                        let time = previous.time.addingTimeInterval(point.time.timeIntervalSince(previous.time) * fraction)
                        result.append(Self(time: time, ramp: wasHot ? 1.0 / 3 : nil))
                        result.append(Self(time: time, ramp: wasHot ? nil : 1.0 / 3))
                    }
                }
                let feet = abs(point.gap) / foot
                result.append(Self(time: point.time, ramp: feet >= 1 ? min(feet / 3, 1) : nil))
            }
            return result
        }
    }

    struct Run: Equatable, Sendable {
        let heat: [HeatStop]
        /// Oldest first, from the stretch's start to the last moment it speaks for.
        let points: [LiveReading]
        let newest: Date
        var from: Date { points[0].time }
        var to: Date { points[points.count - 1].time }
    }

    let runs: [Run]
    /// The prediction at the newest run's end, where the live line drops back to it.
    let predictedAtEnd: Double?
    /// Changes whenever the readings or the moment they were read against do, so a key on it redraws only then.
    let revision: Int
    /// The selection is on a stretch, so the live line leads and the prediction gives way under it.
    var front = true

    /// `samples` are the prediction's own times, so the polyline bends where the drawn prediction does.
    init(levels: LiveLevels, predicted: (Date) -> Double?, samples: [Date], revision: Int) {
        runs = levels.stretches.compactMap { s in
            var gaps: [(time: Date, gap: Double)] = []
            let points = levels.times(in: s, samples: samples).compactMap { t -> LiveReading? in
                guard let gap = levels.gap(at: t), let height = predicted(t) else { return nil }
                gaps.append((t, gap))
                return LiveReading(time: t, level: height + gap)
            }
            guard points.count > 1 else { return nil }
            return Run(heat: HeatStop.stops(gaps), points: points, newest: s.newest)
        }
        predictedAtEnd = runs.last.flatMap { predicted($0.to) }
        self.revision = revision
    }

    /// The live level at `t`, read off the drawn line; nil outside every stretch.
    func level(at t: Date) -> Double? {
        guard let r = lastIndex(atOrBefore: t.timeIntervalSince1970, in: runs, key: { $0.from.timeIntervalSince1970 }),
              t <= runs[r].to else { return nil }
        let points = runs[r].points
        let i = lastIndex(atOrBefore: t.timeIntervalSince1970, in: points, key: { $0.time.timeIntervalSince1970 })!
        guard i + 1 < points.count else { return points[i].level }
        let a = points[i], b = points[i + 1]
        return a.level + (b.level - a.level) * t.timeIntervalSince(a.time) / b.time.timeIntervalSince(a.time)
    }

    /// The lowest and highest live level drawn between two moments, for the scale to fit.
    func range(from: Date, to: Date) -> ClosedRange<Double>? {
        var lo = Double.infinity, hi = -Double.infinity
        for run in runs where run.to >= from && run.from <= to {
            for p in run.points where p.time >= from && p.time <= to {
                lo = min(lo, p.level)
                hi = max(hi, p.level)
            }
        }
        return lo <= hi ? lo...hi : nil
    }
}

extension LiveDrawing: Equatable {
    /// By revision rather than by point: the canvas key compares on every scroll frame.
    static func == (a: Self, b: Self) -> Bool { a.revision == b.revision && a.front == b.front }
}

/// The index of the last item at or before `t`, or nil; `items` ascend by `key`.
private func lastIndex<T>(atOrBefore t: TimeInterval, in items: [T], key: (T) -> TimeInterval) -> Int? {
    var lo = 0, hi = items.count
    while lo < hi {
        let mid = (lo + hi) / 2
        if key(items[mid]) <= t { lo = mid + 1 } else { hi = mid }
    }
    return lo > 0 ? lo - 1 : nil
}
