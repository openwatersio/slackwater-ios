// Slackwater — GPL v3. The phone's scrub host: the scroll view, its momentum
// and magnet, the strip that composes it, and the rescale glide's display
// link. The watch drives the same canvas with the Crown instead (#522).
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import Almanac
import SwiftUI
import UIKit

// MARK: - The scroll host: native pan + momentum, magnet on settle

/// The detail's selected moment, week, and schedule position when the iPhone Duo's hinge moved.
/// Folding swaps the phone stack for the split view (or back) and SwiftUI
/// rebuilds the detail with it, so the strip that comes back would open on
/// now. One slot: a phone shows one detail.
@MainActor enum FoldHandoff {
    struct Page: Sendable {
        let anchor: Date
        let showingSchedule: Bool
    }
    struct Moment {
        let stationID: String
        let time: Date
        /// The strip was on now, so the new one lands on now too.
        let live: Bool
        /// Last seen closed: the cover screen takes over, with no opening to follow.
        let closing: Bool
        let at: TimeInterval
        var page: Page? = nil

        @MainActor func isFresh(for stationID: String, at now: TimeInterval = CACurrentMediaTime()) -> Bool {
            self.stationID == stationID && now - at <= FoldHandoff.freshFor
        }
    }
    static var slot: Moment?
    // The strip and scaffold can mount in either order, so taking the moment must leave the page available.
    static var pageSlot: Moment?
    /// The rebuild lands well within this of the hinge update before it; anything older is a different visit.
    static let freshFor: TimeInterval = 2

    static func peek(_ stationID: String, at now: TimeInterval = CACurrentMediaTime()) -> Moment? {
        guard let m = slot, m.isFresh(for: stationID, at: now) else { return nil }
        return m
    }

    /// The moment a rebuilt detail builds its first data around, so the strip's
    /// `take` finds it loaded. Does not consume the slot. Nil on now: the
    /// ordinary build already covers it.
    static func pending(_ stationID: String, at now: TimeInterval = CACurrentMediaTime()) -> Date? {
        guard let m = peek(stationID, at: now), !m.live else { return nil }
        return m.time
    }

    static func take(_ stationID: String, at now: TimeInterval) -> Moment? {
        defer { slot = nil }
        guard let m = peek(stationID, at: now) else { return nil }
        if m.page != nil { pageSlot = m }
        return m
    }

    static func takePage(_ stationID: String, at now: TimeInterval = CACurrentMediaTime()) -> Moment? {
        defer {
            if slot?.stationID == stationID { slot?.page = nil }
            if pageSlot?.stationID == stationID { pageSlot = nil }
        }
        if let m = peek(stationID, at: now), m.page != nil { return m }
        guard let m = pageSlot, m.isFresh(for: stationID, at: now) else { return nil }
        return m
    }
}

extension UIView {
    /// Whether a text field in this view has the cursor.
    var isEditingText: Bool { (isFirstResponder && self is UITextInput) || subviews.contains(where: \.isEditingText) }
}

struct TimelineScrubber: UIViewRepresentable {
    let data: TimelineData
    let geo: TimelineGeo
    let imperial: Bool
    let speedUnit: String
    let now: Date
    var floodDeg: Double? = nil
    var ebbDeg: Double? = nil
    @Binding var scrubTime: Date
    /// The lead in words — "Rising 2.3 feet" — for the strip's spoken value.
    var spokenLead = ""
    /// Bumped with every selection set for the strip rather than by it: the only way a host moves the strip.
    var jumpToken = 0
    /// The store's is-it-safe-to-move-the-left-edge signal (`ScrollGate`).
    /// Nil on a fixed window (the online gate), where nothing slides.
    var scrollGate: ScrollGate? = nil
    /// A tap on the day row's DATE — the one label on the strip that names a
    /// day rather than a moment on it — opens the week picker.
    var onPickDate: () -> Void = {}
    /// The strip was pressed and held; its moment is already on the centerline. Nil where the
    /// host has nothing to open — a list card's strip — and then the strip carries neither the
    /// press recognizer nor the matching VoiceOver action.
    var onLongPress: (() -> Void)? = nil
    /// VoiceOver's stand-in for the press: the host both parks the moment and opens its sheet.
    /// Nil wherever `onLongPress` is.
    var onAlertAction: (() -> Void)? = nil
    /// The detail's station. Nil on a list card, which neither follows the
    /// Duo's hinge nor hands its moment across a fold.
    var stationID: String? = nil
    var foldPage: FoldHandoff.Page? = nil
    /// The resting pills' frames in the strip's viewport; empty while they are hidden and inert.
    var restingPills: [CGRect] = []
    /// The moments of the station's alerts, marked on the canvas.
    var alertMoments: [AlertMoment] = []
    /// Sunrise and sunset are drawn, and so are stops (`TimelineData.stops`).
    var showsSun = true
    var live: LiveDrawing? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// The tiles worth having mounted for this offset: the visible ones plus
    /// one each side, so a pan never reaches an unmounted tile before the
    /// next remount lands.
    static func mountedTiles(offset: CGFloat, viewport: CGFloat, total: CGFloat) -> Range<Int> {
        let count = max(Int((total / TimelineCanvas.tileWidth).rounded(.up)), 1)
        guard viewport > 0 else { return 0..<0 }
        let lo = max(Int(((offset - TimelineCanvas.tileWidth) / TimelineCanvas.tileWidth).rounded(.down)), 0)
        let hi = min(Int(((offset + viewport + TimelineCanvas.tileWidth) / TimelineCanvas.tileWidth).rounded(.up)), count)
        return lo..<max(hi, lo)
    }

    /// The scroll view's bounds are zero in makeUIView and updateUIView is
    /// not re-invoked by layout, so "center now under the centerline" can't
    /// live there: it would wait for the next state change (the first magnet
    /// settle), leaving the first view uncentered and the first scrub's
    /// readout frozen (build-7 riding-dot bug). Centering runs at layout
    /// time instead — the first moment the real width exists.
    final class ScrubScrollView: UIScrollView {
        var onLayout: (() -> Void)?
        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            accessibilityTraits = .adjustable
        }
        required init?(coder: NSCoder) { fatalError("not from a nib") }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            if event?.type == .touches {
                ScrubTrace.record("hit point=\(point) target=\(String(describing: hit))", self)
            }
            return hit
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
        /// The strip is one adjustable VoiceOver control (spec § 15): the
        /// canvas's labels are decoration, not focus stops.
        private var scrubber: Coordinator? { delegate as? Coordinator }
        override func accessibilityIncrement() { scrubber?.step(self, by: Timeline.accessibilityStep) }
        override func accessibilityDecrement() { scrubber?.step(self, by: -Timeline.accessibilityStep) }

        /// A detail's strip answers a keyboard's Left and Right (spec § 15) by holding first responder
        /// while no text field does. The strip is chronological in every language, so they never mirror.
        var takesArrowKeys = false {
            didSet { if takesArrowKeys != oldValue { claimKeys() } }
        }
        private var editingEnded: NSObjectProtocol?

        override var canBecomeFirstResponder: Bool { takesArrowKeys }
        override var keyCommands: [UIKeyCommand]? {
            guard takesArrowKeys else { return nil }
            return [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow].map {
                let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(arrowKey))
                // The iPad and Mac focus system takes the arrows first otherwise.
                command.wantsPriorityOverSystemBehavior = true
                command.allowsAutomaticMirroring = false
                return command
            }
        }
        @objc private func arrowKey(_ command: UIKeyCommand) {
            scrubber?.step(self, by: command.input == UIKeyCommand.inputLeftArrow
                           ? -Timeline.accessibilityStep : Timeline.accessibilityStep)
        }
        /// Under a sheet the arrows belong to the sheet.
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(arrowKey) { return window?.rootViewController?.presentedViewController == nil }
            return super.canPerformAction(action, withSender: sender)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let editingEnded { NotificationCenter.default.removeObserver(editingEnded) }
            editingEnded = nil
            guard window != nil else { return }
            editingEnded = NotificationCenter.default.addObserver(
                forName: UITextField.textDidEndEditingNotification, object: nil, queue: .main
            ) { [weak self] _ in
                // After the field has let go, and only if no other field took over.
                Task { @MainActor [weak self] in self?.claimKeys() }
            }
            claimKeys()
        }
        private func claimKeys() {
            guard takesArrowKeys, !isFirstResponder, let window, !window.isEditingText else { return }
            becomeFirstResponder()
        }
    }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = ScrubScrollView()
        sv.showsHorizontalScrollIndicator = false
        sv.alwaysBounceVertical = false
        // A loaded edge is a hard stop, so the reading never runs past the data.
        sv.bounces = false
        sv.alwaysBounceHorizontal = false
        sv.contentInsetAdjustmentBehavior = .never
        // The strip's SwiftUI mask clips instead, so it can reach into a trailing bleed.
        sv.clipsToBounds = false
        sv.delegate = context.coordinator
        sv.takesArrowKeys = stationID != nil
        // Holding first responder would otherwise add UIKit's own paging and Home/End scrolling.
        sv.allowsKeyboardScrolling = false
        // Nothing mounted until the first update with a real width — the
        // opening data can already span two chunks, and mounting every tile
        // of it would allocate their textures for one throwaway frame.
        let host = UIHostingController(rootView: canvas(tiles: 0..<0))
        host.view.backgroundColor = .clear
        // The canvas only draws; the scroll view owns pan, tap, and press recognition.
        host.view.isUserInteractionEnabled = false
        host.view.frame = CGRect(x: 0, y: 0, width: data.totalWidth, height: geo.height)
        sv.addSubview(host.view)
        sv.contentSize = CGSize(width: data.totalWidth, height: geo.height)
        context.coordinator.host = host
        context.coordinator.syncPress(sv)
        // The iOS 27.1 SDK's UIKit, the first with `UIHingeInteraction`. CI builds
        // with an older Xcode, where the type does not exist to name.
        #if canImport(UIKit, _version: 9127.0.85)
        if #available(iOS 27.1, *), stationID != nil {
            sv.addInteraction(UIHingeInteraction { [weak coordinator = context.coordinator] _, update in
                guard let hinge = update.hinge,
                      hinge.status == .closed || hinge.status == .partiallyOpen || hinge.status == .fullyOpen
                else { return }
                coordinator?.hingeDidChange(closed: hinge.status == .closed,
                                            fullyOpen: hinge.status == .fullyOpen,
                                            angle: Double(hinge.angle))
            })
        }
        #endif
        sv.onLayout = { [weak sv, coordinator = context.coordinator] in
            guard let sv else { return }
            coordinator.layoutDidRun(sv)
        }
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        updateUIView(sv, coordinator: context.coordinator)
    }

    func updateUIView(_ sv: UIScrollView, coordinator co: Coordinator) {
        co.updatingView = true
        defer { co.updatingView = false }
        ScrubTrace.record("update requested=\(scrubTime.timeIntervalSince1970) jump=\(jumpToken)", sv)
        let previousStart = co.parent.data.start
        co.parent = self
        co.syncPress(sv)
        // Rendered from the CURRENT offset; when a branch below moves the
        // offset, the scroll callback it fires refreshes again from the
        // final position.
        co.refreshCanvas(sv)
        guard sv.bounds.width > 0 else { return }
        co.syncEndInset(sv)
        // Read against the old origin, before a new window can move it.
        let held = previousStart.addingTimeInterval(Double((sv.contentOffset.x + sv.bounds.width / 2) / Timeline.pph) * 3600)
        // The window's width is a constant 228h for every anchor (the 48h
        // back-pad is unconditional, #67 item 1) — an anchor pick alone can no
        // longer change `totalWidth`. The guard below still earns its keep for
        // whatever DOES change it: the host frame and `contentSize` were set
        // once in `makeUIView` and never again, so a canvas that grew or
        // shrank without a resize here lays itself out CENTRED inside the
        // stale host view — off from where the offset arithmetic below assumes
        // the window starts — and the viewport can land on empty space. A
        // blank strip under a perfectly correct readout, which is exactly what
        // shipping this fix's first attempt produced (back when an anchor pick
        // was still the trigger).
        //
        // Resize BEFORE the offset: the offset is set against these bounds, and
        // shrinking `contentSize` afterwards lets UIKit clamp it out from under
        // us.
        co.resizeCanvas(sv, width: data.totalWidth, height: geo.height)
        guard co.didInitialCenter else {
            co.publishCenter(sv)
            co.centerIfNeeded(sv)
            return
        }
        // A moved left edge moves every x; keep the reader's instant under the line so a request rides from it.
        if previousStart != data.start {
            sv.contentOffset = CGPoint(x: data.x(held) - sv.bounds.width / 2, y: 0)
        }
        co.publishCenter(sv)
        if co.seenJump != jumpToken {
            co.seenJump = jumpToken
            ScrubTrace.record("request", sv)
            // A finger still down keeps control; the request waits for it to lift.
            if sv.isDragging { co.pendingTarget = scrubTime } else { co.move(sv, to: scrubTime) }
            return
        }
        // A window rebuilt under a quiet strip can leave the offset off the selection.
        let selected = co.deferredSelection ?? scrubTime
        let desired = data.x(selected) - sv.bounds.width / 2
        if abs(desired - sv.contentOffset.x) > 1, !sv.isDragging, !sv.isDecelerating,
           !co.magneting, !co.nudging {
            ScrubTrace.record("resync desired=\(desired)", sv)
            co.move(sv, to: selected, ride: false)
        }
    }

    private func canvas(tiles: Range<Int>?) -> TimelineCanvas {
        TimelineCanvas(data: data, geo: geo, imperial: imperial, speedUnit: speedUnit,
                       now: now,
                       floodDeg: floodDeg, ebbDeg: ebbDeg, showsSunMarks: showsSun, tileRange: tiles, live: live)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: TimelineScrubber
        private let isReduceMotionEnabled: @MainActor () -> Bool
        // With UIKit animations disabled, a scroll completes without sending its animation-end callback.
        private var landsInstantly: Bool { isReduceMotionEnabled() || uiTestQuiet }
        var host: UIHostingController<TimelineCanvas>?
        var didInitialCenter = false
        var seenJump = 0
        /// A request that arrived under a finger, taken when the finger lifts.
        var pendingTarget: Date?
        /// A person's scroll that has not settled yet: only it earns the magnet.
        var dragSettling = false
        /// Counts every interruption, so a deferred write can tell it was overtaken.
        var moves = 0
        /// Layout and view updates must honor a selection waiting to reach SwiftUI.
        var deferredSelection: Date?
        private(set) weak var tapRecognizer: UITapGestureRecognizer?
        /// Present only while the host has something to alert on (`onLongPress`).
        private(set) var pressRecognizer: UILongPressGestureRecognizer?
        var magneting = false
        /// An opening, hinge follow, or ride is driving the reading toward a destination already chosen.
        var nudging = false
        var introDisplayLink: CADisplayLink?
        var introStartedAt: CFTimeInterval?
        var introRange: (start: Date, destination: Date)?
        weak var introScrollView: UIScrollView?
        private var lastHingeState: (closed: Bool, fullyOpen: Bool, angle: Double)?
        /// The Duo is opening under this strip: the moment it lands on, and
        /// how far the hinge has come.
        struct HingeFollow {
            let moment: Date
            let live: Bool
            /// `Timeline.hingeLead`, shortened where the window ends first.
            let lead: TimeInterval
            var startAngle: Double?
            var progress = 0.0
            /// The hinge has opened past where this strip first saw it.
            var moved = false
            var shown: Date
            var lastUpdate: TimeInterval
            var lastFrame: TimeInterval?
        }
        var hingeFollow: HingeFollow?
        var hingeDisplayLink: CADisplayLink?
        weak var hingeScrollView: UIScrollView?
        /// Where the animated scroll — the magnet's snap or a ride — is
        /// headed; parked on exactly when the animation ends.
        var magnetTarget: Date?
        /// The viewport width the offset was last computed against (#280).
        var laidOutWidth: CGFloat = 0
        /// A width change is re-anchoring the offset to `scrubTime`; the
        /// scroll callback it fires must not write `scrubTime` back from
        /// layout.
        var reanchoring = false
        /// Applying SwiftUI's state can synchronously fire the scroll delegate,
        /// including when loaded chunks move the timeline's left edge.
        var updatingView = false
        /// Everything the drawn strip depends on — and notably NOT
        /// `scrubTime`. The canvas is the same picture at every offset: a pan
        /// moves it, it does not change it. Assigning `rootView` per scroll
        /// frame (which SwiftUI invites, since the scroll callback writes
        /// `scrubTime` and re-runs the body) re-renders every mounted tile
        /// sixty times a second for an identical result — affordable against
        /// a fixed 228h window, and the reason a multi-week one felt heavy.
        ///
        /// Keyed on the timeline's IDENTITY, never on its shape: a rebuild
        /// with a new slack threshold or a refined CHS model lands the same
        /// span and the same sample count, and only `revision` tells those
        /// apart. The geometry fields are still listed because the scale is
        /// the store's, not the data's, and can move under unchanged data.
        struct CanvasKey: Equatable {
            let revision: UInt64
            let fogEnd: Date?
            let height: CGFloat
            let tideMid: Double, tideSpan: Double, maxAbsCur: Double
            let now: Date
            let imperial: Bool, speedUnit: String
            let floodDeg: Double?, ebbDeg: Double?
            let tiles: Range<Int>
            let alertMoments: [AlertMoment]
            let showsSun: Bool
            let live: LiveDrawing?
        }
        var canvasKey: CanvasKey?

        init(_ parent: TimelineScrubber,
             isReduceMotionEnabled: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }) {
            self.parent = parent
            self.isReduceMotionEnabled = isReduceMotionEnabled
        }

        func resizeCanvas(_ sv: UIScrollView, width: CGFloat, height: CGFloat) {
            guard abs(sv.contentSize.width - width) > 0.5 || abs(sv.contentSize.height - height) > 0.5 else { return }
            host?.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
            sv.contentSize = CGSize(width: width, height: height)
        }

        /// Re-host the canvas only when what it draws has actually changed:
        /// new data, a new scale, or a pan that reached different tiles.
        func refreshCanvas(_ sv: UIScrollView) {
            let data = parent.data, geo = parent.geo
            let tiles = TimelineScrubber.mountedTiles(offset: sv.contentOffset.x,
                                                      viewport: sv.bounds.width,
                                                      total: data.totalWidth)
            let key = CanvasKey(revision: data.revision, fogEnd: data.fogEnd,
                                height: geo.height, tideMid: geo.tideMid,
                                tideSpan: geo.tideSpan, maxAbsCur: geo.maxAbsCur,
                                now: parent.now, imperial: parent.imperial,
                                speedUnit: parent.speedUnit,
                                floodDeg: parent.floodDeg, ebbDeg: parent.ebbDeg,
                                tiles: tiles, alertMoments: parent.alertMoments, showsSun: parent.showsSun,
                                live: parent.live)
            guard key != canvasKey else { return }
            canvasKey = key
            host?.rootView = TimelineCanvas(data: data, geo: geo,
                                            imperial: parent.imperial, speedUnit: parent.speedUnit,
                                            now: parent.now, alertMoments: parent.alertMoments,
                                            floodDeg: parent.floodDeg, ebbDeg: parent.ebbDeg,
                                            showsSunMarks: parent.showsSun, tileRange: tiles, live: parent.live)
        }

        /// Tell the store whether the offset may be rewritten right now.
        /// An offset write is how UIKit cancels a deceleration, so the store
        /// holds any left-edge chunk swap until this reads quiet.
        func syncGate(_ sv: UIScrollView) {
            parent.scrollGate?.isQuiet = !sv.isDragging && !sv.isDecelerating && !magneting && !nudging
        }

        /// Every `layoutSubviews`: the one-shot opening centre, then the
        /// width check that keeps the same time under the centerline.
        func layoutDidRun(_ sv: UIScrollView) {
            syncEndInset(sv)
            centerIfNeeded(sv)
            reanchorIfResized(sv)
            publishCenter(sv)
            // The viewport's width arrives HERE and nowhere else. `updateUIView`
            // runs first with zero bounds, where `mountedTiles` can only answer
            // "none", and a strip that then never scrolls — a picked week that
            // lands on the offset it already had — would keep that empty canvas:
            // a scroll view of the right size hosting nothing, which is a blank
            // chart under a correct readout. Cheap to repeat, since it returns
            // on an unchanged key.
            refreshCanvas(sv)
        }

        /// Rotation (iPad portrait ↔ landscape, Stage Manager) keeps
        /// `contentOffset.x` while `bounds.width` changes, so the time under
        /// the centerline — `contentOffset.x + width / 2` — drifts by half
        /// the width change and the curve disagrees with the readout until
        /// the next state change (#280). No scroll callback fires for a pure
        /// bounds change and SwiftUI does not re-run `updateUIView` for
        /// layout, so this is the only place that can notice. Re-anchor the
        /// offset to `scrubTime` unanimated, cancelling a magnet or fling in
        /// flight. The opening slide is left alone: it recomputes its offset
        /// from the live width every frame.
        func reanchorIfResized(_ sv: UIScrollView) {
            let width = sv.bounds.width
            defer { laidOutWidth = width }
            guard didInitialCenter, width > 0, abs(width - laidOutWidth) > 0.5, !nudging else { return }
            ScrubTrace.record("reanchor", sv)
            if sv.isDecelerating || magneting {
                sv.setContentOffset(sv.contentOffset, animated: false)
                cancelMagnet()
            }
            reanchoring = true
            sv.contentOffset = CGPoint(x: parent.data.x(deferredSelection ?? parent.scrubTime) - width / 2, y: 0)
            reanchoring = false
        }

        /// The time actually under the centerline, as the strip's
        /// accessibility value. The lead readout carries `scrubTime`; this is
        /// the only signal a UI test has for whether the curve agrees with it.
        func publishCenter(_ sv: UIScrollView) {
            guard sv.bounds.width > 0 else { return }
            let t = centerTime(sv)
            sv.accessibilityLabel = parent.geo.hasTide
                ? String(localized: "Tide timeline", comment: "VoiceOver label for the interactive tide chart.")
                : String(localized: "Current timeline", comment: "VoiceOver label for the interactive current chart.")
            sv.accessibilityValue = [parent.spokenLead, spokenWhen(t, parent.data.tz)]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            sv.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: String(localized: "Next event", comment: "VoiceOver chart action.")) { [weak self, weak sv] _ in
                    guard let self, let sv else { return false }
                    let after = self.parent.scrubTime.addingTimeInterval(1)
                    return self.jump(sv, to: self.parent.data.stops(showingSun: self.parent.showsSun).first { $0 > after })
                },
                UIAccessibilityCustomAction(name: String(localized: "Previous event", comment: "VoiceOver chart action.")) { [weak self, weak sv] _ in
                    guard let self, let sv else { return false }
                    let before = self.parent.scrubTime.addingTimeInterval(-1)
                    return self.jump(sv, to: self.parent.data.stops(showingSun: self.parent.showsSun).last { $0 < before })
                },
            ]
            // The press and hold, as an action. A sighted press turns the line under the strip
            // and leaves the tap to the user; VoiceOver has nothing to go and find, so the host
            // opens the sheet for the centerline moment in the same step (docs/alerts.md §7.1).
            if let onAlertAction = parent.onAlertAction, !parent.data.isAtFogEnd(t) {
                sv.accessibilityCustomActions?.append(
                    UIAccessibilityCustomAction(name: String(localized: "Set an alert", comment: "VoiceOver chart action.")) { [weak self, weak sv] _ in
                        guard let self, let sv else { return false }
                        guard !self.parent.data.isAtFogEnd(self.centerTime(sv)) else { return false }
                        onAlertAction(); return true
                    })
            }
        }

        /// A VoiceOver increment: five minutes, landed directly.
        func step(_ sv: UIScrollView, by seconds: TimeInterval) {
            move(sv, to: parent.scrubTime.addingTimeInterval(seconds), ride: false)
        }
        private func jump(_ sv: UIScrollView, to target: Date?) -> Bool {
            guard let target else { return false }
            move(sv, to: target, ride: false)
            return true
        }

        /// Write the selection; SwiftUI state cannot change inside a view update, so that write waits.
        func select(_ t: Date) {
            guard t != parent.scrubTime else { return }
            guard !updatingView else { return selectLater(t) }
            parent.scrubTime = t
        }

        /// A deferred write must not land over a move or drag that came after it.
        func selectLater(_ t: Date) {
            let generation = moves
            deferredSelection = t
            Task { @MainActor [weak self] in
                guard let self, self.moves == generation, self.deferredSelection == t else { return }
                self.deferredSelection = nil
                self.select(t)
            }
        }

        func syncEndInset(_ sv: UIScrollView) {
            let inset = parent.data.fogEnd == parent.data.end ? sv.bounds.width / 2 : 0
            guard sv.contentInset.right != inset else { return }
            let wasReanchoring = reanchoring
            reanchoring = true
            sv.contentInset.right = inset
            reanchoring = wasReanchoring
        }

        private func maxOffset(_ sv: UIScrollView) -> CGFloat {
            max(parent.data.totalWidth - sv.bounds.width + sv.contentInset.right, 0)
        }

        private func centerTime(_ sv: UIScrollView) -> Date {
            if parent.data.fogEnd == parent.data.end, sv.contentOffset.x >= maxOffset(sv) {
                return parent.data.end
            }
            return parent.data.time(atX: sv.contentOffset.x + sv.bounds.width / 2)
        }

        /// The reachable offset nearest `target`, and the instant actually under the centerline there.
        func reach(_ sv: UIScrollView, _ target: Date) -> (offset: CGFloat, time: Date) {
            if parent.data.fogEnd == parent.data.end, parent.data.isAtFogEnd(target) {
                return (maxOffset(sv), parent.data.end)
            }
            let ideal = parent.data.x(target) - sv.bounds.width / 2
            let offset = min(max(ideal, 0), maxOffset(sv))
            return (offset, abs(ideal - offset) < 0.5 ? target : parent.data.time(atX: offset + sv.bounds.width / 2))
        }

        /// The newest request wins, so whatever the strip was doing stops first.
        func halt(_ sv: UIScrollView) {
            moves += 1
            deferredSelection = nil
            stopIntro()
            cancelMagnet()
            pendingTarget = nil
            dragSettling = false
            sv.setContentOffset(sv.contentOffset, animated: false)
        }

        /// Every move made for code rather than a finger; a week of curve in a 0.3 s ride is a smear, so far travel lands directly.
        func move(_ sv: UIScrollView, to target: Date, ride: Bool = true) {
            halt(sv)
            let (offset, landing) = reach(sv, target)
            let maxOffset = maxOffset(sv)
            let from = sv.contentOffset.x
            let travel = abs(offset - from)
            // From off the new data there is nothing to ride through.
            let onData = from >= -0.5 && from <= maxOffset + 0.5
            if !ride || landsInstantly || !onData || travel < 0.5
                || travel > CGFloat(Timeline.snapJumpHours) * Timeline.pph {
                sv.contentOffset = CGPoint(x: offset, y: 0)
                select(landing)
            } else {
                magneting = true
                // Scroll feedback must not cancel the ride before its destination lands.
                nudging = true
                magnetTarget = landing
                sv.setContentOffset(CGPoint(x: offset, y: 0), animated: true)
            }
            syncGate(sv)
        }

        /// One-shot initial centering, at the first layout with a real width
        /// (also reachable from updateUIView, whichever lands first). After
        /// this, scrollViewDidScroll drives scrubTime — including the very
        /// first drag.
        ///
        /// The four detail views initialize at `Timeline.introStart`; that
        /// exact opening state slides to now. Any other state (for example a
        /// picked week after an online timeline reload) centres without an
        /// intro. Reduce Motion likewise lands directly on now.
        func centerIfNeeded(_ sv: UIScrollView, animated: Bool = true) {
            guard !didInitialCenter, sv.bounds.width > 0 else { return }
            let shouldAnimate = animated && !landsInstantly
            defer { didInitialCenter = true }
            ScrubTrace.record("center", sv)
            seenJump = parent.jumpToken
            // Rebuilt by a fold: come back on the moment the strip was folded on,
            // not on now. The detail built its data around it (`FoldHandoff.pending`).
            if let id = parent.stationID, let fold = FoldHandoff.take(id, at: CACurrentMediaTime()) {
                let moment = fold.live ? parent.now : fold.time
                if moment >= parent.data.start, moment <= parent.data.end {
                    laidOutWidth = sv.bounds.width
                    if fold.closing || !shouldAnimate {
                        sv.contentOffset = CGPoint(x: parent.data.x(moment) - sv.bounds.width / 2, y: 0)
                        Task { @MainActor [weak self] in self?.parent.scrubTime = moment }
                    } else {
                        startHingeFollow(sv, moment: moment, live: fold.live)
                    }
                    return
                }
            }
            let start = parent.scrubTime
            let isIntro = abs(start.timeIntervalSince(Timeline.introStart(for: parent.now))) < 2
            let destination = isIntro ? parent.now : start
            if parent.data.isAtFogEnd(destination) {
                sv.contentOffset = CGPoint(x: maxOffset(sv), y: 0)
                laidOutWidth = sv.bounds.width
                selectLater(parent.data.end)
                return
            }
            let startX = parent.data.x(start) - sv.bounds.width / 2
            let destinationX = parent.data.x(destination) - sv.bounds.width / 2

            // Offset assignment can call the delegate synchronously. Keep
            // `didInitialCenter` false through both opening offsets, including
            // the instant landing, so layout never mutates SwiftUI state.
            sv.contentOffset = CGPoint(x: isIntro ? startX : destinationX, y: 0)
            laidOutWidth = sv.bounds.width
            guard isIntro else { return }
            guard shouldAnimate else {
                sv.contentOffset = CGPoint(x: destinationX, y: 0)
                selectLater(destination)
                return
            }

            nudging = true
            parent.scrollGate?.isQuiet = false
            introScrollView = sv
            introRange = (start, destination)
            let link = CADisplayLink(target: self, selector: #selector(advanceIntro))
            introDisplayLink = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func advanceIntro(_ link: CADisplayLink) {
            guard let sv = introScrollView, let range = introRange else {
                stopIntro()
                return
            }
            if introStartedAt == nil { introStartedAt = link.timestamp }
            let elapsed = link.timestamp - (introStartedAt ?? link.timestamp)
            let time = Timeline.introTime(from: range.start, to: range.destination,
                                          elapsed: elapsed)
            sv.contentOffset = CGPoint(x: parent.data.x(time) - sv.bounds.width / 2, y: 0)
            if elapsed >= Timeline.introDuration {
                select(range.destination)
                stopIntro()
                parent.scrollGate?.isQuiet = true
            }
        }

        /// Stops the hinge follow too: anything that interrupts one opening
        /// animation interrupts the other.
        func stopIntro() {
            introDisplayLink?.invalidate()
            introDisplayLink = nil
            introStartedAt = nil
            introRange = nil
            introScrollView = nil
            hingeDisplayLink?.invalidate()
            hingeDisplayLink = nil
            hingeFollow = nil
            hingeScrollView = nil
            nudging = false
        }

        /// A hinge change on the outgoing strip saves its moment. The rebuilt strip follows the hinge.
        func hingeDidChange(closed: Bool, fullyOpen: Bool, angle: Double) {
            guard let id = parent.stationID else { return }
            let state = (closed: closed, fullyOpen: fullyOpen, angle: angle)
            let previous = lastHingeState
            lastHingeState = state
            let t = CACurrentMediaTime()
            if var f = hingeFollow {
                let start = f.startAngle ?? angle
                f.startAngle = start
                // Never backwards: a settled follow stays settled.
                let progress = fullyOpen ? 1 : max(f.progress, Timeline.hingeProgress(angle: angle, from: start))
                f.moved = f.moved || progress > f.progress
                f.progress = progress
                f.lastUpdate = t
                hingeFollow = f
            }
            // UIKit sends an initial snapshot on attachment, before any hinge movement.
            guard didInitialCenter, let previous, previous != state, !fullyOpen else { return }
            FoldHandoff.slot = .init(stationID: id,
                                     time: hingeFollow?.moment ?? parent.scrubTime,
                                     live: hingeFollow?.live ?? !scrubbedAway(parent.scrubTime, from: parent.now),
                                     closing: closed, at: t, page: parent.foldPage)
        }

        private func startHingeFollow(_ sv: UIScrollView, moment: Date, live: Bool) {
            let room = parent.data.end.timeIntervalSince(moment) - Timeline.centerPad * 3600
            let lead = max(0, min(Timeline.hingeLead, room))
            let shown = moment.addingTimeInterval(lead)
            hingeFollow = HingeFollow(moment: moment, live: live, lead: lead,
                                      shown: shown, lastUpdate: CACurrentMediaTime())
            sv.contentOffset = CGPoint(x: parent.data.x(shown) - sv.bounds.width / 2, y: 0)
            nudging = true
            parent.scrollGate?.isQuiet = false
            hingeScrollView = sv
            let link = CADisplayLink(target: self, selector: #selector(advanceHinge))
            hingeDisplayLink = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func advanceHinge(_ link: CADisplayLink) {
            guard let sv = hingeScrollView, var f = hingeFollow else {
                stopIntro()
                return
            }
            if Timeline.hingeSettled(moved: f.moved, idle: link.timestamp - f.lastUpdate) { f.progress = 1 }
            let target = f.moment.addingTimeInterval(f.lead * (1 - f.progress))
            // Eased toward the hinge, not set from it: updates arrive at about
            // 30 Hz, and the simulator's fold control jumps between postures.
            let dt = f.lastFrame.map { link.timestamp - $0 } ?? 0
            f.lastFrame = link.timestamp
            f.shown = f.shown.addingTimeInterval(target.timeIntervalSince(f.shown) * (1 - exp(-dt / 0.1)))
            hingeFollow = f
            guard f.progress >= 1, abs(f.shown.timeIntervalSince(f.moment)) < 60 else {
                sv.contentOffset = CGPoint(x: parent.data.x(f.shown) - sv.bounds.width / 2, y: 0)
                return
            }
            sv.contentOffset = CGPoint(x: parent.data.x(f.moment) - sv.bounds.width / 2, y: 0)
            parent.scrubTime = f.moment
            stopIntro()
            parent.scrollGate?.isQuiet = true
        }

        func scrollViewDidScroll(_ sv: UIScrollView) {
            ScrubTrace.record("scroll", sv)
            publishCenter(sv)
            refreshCanvas(sv)
            guard sv.bounds.width > 0, didInitialCenter, !reanchoring, !updatingView else { return }
            select(centerTime(sv))
        }
        /// A touch during the opening, a ride, or a settle leaves the strip where the user grabbed it.
        func scrollViewWillBeginDragging(_ sv: UIScrollView) {
            ScrubTrace.record("pan-began", sv)
            moves += 1
            deferredSelection = nil
            stopIntro()
            cancelMagnet()
            dragSettling = true
            parent.scrollGate?.isQuiet = false
        }
        /// A request that waited for the finger takes the place of momentum.
        func scrollViewWillEndDragging(_ sv: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            if pendingTarget != nil { targetContentOffset.pointee = sv.contentOffset }
        }
        func scrollViewDidEndDragging(_ sv: UIScrollView, willDecelerate: Bool) {
            ScrubTrace.record("pan-ended", sv)
            if let pending = pendingTarget {
                move(sv, to: pending)
            } else if !willDecelerate {
                magnet(sv)
            }
            syncGate(sv)
        }
        func scrollViewDidEndDecelerating(_ sv: UIScrollView) {
            ScrubTrace.record("deceleration-ended", sv)
            magnet(sv)
            syncGate(sv)
        }
        /// An external scrub interrupted the animated settle; drop its
        /// target so a late `didEndScrollingAnimation` cannot park on it.
        func cancelMagnet() {
            magneting = false
            magnetTarget = nil
        }
        func scrollViewDidEndScrollingAnimation(_ sv: UIScrollView) {
            magneting = false
            nudging = false
            // Park exactly on the stop, so readouts show the event's own time.
            if let t = magnetTarget {
                magnetTarget = nil
                select(t)
            }
            syncGate(sv)
        }

        /// A tap: the date opens the picker, everything else on the strip
        /// brings its own moment to the centerline. Dragging is still how you
        /// read the curve; this is how you get across a day of it.
        @objc func handleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? UIScrollView, sv.bounds.width > 0 else { return }
            // The scroll view's own coordinate space IS the content's, so this
            // x is a strip x and this y a canvas y.
            tap(sv, at: g.location(in: sv))
        }

        /// The pills draw over the strip but cannot keep a touch from its recognizers, so a tap or press on one would also act on the strip.
        func pillOwns(_ p: CGPoint, in sv: UIScrollView) -> Bool {
            let viewport = CGPoint(x: p.x - sv.contentOffset.x, y: p.y - sv.contentOffset.y)
            return parent.restingPills.contains { $0.contains(viewport) }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let sv = g.view as? UIScrollView else { return true }
            return !pillOwns(touch.location(in: sv), in: sv)
        }

        /// The host's offer can arrive after the strip does, when a Canadian tide preview's model lands.
        func syncPress(_ sv: UIScrollView) {
            guard tapRecognizer == nil || (parent.onLongPress != nil) != (pressRecognizer != nil) else { return }
            // A failure requirement cannot be withdrawn, so the tap is rebuilt whenever the press comes or goes.
            for old in [tapRecognizer, pressRecognizer as UIGestureRecognizer?].compactMap({ $0 }) { sv.removeGestureRecognizer(old) }
            pressRecognizer = nil
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.delegate = self
            if parent.onLongPress != nil {
                let press = UILongPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
                press.delegate = self
                // A press held and then lifted must not also scrub; an early lift fails the press, so a tap is not delayed.
                tap.require(toFail: press)
                sv.addGestureRecognizer(press)
                pressRecognizer = press
            }
            sv.addGestureRecognizer(tap)
            tapRecognizer = tap
        }

        func tap(_ sv: UIScrollView, at p: CGPoint) {
            guard !pillOwns(p, in: sv) else { return }
            guard let target = tapTarget(x: p.x, y: p.y, showingSun: parent.showsSun) else {
                // Left running, the opening or a settle would keep writing `scrubTime` behind the picker.
                halt(sv)
                syncGate(sv)
                parent.onPickDate()
                return
            }
            move(sv, to: target)
        }

        /// A press and hold: park its moment on the centerline and tell the scaffold, whose line
        /// under the strip names it (§7.1). Instant, not the tap's animated magnet ride — a press
        /// names one moment, and a line changing under a sliding strip could not say what it was
        /// about until the slide landed. The day row belongs to the picker's tap and answers a
        /// press with nothing.
        @objc func handlePress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let sv = g.view as? UIScrollView, sv.bounds.width > 0 else { return }
            let p = g.location(in: sv)
            // The plot region only, so `tapTarget` always takes its plot branch here — the same
            // magnet the strip settles into: a press near a turn means that turn.
            guard p.y <= rowSplit, let target = tapTarget(x: p.x, y: p.y, showingSun: parent.showsSun) else { return }
            guard !parent.data.isAtFogEnd(reach(sv, target).time) else { return }
            move(sv, to: target, ride: false)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            parent.onLongPress?()
        }

        /// What a tap at this point on the strip means: the moment to bring to
        /// the centerline, or nil for the date — the one label that names a day
        /// rather than a moment, and so opens the picker.
        /// The line between the plot with its axis times (at or above) and the day row (below),
        /// from the two rows' own y's: the strip's geometry is all literal points and moves.
        private var rowSplit: CGFloat { (parent.geo.lastTimeY + parent.geo.dayY) / 2 }

        func tapTarget(x: CGFloat, y: CGFloat, showingSun: Bool) -> Date? {
            let data = parent.data
            guard y > rowSplit else {
                // The plot and its axis: the tapped moment, pulled onto a stop
                // by the same magnet a drag settles into.
                if let stop = nearest(data.stops(showingSun: showingSun), toX: x), stop.dx < Timeline.magnetPts {
                    return stop.time
                }
                return data.time(atX: x)
            }
            // With Settings hiding the sun marks, the row holds only dates.
            guard showingSun else { return nil }
            // The day row is a row of labels — each day's date where it is drawn,
            // its sun times where they fall — so a tap goes to the nearest one. A
            // sunrise is a moment on the strip and scrubs there like anything
            // else; only the date is a different question.
            let sun = nearest(data.visibleDays.flatMap { day in
                [day.sunrise, day.sunset].compactMap { $0 }
            }.filter(data.showsDayMark(at:)), toX: x)
            let date = nearest(data.visibleDays.map(data.dayLabelTime).filter(data.showsDayMark(at:)), toX: x)
            guard let sun, sun.dx < (date?.dx ?? .greatestFiniteMagnitude) else { return nil }
            return sun.time
        }

        /// The nearest of `times` to a strip x, and how far off it is.
        private func nearest(_ times: [Date], toX x: CGFloat) -> (time: Date, dx: CGFloat)? {
            var best: (time: Date, dx: CGFloat)?
            for t in times {
                let dx = abs(parent.data.x(t) - x)
                if dx < (best?.dx ?? .greatestFiniteMagnitude) { best = (t, dx) }
            }
            return best
        }

        /// After a person's scroll rests, a stop in reach takes the selection to its exact instant.
        private func magnet(_ sv: UIScrollView) {
            guard dragSettling, !magneting else { return }
            dragSettling = false
            let center = sv.contentOffset.x + sv.bounds.width / 2
            guard let target = parent.data.magnetTarget(nearX: center, showingSun: parent.showsSun) else { return }
            let (offset, landing) = reach(sv, target)
            // Already there: no animation, only the exact instant.
            if abs(offset - sv.contentOffset.x) <= 0.5 {
                select(landing)
                return
            }
            // Reduce Motion: land on the stop directly, as a tap or a pill does.
            if landsInstantly {
                move(sv, to: target, ride: false)
                return
            }
            magneting = true
            magnetTarget = landing
            sv.setContentOffset(CGPoint(x: offset, y: 0), animated: true)
        }
    }
}

// MARK: - Strip + fixed overlay (centerline, riding dots, track labels)

struct TimelineScrubStrip: View {
    let data: TimelineData
    let geo: TimelineGeo
    var imperial = true    // only read by the tide track; current-only strips omit it
    var speedUnit = "kn"   // tide-only strips draw no speed labels
    let now: Date
    var chromeInk: Color = SN.foam
    var floodDeg: Double? = nil
    var ebbDeg: Double? = nil
    @Binding var scrubTime: Date
    var onReturn: (() -> Void)? = nil
    /// Reopened while scrubbed away: the caller moves `now`, the scrub stays put.
    var onResumeScrubbedAway: () -> Void = {}
    /// The lead in words, for the strip's spoken value (spec § 15).
    var spokenLead = ""
    /// The next significant event from the scrub, and the scrub to it.
    var commentary: CommentaryContent? = nil
    /// The commentary's ink when its stop is a warning.
    var commentaryTint: Color? = nil
    var onCommentary: () -> Void = {}
    /// Infinite-strip plumbing, nil on a fixed window: the store's scroll
    /// gate, and the viewport width the scale governor fits against.
    var scrollGate: ScrollGate? = nil
    var onViewportWidth: ((CGFloat) -> Void)? = nil
    /// Bumped by the detail when it moves the selection itself.
    var moveRequests = 0
    /// Live gauge levels over the tide; the riding dot reads them while the selection is on one.
    var live: LiveDrawing? = nil
    @Environment(\.openWeekPicker) private var openWeekPicker
    @Environment(\.stripTrailingBleed) private var trailingBleed
    @Environment(\.stripStationID) private var stationID
    @Environment(\.stripFoldPage) private var foldPage
    @Environment(\.stripAlertMoments) private var alertMoments
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stripPressed) private var stripPressed
    @Environment(\.stripIsPressed) private var pressed
    @Environment(\.stripAlertAction) private var stripAlertAction
    @Environment(\.stripMoveRequests) private var hostMoves
    @Environment(\.stripIsSettled) private var settled
    @AppStorage(AppGroup.skyBodiesKey, store: AppGroup.defaults) private var showsSkyBodies = true
    @State private var jumpToken = 0
    @State private var commentaryFrame: CGRect?
    @State private var nowFrame: CGRect?

    var body: some View {
        TimelineScrubber(data: data, geo: geo, imperial: imperial, speedUnit: speedUnit,
                         now: now,
                         floodDeg: floodDeg, ebbDeg: ebbDeg, scrubTime: $scrubTime,
                         spokenLead: spokenLead,
                         jumpToken: jumpToken &+ hostMoves &+ moveRequests, scrollGate: scrollGate,
                         onPickDate: openWeekPicker, onLongPress: stripPressed,
                         onAlertAction: stripAlertAction,
                         stationID: stationID,
                         foldPage: foldPage,
                         restingPills: restingPills, alertMoments: alertMoments,
                         showsSun: showsSkyBodies, live: frontedLive)
            .frame(height: geo.height)
            // Stretched, not widened: the scroll view keeps its bounds, so the
            // centerline stays at the visible center while the drawing runs
            // on under the iPhone Duo's status rail.
            .mask { Rectangle().padding(.trailing, -trailingBleed) }
            // `onGeometryChange`, not a GeometryReader's `onChange(initial:)`:
            // the latter reports the first width from inside the update pass,
            // and writing the caller's state there is "Modifying state during
            // view update" — which SwiftUI calls undefined behavior and which
            // showed up in the result bundles as a runtime warning. This API
            // exists to hand geometry back without that.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                onViewportWidth?(width)
            }
            .overlay { overlay }
            .overlay(alignment: .top) { chromeRow }
            .coordinateSpace(.named(Self.space))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("timeline-strip")
            .tourAnchor(.stars)
            .id(TourCoach.Step.stars)
            // The page outlives a trip to the background, so `now` is stale on reopen.
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                if scrubbedAway(scrubTime, from: now) {
                    onResumeScrubbedAway()
                } else {
                    jumpToken += 1
                    onReturn?()
                }
            }
    }

    private static let space = "timeline-strip"

    /// The live line leads while the selection is on it; elsewhere the prediction comes forward.
    private var frontedLive: LiveDrawing? {
        guard var live else { return nil }
        live.front = live.level(at: scrubTime) != nil
        return live
    }

    /// Only a settled pill takes touches, so only then does the strip stand aside for it.
    private var restingPills: [CGRect] {
        guard settled else { return [] }
        let showNow = onReturn != nil && scrubbedAway(scrubTime, from: now)
        return [commentary != nil ? commentaryFrame : nil, showNow ? nowFrame : nil].compactMap { $0 }
    }

    /// The row of glass pills between the lead and the plot: the commentary
    /// centred on the reading line, return-to-now at the edge on the side now
    /// is (scrubbed into history, now is to the right and the arrow points
    /// there; into the future, the left).
    private var chromeRow: some View {
        let past = scrubTime < now
        let showNow = onReturn != nil && scrubbedAway(scrubTime, from: now)
        let capsuleInset = (Timeline.pillTarget - 30) / 2
        return ZStack {
            Commentary(content: commentary, tint: commentaryTint,
                       ink: chromeInk) {
                jumpToken += 1
                onCommentary()
            }
            .reservesPlanetSpace(verticalInset: capsuleInset, when: settled)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { commentaryFrame = $0 }
            if showNow {
                HStack {
                    if past { Spacer(minLength: 0) }
                    nowPill(past: past)
                        .reservesPlanetSpace(verticalInset: capsuleInset, when: settled)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { nowFrame = $0 }
                    if !past { Spacer(minLength: 0) }
                }
            }
        }
        // Capped so a long commentary and the Now pill share one row at
        // accessibility sizes; the lead above carries the full-size reading.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .opacity(settled ? 1 : 0)
        .allowsHitTesting(settled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: settled)
        // The pills' 44-point semantic rows are centred on the 30-point
        // capsules the geometry places at `chromeY`.
        .padding(.top, geo.chromeY - capsuleInset)
        .padding(.horizontal, 16)
    }

    private func nowPill(past: Bool) -> some View {
        Button(action: { jumpToken += 1; onReturn?() }) {
            HStack(spacing: 4) {
                if !past { Image(systemName: "chevron.left") }
                Text("Now")
                if past { Image(systemName: "chevron.right") }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(chromeInk)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .frame(height: Timeline.pillTarget)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Activate") { jumpToken += 1; onReturn?() }
        .accessibilityLabel("Return to now")
        .accessibilityIdentifier("detail-return-now")
    }

    private var overlay: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            ZStack(alignment: .topLeading) {
                // No y-axis column: the lead reading above the strip carries
                // the unit and the turn labels carry the values. A faint
                // reading line runs from the pill row to the plot's foot —
                // the riding dot marks the scrub, the line only ties it to
                // the lead above.
                Rectangle().fill(.white.opacity(0.18))
                    .frame(width: 1, height: geo.bodyBottom - geo.padTop)
                    .position(x: w / 2, y: geo.padTop + (geo.bodyBottom - geo.padTop) / 2)
                    .opacity(settled && commentary != nil ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: settled)
                // Held: the reading line runs on through the time and day rows to the alert
                // line under the strip, which names the parked moment (docs/alerts.md §7.1).
                if pressed {
                    Rectangle().fill(.white.opacity(0.18))
                        .frame(width: 1, height: geo.height - geo.bodyBottom)
                        .position(x: w / 2, y: geo.bodyBottom + (geo.height - geo.bodyBottom) / 2)
                }
                if geo.hasTide {
                    let liveLevel = live?.level(at: scrubTime)
                    let color = liveLevel == nil ? SN.graphLine : SN.paper
                    Circle().fill(color)
                        .frame(width: 13, height: 13)
                        .shadow(color: color.opacity(0.9), radius: 4)
                        .position(x: w / 2, y: geo.tideY(liveLevel ?? data.heightAt(scrubTime)))
                }
                if geo.hasCurrent {
                    Circle().fill(.white)
                        .frame(width: 10, height: 10)
                        .shadow(color: .white.opacity(0.9), radius: 3)
                        .position(x: w / 2, y: geo.curY(data.velocityAt(scrubTime)))
                }
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - The rescale glide

/// Walks the drawn scale to the governor's target over a short beat — the
/// same display-link pattern the opening slide uses, for the same reason:
/// the strip's canvas is re-hosted on discrete values behind a
/// UIViewRepresentable, where SwiftUI's own animation cannot reach.
///
/// Retargetable mid-flight: a governor that adopts again while the glide is
/// running restarts it from wherever the scale currently is, so a fling that
/// crosses two spring weeks bends rather than jumps. Self-terminating — the
/// link invalidates itself on arrival, so an animator abandoned mid-glide
/// (its page closed) lives at most one beat longer than its store.
@MainActor final class ScaleAnimator: NSObject {
    static let duration: TimeInterval = 0.3

    private var link: CADisplayLink?
    private var from: TimelineScale?
    private var to: TimelineScale?
    private var startedAt: CFTimeInterval?
    /// Each frame's blended scale, ending exactly on the target.
    var onFrame: (@MainActor (TimelineScale) -> Void)?

    func glide(from current: TimelineScale, to target: TimelineScale) {
        from = current
        to = target
        startedAt = nil
        guard link == nil else { return }   // retarget: the running link continues
        let l = CADisplayLink(target: self, selector: #selector(tick))
        // The redraw this drives re-renders every mounted tile; 60 is smooth
        // and half the cost of letting ProMotion run it at 120.
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let from, let to else { return cancel() }
        if startedAt == nil { startedAt = link.timestamp }
        let t = (link.timestamp - (startedAt ?? link.timestamp)) / Self.duration
        onFrame?(TimelineScale.lerp(from, to, TimelineScale.eased(t)))
        if t >= 1 { cancel() }
    }

    func cancel() {
        link?.invalidate()
        link = nil
        from = nil
        to = nil
        startedAt = nil
    }
}

// Opt-in native traces travel with CI's screenshot artifacts to diagnose gesture failures.
@MainActor enum ScrubTrace {
    #if DEBUG && targetEnvironment(simulator)
    private static let path: URL? = {
        guard let i = CommandLine.arguments.firstIndex(of: "-scrubTrace"),
              CommandLine.arguments.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: CommandLine.arguments[i + 1])
    }()
    private static var lines: [String] = []
    private static var pending = false
    private static let writer = DispatchQueue(label: "scrub-trace", qos: .utility)

    static func mark(_ event: @autoclosure () -> String) {
        guard let path else { return }
        lines.append("\(Date().timeIntervalSince1970) \(event())")
        save(to: path)
    }

    private static func save(to path: URL) {
        let snapshot = lines
        writer.async {
            do {
                try snapshot.joined(separator: "\n").write(to: path, atomically: true, encoding: .utf8)
            } catch {
                print("Could not save scrub trace: \(error)")
            }
        }
    }
    #endif

    static func record(_ event: @autoclosure () -> String, _ sv: UIScrollView) {
        #if DEBUG && targetEnvironment(simulator)
        guard let path, lines.count < 2000 else { return }
        let co = sv.delegate as? TimelineScrubber.Coordinator
        var gestures: [String] = []
        var view: UIView? = sv
        while let current = view {
            gestures += (current.gestureRecognizers ?? []).map {
                "\(ObjectIdentifier(current)):\(type(of: $0))=\($0.state.rawValue)"
            }
            view = current.superview
        }
        lines.append("\(Date().timeIntervalSince1970) \(event()) view=\(ObjectIdentifier(sv)) frame=\(sv.convert(sv.bounds, to: nil)) offset=\(sv.contentOffset) size=\(sv.contentSize) enabled=\(sv.isScrollEnabled) dragging=\(sv.isDragging) decelerating=\(sv.isDecelerating) translation=\(sv.panGestureRecognizer.translation(in: sv)) time=\(co?.parent.scrubTime.timeIntervalSince1970 ?? 0) jump=\(co?.seenJump ?? -1) centered=\(co?.didInitialCenter ?? false) nudging=\(co?.nudging ?? false) magnet=\(co?.magneting ?? false) reanchoring=\(co?.reanchoring ?? false) gestures=\(gestures)")
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            record("snapshot", sv)
            pending = false
            save(to: path)
        }
        #endif
    }
}
