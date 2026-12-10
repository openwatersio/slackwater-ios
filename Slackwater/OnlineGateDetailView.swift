// Slackwater — GPL v3. The online (fit-reject) gates' detail (online-gates
// spec §2/§3): no on-device model exists for these, ever — the fetched CHS
// window is the only source of truth. Modeled on CurrentDetailView's
// post-split single-track anatomy, minus everything fit/provisional (there is
// no fast answer here, only the real published numbers or an honest why-not).
// Scrubber behavior here is specified in docs/scrubber.md: update the spec in the same change as any visible change.
import SwiftUI
import Combine
import SlackwaterKit

func onlineLeadPoint(at time: Date, speed: Double, magnitude: Double?, direction: Double?) -> CurrentPoint {
    CurrentPoint(time: time, speed: speed, magnitude: magnitude, direction: direction,
                 magnitudeIsKnown: direction == nil && (magnitude ?? 0) > 0)
}

struct OnlineGateDetailView: View {
    let gate: ChsCurrentGateInfo
    @AppStorage(speedUnitKey, store: AppGroup.defaults) private var speedUnit = "kn"
    @AppStorage(AppGroup.slackWindowSpeedKey, store: AppGroup.defaults)
    private var slackWindowSpeed = defaultSlackThresholdKn
    @ObservedObject private var net = Connectivity.shared
    @Environment(\.openChsRoute) private var openChsRoute

    @State private var live = appNow()
    @State private var scrubTime = Timeline.introStart(for: appNow())
    /// The store's block for the current `anchor` — narrower than "this
    /// gate's whole store" since #67 item 4: the disjoint blocks live on
    /// disk, and `window` is only ever the one covering where the view is
    /// parked. Re-picked via `block(covering: anchor)` on `onAppear`,
    /// `.onReceive`, and `applyAnchor`.
    @State private var window: ChsOnlineWindow?
    @State private var legacyOnlineStore: ChsOnlineStore?
    /// The local midnight the window hangs from. Only `returnToNow` and (in
    /// Plan B) the range bar move it; everything else reads it.
    @State private var anchor = Date.distantPast
    @State private var fetchState: ChsFitService.OnlineFetchState = .idle
    @State private var showDownloads = false
    /// The nearest tide-series station inside `nearbyStationRadiusKm` — the
    /// discovery fallback when this gate carries no `tideReference`. Computed
    /// once on appear; the body re-evaluates on every scrub tick.
    @State private var nearbyTide: (item: StationItem, km: Double)?
    @State private var viewportPts: CGFloat = 0
    /// The day a scrub settled against the strip's end on, while its block
    /// downloads. The week on screen stays put until it lands (`extend`).
    @State private var pendingAnchor: Date?
    @State private var pendingFetchAnchor: Date?
    @State private var failedAnchor: Date?
    /// The last day `fetchNow` actually fetched from, so a week it could not
    /// supply is never asked for again on its own.
    @State private var requestedFrom: Date?
    /// The block the Offline available card reports: today's, whatever week
    /// is on screen. Re-picked in `rebuild()`, never per body evaluation.
    @State private var reach: ChsOnlineWindow?
    /// Every stored block, merged for the printable tables: their spans, and
    /// their samples sorted and deduped by time. Re-read in `rebuild()`.
    @State private var stored: (covered: [Range<Date>], points: [CurrentPoint])?

    private var predictionEnd: Date? { ChsFitService.shared.onlinePredictionEnds[gate.id] }
    private var tz: TimeZone { gate.tz }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return calendar
    }

    /// The paired reference port, same lookup `CurrentStationRecord.pairedTide`
    /// does — this gate has no `CurrentStationRecord` of its own to hang it off.
    private var pairedTide: TideStationRecord? {
        gate.tideReference.flatMap { rid in
            if let bundled = TideStationRecord.record(id: rid) { return bundled }
            if case .fitted(let record) = ChsFitService.shared.state(rid) { return record }
            return nil
        }
    }

    /// Fetched view only when the stored window still covers the full strip
    /// (online-gates spec §3: an expired window is the honesty card's job,
    /// same as no window at all — never a chart with a dead zone in it).
    ///
    /// Stored, like the other three details, and rebuilt from the same
    /// explicit seams (`rebuild()`). It used to be computed off
    /// `window`/`anchor`/`live`, on the theory that filtering the stored
    /// series was cheap — but the body reads it through a dozen paths per
    /// evaluation, and the strip re-evaluates the body on every scroll frame,
    /// so a ~2,900-sample filter plus event detection ran a dozen times per
    /// frame (#231).
    @State private var timeline: TimelineData?

    private var displayedTimeline: TimelineData? {
        guard var timeline else { return nil }
        timeline.hasDownloadEdge = timeline.hasDownloadEdge
            || (pendingAnchor.map { $0 > anchor } == true && timeline.predictionEnd != timeline.end)
        return timeline
    }

    private func lead(_ tl: TimelineData, _ window: ChsOnlineWindow, ink: Color = .white) -> CurrentLead {
        let vector = tl.currentPoints.vector(at: scrubTime, flood: window.floodDirection, ebb: window.ebbDirection)
        let point = onlineLeadPoint(at: scrubTime, speed: tl.velocityAt(scrubTime),
                                    magnitude: vector?.magnitude, direction: vector?.direction)
        return CurrentLead(timeline: tl, scrubTime: scrubTime, now: live, point: point,
                    floodDeg: window.floodDirection, ebbDeg: window.ebbDirection,
                    speedUnit: speedUnit, tz: tz, ink: ink)
    }

    /// The unfetched card's one tap out: nearest of the 11 shipped (fittable)
    /// gates — never a derived gate, never another online gate.
    private var nearestShipped: ChsCurrentGateInfo? {
        ChsCurrentGateInfo.all.filter { !$0.isOnline }.min {
            distanceKm(lat1: gate.latitude, lon1: gate.longitude, lat2: $0.latitude, lon2: $0.longitude) <
            distanceKm(lat1: gate.latitude, lon1: gate.longitude, lat2: $1.latitude, lon2: $1.longitude)
        }
    }

    var body: some View {
        let sky = SkyState(time: scrubTime, latitude: gate.latitude, longitude: gate.longitude,
                           days: timeline?.days ?? [],
                           eclipses: timeline?.eclipses ?? [])
        // Bare gate.id as favoriteId, per PR #31 — left as-is (task-5-brief).
        ScrubDetailScaffold(name: gate.name, region: gate.region,
                            favoriteId: gate.id, tz: tz,
                            timeline: displayedTimeline,
                            entries: { tl in
                                guard let window else { return [] }
                                return scheduleEntries(tl, floodDeg: window.floodDirection,
                                                       ebbDeg: window.ebbDirection, speedUnit: speedUnit)
                            },
                            scrubTime: $scrubTime,
                            anchor: $anchor,
                            // A stored block, even one the anchor has paged off,
                            // is a week the picker can get back to; none is not.
                            canPickDate: window != nil,
                            onPickerOpen: prefetchNextBlock,
                            onPicked: { _ in pendingAnchor = nil; applyAnchor() },
                            topBackdrop: AnyView(SkyBackdrop(sky: sky)),
                            edgeDownloadNotice: displayedTimeline?.hasDownloadEdge == true ? AnyView(edgeDownloadRow) : nil,
                            printable: printable,
                            offersCalendar: false,
                            above: { EmptyView() },
                            card: { tl in
                                if let window {
                                    CurrentScrubCard(lead: lead(tl, window, ink: sky.ink), data: tl,
                                                     speedUnit: speedUnit,
                                                     now: live, floodDeg: window.floodDirection,
                                                     ebbDeg: window.ebbDirection,
                                                     sky: sky,
                                                     scrubTime: $scrubTime, onReturn: returnToNow,
                                                     onResumeScrubbedAway: { live = appNow() },
                                                     onViewportWidth: { viewportPts = $0 })
                                }
                            },
                            links: { tl, jump in
                                VStack(spacing: 12) {
                                    if pendingAnchor != nil, !tl.hasDownloadEdge || !tl.isAtFogEnd(scrubTime) {
                                        extendingCard.padding(.horizontal, -16)
                                    }
                                    // `tl`, never this view's `timeline`: that
                                    // property rebuilds the whole TimelineData
                                    // on every read, and the scaffold has
                                    // already built the one on screen.
                                    SummaryTiles(primary: window.flatMap { lead(tl, $0).nextMax },
                                                 moon: sky.illumination, at: scrubTime, sunDays: tl.days,
                                                 moonAngle: sky.moonLightAngle,
                                                 eclipse: tl.eclipses.first { $0.underway(at: scrubTime) },
                                                 solarEclipse: tl.solarEclipses.first { $0.underway(at: scrubTime) },
                                                 solarObscuration: sky.obscuration,
                                                 onJump: jump,
                                                 latitude: gate.latitude, longitude: gate.longitude)
                                    StationLinksRow(stationId: gate.id) {
                                        if let port = pairedTide {
                                            TideAtPortLink(port: port)
                                        } else if let nearby = nearbyTide {
                                            NearbyStationLink(item: nearby.item, km: nearby.km)
                                        }
                                    }
                                }
                            },
                            bottom: {
                                if let note = gate.magnitudeNote {
                                    Text("Large-tide context: \(note). This is not a prediction for this pass.")
                                        .font(.caption2)
                                        .foregroundStyle(SN.foam.opacity(0.7))
                                        .multilineTextAlignment(.center)
                                }
                                if timeline != nil, let window {
                                    provenance(window)
                                } else {
                                    if let speed = legacyOnlineStore?.blocks.lazy
                                        .compactMap({ $0.signedSpeed(at: live) }).first {
                                        VStack(spacing: 4) {
                                            Text("Now").font(.caption).foregroundStyle(SN.foam)
                                            LegacyAxisReading(speed: speed)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .center)
                                    }
                                    honestyCard
                                    nearestGateLink
                                    DetailFooter(stationID: gate.id, tz: tz) { EmptyView() }
                                }
                                stationDetails.padding(.top, 14)
                            })
            .onAppear {
                legacyOnlineStore = ChsModelStore.loadLegacyOnline(gate.id)
                ChsFitService.shared.retainOnline(gate)
                let today = todayLocal(tz)
                if anchor == .distantPast {
                    let folded = FoldHandoff.pending(gate.id)
                    anchor = FoldHandoff.peek(gate.id)?.page?.anchor
                        ?? folded.map { Timeline.reanchor(settledAt: $0, anchor: today, tz: tz) ?? today } ?? today
                }
                fetchState = ChsFitService.shared.onlineState(gate.id)
                if window == nil {
                    window = ChsModelStore.loadOnline(gate.id)?.block(covering: anchor, predictionEnd: predictionEnd)
                }
                rebuild()
                RecentsStore.shared.record(gate.id)
                if window?.covers(anchor: anchor, predictionEnd: predictionEnd) != true, net.online {
                    fetchNow(from: anchor)
                } else {
                    ChsFitService.shared.refreshOnline(gate)
                }
                if pairedTide == nil, nearbyTide == nil,
                   let n = StationItem.nearest(.tide, toLat: gate.latitude, lon: gate.longitude),
                   n.km <= nearbyStationRadiusKm {
                    nearbyTide = n
                }
            }
            // A fetch this view did not start — the picker's prefetch — has to
            // reach it. `fetchOnlineWindow` saves and bumps the stamp; that is
            // exactly the "something changed, reload" signal the list's online
            // card already reloads on (SlackwaterApp's `onlineCard`). Without
            // it the speculatively fetched block sits on disk unseen and the
            // first pick into it refetches a month the app already has, which
            // is the entire prefetch, wasted. Subscribing to the one publisher
            // rather than @ObservedObject-ing the service keeps the fit
            // queue's churn from re-rendering a scrubbing strip.
            .onReceive(ChsFitService.shared.$onlineFetchStamp) { _ in
                legacyOnlineStore = ChsModelStore.loadLegacyOnline(gate.id)
                if let pendingAnchor { landIfCovered(pendingAnchor) }
                window = ChsModelStore.loadOnline(gate.id)?.block(covering: anchor, predictionEnd: predictionEnd) ?? window
                rebuild()
            }
            .onReceive(ChsFitService.shared.$onlineStates
                .map { $0[gate.id] ?? .idle }.removeDuplicates()) { state in
                    // A completed fetch can cover today while leaving the week at the strip's edge uncovered.
                    let resumePending = onlineGateShouldResumePendingFetch(
                        from: fetchState, to: state, pendingFetchActive: pendingFetchAnchor != nil)
                    // A fetch this view did not ask for (the daily refresh)
                    // made `fetchNow` drop a week picked meanwhile; ask once.
                    let fetchPicked = fetchState == .fetching && state == .idle && !resumePending
                        && (timeline == nil || timeline?.hasDownloadEdge == true) && net.online && requestedFrom != anchor
                    fetchState = state
                    if resumePending { fetchPending() }
                    if fetchPicked { fetchNow(from: anchor) }
                }
            .sheet(isPresented: $showDownloads) { OfflineManagerView().environment(\.openChsRoute, openChsRoute) }
            .onChange(of: slackWindowSpeed) { _, _ in rebuild() }
            .onChange(of: live) { _, now in
                if let tl = timeline, tl.today != dayLocal(now, tz) { rebuild() }
            }
            .onChange(of: net.online) { _, online in
                if online {
                    if timeline == nil || timeline?.hasDownloadEdge == true { fetchNow(from: anchor) }
                    fetchPending()
                } else {
                    rebuild()
                }
            }
            // The strip ends with its window, so a scrub carried to either end
            // has nowhere left to go. Once it rests there, move the window —
            // the same rest rule the endless details settle by.
            .task(id: scrubTime) {
                guard (try? await Task.sleep(for: .milliseconds(600))) != nil,
                      let timeline,
                      let next = Timeline.edgeReanchor(settledAt: scrubTime, anchor: anchor,
                                                       viewportPts: viewportPts, tz: tz)
                else { return }
                if next > anchor, timeline.predictionEnd == timeline.end ||
                    (pendingAnchor != nil && scrubTime == timeline.end) { return }
                extend(to: next)
            }
    }

    /// Only what is stored: no stored block, no row. Never fetches.
    private var printable: PrintableConfig? {
        guard let stored, let window else { return nil }
        let points = stored.points, tz = tz, lat = gate.latitude, lon = gate.longitude
        let predictionEnd = timeline?.predictionEnd ?? predictionEnd
        let now = live, threshold = normalizedSlackThresholdKn(slackWindowSpeed)
        let speedUnit = speedUnit, flood = window.floodDirection, ebb = window.ebbDirection
        return PrintableConfig(
            source: .fetched(covered: stored.covered, timeline: { w in
                guard predictionEnd.map({ w <= $0 }) ?? true else { return nil }
                return TimelineData.build(onlinePoints: points, tz: tz, lat: lat, lon: lon,
                                          now: now, anchor: w, threshold: threshold, predictionEnd: predictionEnd)
            }),
            kind: .current(floodDeg: flood, ebbDeg: ebb),
            facts: PrintFacts(name: gate.name, region: gate.region,
                              units: printableUnitName(speedUnitLabel(speedUnit)), datum: nil,
                              source: printSourceLabel(id: gate.id),
                              link: shareURL(forStationID: gate.id, at: nil, tz: tz)),
            entries: { scheduleEntries($0, floodDeg: flood, ebbDeg: ebb, speedUnit: speedUnit) },
            moreHint: String(localized: "To print more days, close this and download more below the schedule.",
                             comment: "Printable tables sheet, under the note saying which days have predictions, for a current that has only downloaded official predictions. The download status sits below the schedule."))
    }

    // MARK: - Fetch

    /// Fired when the picker OPENS, not when a date is chosen: the assumption
    /// is that someone opening a calendar is heading forward, and giving the
    /// round trip the whole browsing interaction is the difference between a
    /// spinner and no spinner.
    ///
    /// Nothing here touches this view's state directly. `fetchOnlineWindow`
    /// merges, saves, and bumps `ChsFitService.onlineFetchStamp`, which the
    /// `.onReceive` above reloads on — the fetch lands and the window updates
    /// itself. A failure is silent BY DESIGN: the user has not asked
    /// for that week yet, so there is nothing to apologise for. If they do
    /// land there and it is missing, `applyAnchor` below says so properly.
    private func prefetchNextBlock() {
        guard let window, net.online, fetchState != .fetching,
              !ChsFitService.shared.onlineCooldownActive(gate.id) else { return }
        let from = prefetchAnchor(after: window, tz: tz)
        if let predictionEnd, from > predictionEnd { return }
        ChsFitService.startOnlineWork(for: gate) { _ = try? await ChsFitService.fetchOnlineWindow(for: gate, from: from) }
    }

    /// The anchor moved. The store may already hold a block for it — paging back
    /// to a week the app has must be a disk read, never a refetch (#67 item 4) —
    /// so re-pick first; only then is a nil timeline a real gap worth a fetch.
    private func applyAnchor() {
        if let predictionEnd, anchor > predictionEnd {
            anchor = dayLocal(predictionEnd, tz)
            scrubTime = predictionEnd
        }
        if let block = ChsModelStore.loadOnline(gate.id)?.block(covering: anchor, predictionEnd: predictionEnd) {
            window = block
        }
        rebuild()
        if (timeline == nil || timeline?.hasDownloadEdge == true), net.online {
            if ChsFitService.shared.onlineCooldownActive(gate.id) { _ = ChsFitService.shared.prepareOnlineUpdate(gate) }
            fetchNow(from: anchor)
        }
    }

    /// A scrub settled at the strip's end. A stored block moves the window at
    /// once; otherwise the week on screen stays while the next one downloads,
    /// and the card under the strip says so — the scrubber never gives way to
    /// the honesty card for a week the user only scrolled toward.
    private func extend(to next: Date) {
        pendingAnchor = next
        if landIfCovered(next) { return }
        fetchPending()
    }

    /// Ends the pending move once a block covers `next` — the store's, or
    /// `fetched` when the save behind it failed. The window moves only if the
    /// scrub still rests at the edge that asked for `next`: a reader who
    /// scrolled back to today while it downloaded keeps today.
    @discardableResult
    private func landIfCovered(_ next: Date, fetched: ChsOnlineWindow? = nil) -> Bool {
        guard pendingAnchor == next,
              let block = ChsModelStore.loadOnline(gate.id)?.block(covering: next, predictionEnd: predictionEnd)
                ?? fetched.flatMap({ $0.covers(anchor: next, predictionEnd: predictionEnd) ? $0 : nil })
        else { return false }
        let atDownloadEnd = next > anchor && scrubTime == timeline?.end
        pendingAnchor = nil
        guard atDownloadEnd || Timeline.edgeReanchor(settledAt: scrubTime, anchor: anchor,
                                                     viewportPts: viewportPts, tz: tz) == next else { return true }
        anchor = next
        window = block
        rebuild()
        return true
    }

    /// Twice at most: the first call joins any fetch already in flight (the
    /// picker's prefetch), which may be for a different block.
    private func fetchPending() {
        guard let next = pendingAnchor, net.online, pendingFetchAnchor == nil,
              !ChsFitService.shared.onlineCooldownActive(gate.id) else { return }
        if landIfCovered(next, fetched: window) { return }
        pendingFetchAnchor = next
        failedAnchor = nil
        ChsFitService.startOnlineWork(for: gate) {
            defer {
                pendingFetchAnchor = nil
                // A different week gets its own budget; incomplete data must not restart this one.
                if let pendingAnchor, pendingAnchor != next { fetchPending() }
            }
            for _ in 0..<2 {
                do {
                    let fetched = try await ChsFitService.fetchOnlineWindow(for: gate, from: next)
                    guard pendingAnchor == next else { return }
                    if landIfCovered(next, fetched: fetched) { return }
                } catch {
                    if !Task.isCancelled { failedAnchor = next }
                    return
                }
            }
            failedAnchor = next
        }
    }

    /// Always fetches the block the WINDOW is parked on — no default, so no
    /// caller can quietly ask for today's block while the user is looking at
    /// September. That is what "Try again" used to do from the honesty card:
    /// fetch today's 30 days, fail the same coverage check, and redraw the
    /// identical card, with no way out but the back button. (Named `from`, not
    /// `anchor`, so it cannot be mistaken for this view's `@State anchor`.)
    private func fetchNow(from: Date) {
        guard ChsFitService.shared.onlineState(gate.id) != .fetching,
              !ChsFitService.shared.onlineCooldownActive(gate.id) else { return }
        requestedFrom = from
        failedAnchor = nil
        ChsFitService.startOnlineWork(for: gate) {
            do {
                let fresh = try await ChsFitService.fetchOnlineWindow(for: gate, from: from)
                window = fresh
                rebuild()
                // The anchor moved while this was in flight (a shared link
                // landing on appear, or a pick), and the guard above dropped
                // its fetch. Ask for it now. `from != anchor` stops a week the
                // service cannot supply from refetching forever.
                if timeline == nil, from != anchor, net.online { fetchNow(from: anchor) }
            } catch {
                if !Task.isCancelled { failedAnchor = from }
            }
        }
    }

    // MARK: - Fetched: provenance footer (online-gates spec §2, inverse of the fitted footer)

    /// The nod to the nerds (#170). The honest why-not — this gate's own
    /// measured fit error — sits in the honesty card only while there is no
    /// window and no download running; otherwise it has nowhere else to live.
    private var stationDetails: some View {
        StationDetails {
            StationDetailRow("Gate", gate.id)
            StationDetailRow("Position", formatCoord(lat: gate.latitude, lon: gate.longitude))
            StationDetailRow("Time zone", gate.timezone)
            if let port = pairedTide {
                StationDetailRow("Reference", "\(port.name), \(Int(distanceKm(gate.latitude, gate.longitude, port.latitude, port.longitude).rounded())) km away")
            }
            StationDetailRow("Prediction", "CHS-published predictions downloaded for offline use; not computed on this device")
            StationDetailRow("On-device fit unavailable", gate.onlineExplanation(speedUnit: speedUnit))
            if let window {
                // The card's last day, not the raw last sample a week later.
                StationDetailRow("Downloaded", "\(monthDay(window.fetchedAt, tz)), covers to \(monthDay(window.offlineValidUntil(predictionEnd: timeline?.predictionEnd ?? predictionEnd), tz))")
            }
        }
    }

    private func provenance(_ window: ChsOnlineWindow) -> some View {
        VStack(spacing: 20) {
            offlineCard(window)
            DetailFooter(stationID: gate.id, scrubTime: scrubTime, tz: tz) {
                Text("CHS-published predictions downloaded \(monthDay(window.fetchedAt, tz)). Not computed on this device.")
                    .font(.caption2).foregroundStyle(SN.foam.opacity(0.3))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("online-provenance")
            }
        }
    }

    /// Its own card, apart from the disclaimer: the connection, the reach of
    /// the stored copy and Update now are about this device, not the data.
    private func offlineCard(_ window: ChsOnlineWindow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                DownloaderConnectionIndicator()
                Text("Offline available")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SN.paper)
                Spacer(minLength: 8)
                OnlineDownloadLines(gate: gate, window: reach)
                    .font(.footnote)
                    .multilineTextAlignment(.trailing)
            }
            HStack(alignment: .center, spacing: 12) {
                Text("Slackwater keeps about a month on this device and refreshes it whenever you're online.")
                    .font(.footnote)
                    .foregroundStyle(SN.foam.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                OnlineDownloadAction(gate: gate, window: reach) {
                    guard net.online, ChsFitService.shared.prepareOnlineUpdate(gate) else { return }
                    fetchNow(from: todayLocal(tz))
                }
                .font(.footnote)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(SN.cardStroke, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        // The same id as the Downloads row's control: the card is this station's whole download status.
        .accessibilityIdentifier("download-status-\(gate.legacyID ?? gate.id)")
    }

    // MARK: - Download status

    private var honestyCard: some View {
        ChsAmberCard(title: downloadTitle, headline: gate.onlineExplanation(speedUnit: speedUnit),
                     expectation: expectation, action: downloadAction,
                     identifier: "online-honesty-card", status: downloadStatus) {
            if downloadStatus == .downloading { showDownloads = true; return }
            guard net.online, ChsFitService.shared.prepareOnlineUpdate(gate) else { return }
            fetchNow(from: anchor)
        }
    }

    /// The download card's look, under the strip instead of in place of it.
    private var extendingCard: some View {
        ChsAmberCard(title: downloadTitle,
                     headline: String(localized: "Downloads cover about a month and can be refreshed at any time.", comment: "Offline-prediction download explanation."),
                     action: downloadAction, identifier: "online-extending-card", status: downloadStatus) {
            if downloadStatus == .downloading { showDownloads = true; return }
            guard net.online, pendingFetchAnchor == nil else { return }
            if let next = pendingAnchor, landIfCovered(next, fetched: window) { return }
            guard ChsFitService.shared.prepareOnlineUpdate(gate) else { return }
            if pendingAnchor != nil { fetchPending() } else { fetchNow(from: anchor) }
        }
    }

    @ViewBuilder private var edgeDownloadRow: some View {
        if downloadStatus == .downloading {
            OnlineEdgeDownloadProgress(stationID: gate.id)
        } else {
            extendingCard.padding(.horizontal, -16)
        }
    }

    private var downloadStatus: CardStatus {
        if net.online, fetchState == .idle,
           failedAnchor == (pendingAnchor ?? anchor) { return .failed }
        return onlineGateStatus(window, online: net.online, state: fetchState)
    }

    private var downloadTitle: String {
        switch downloadStatus {
        case .downloading: String(localized: "Downloading", comment: "Offline-prediction card title.")
        case .retrying: String(localized: "Waiting to retry", comment: "Offline-prediction card title.")
        case .failed: String(localized: "Download failed", comment: "Prediction download failed; already downloaded predictions remain usable.")
        case .offline: String(localized: "Waiting for signal", comment: "Prediction card title when the downloader is offline.")
        case .expired: String(localized: "Expired", comment: "Expired prediction download. Used in compact statuses, station footer/card titles, and spoken accessibility status.")
        default: String(localized: "Download for offline use", comment: "Offline-prediction card title.")
        }
    }

    private var downloadAction: String {
        switch downloadStatus {
        case .downloading: String(localized: "See all downloads", comment: "Open the offline-download manager.")
        case .retrying: String(localized: "Retry now", comment: "Offline-prediction action.")
        case .failed: String(localized: "Retry", comment: "Offline-prediction action.")
        case .expired: String(localized: "Download", comment: "Offline-prediction action.")
        case .offline: String(localized: "Connect to download", comment: "Offline-prediction action while offline.")
        default: String(localized: "Download", comment: "Offline-prediction action.")
        }
    }

    private var expectation: String {
        // "About a month", not "about a week": one fetch is
        // `Timeline.onlineFetchDays` forward of the anchor.
        var lines = [net.online
            ? String(localized: "Downloads cover about a month and can be refreshed at any time.", comment: "Offline-prediction download explanation.")
            : String(localized: "Connect for a moment to download about a month of predictions.", comment: "Offline-prediction download explanation while offline.")]
        // Deliberate: a disk read per body evaluation, but this only renders
        // on the honesty path — re-pick into state if it ever shows in a trace.
        let today = todayLocal(tz)
        if let window = ChsModelStore.loadOnline(gate.id)?.reachBlock(today: today, predictionEnd: predictionEnd) {
            let cachedEnd = window.shortCoverageEnd(anchor: today, through: live)
            let end = window.offlineValidUntil(predictionEnd: predictionEnd ?? cachedEnd)
            let validity = onlineDownloadValidity(end: end, calendar: calendar, standalone: true)
            lines.append(String(localized: "\(validity).", comment: "Offline-prediction validity sentence. The value is a localized expiry phrase."))
        }
        if case .deferred = fetchState {
            lines.append(String(localized: "Slackwater will try again automatically.", comment: "Offline-prediction retry explanation."))
        }
        return lines.joined(separator: " ")
    }

    @ViewBuilder private var nearestGateLink: some View {
        if let nearest = nearestShipped {
            BranchLink(text: String(localized: "Try \(nearest.name) instead", comment: "Link to a nearby station with offline predictions. The value is a station name."), id: "nearest-gate-link") {
                openChsRoute(.currentGate(nearest))
            }
            .padding(.horizontal, 36)  // lines up with ChsAmberCard's text inset (16 outer + 20 inner)
        }
    }

    // MARK: - Data

    private func returnToNow() {
        pendingAnchor = nil
        live = appNow()
        scrubTime = live
        // The anchor too: return-to-now from a September window has to bring
        // the whole window back, not just park the centerline at a `now` that
        // isn't on this strip.
        anchor = todayLocal(tz)
        // And the same coverage check every other anchor move gets:
        // `applyAnchor` re-picks the block, rebuilds off the `anchor`/`live`
        // just set here, and fetches when the timeline comes back nil.
        applyAnchor()
    }

    /// One place the timeline is rebuilt from — every seam that moves
    /// `window`, `anchor` or `live` calls it, so the strip can never draw a
    /// stale window. Nil when no block covers the anchor: that is the
    /// honesty card's cue, and the picker's way back stays on screen.
    private func rebuild() {
        let store = ChsModelStore.loadOnline(gate.id)
        reach = store?.reachBlock(today: todayLocal(tz), predictionEnd: predictionEnd)
        stored = store.flatMap { onlinePrintable($0.blocks) }
        let today = todayLocal(tz)
        let requiredInstant = anchor == today ? live : anchor
        let confirmedEnd = predictionEnd
        if window?.covers(anchor: anchor, predictionEnd: confirmedEnd) != true,
           let short = store?.shortBlock(covering: anchor, through: requiredInstant) {
            window = short
        }
        let shortEnd = window?.shortCoverageEnd(anchor: anchor, through: requiredInstant)
        let end = confirmedEnd ?? shortEnd
        guard let window, window.covers(anchor: anchor, predictionEnd: end) else {
            timeline = nil
            return
        }
        var built = TimelineData.build(onlinePoints: window.points, tz: tz,
                                       lat: gate.latitude, lon: gate.longitude, now: live, anchor: anchor,
                                       threshold: normalizedSlackThresholdKn(slackWindowSpeed),
                                       predictionEnd: end)
        built.hasDownloadEdge = confirmedEnd == nil && shortEnd != nil
        if built.fogEnd == built.end {
            if scrubTime > built.end { scrubTime = built.end }
            if let pendingAnchor, pendingAnchor > anchor { self.pendingAnchor = nil }
        }
        timeline = built
    }
}

private struct OnlineEdgeDownloadProgress: View {
    let stationID: String
    @ObservedObject private var downloads = ChsFitService.shared

    var body: some View {
        let progress = downloads.onlineProgress[stationID] ?? 0
        VStack(spacing: 6) {
            Text("Downloading").accessibilityHidden(true)
            StationDownloadProgress(value: progress)
                .accessibilityValue(Text(verbatim: (progress / 10).formatted(.percent.precision(.fractionLength(0)))))
        }
        .font(.caption)
        .foregroundStyle(SN.foam.opacity(0.85))
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: 44)
        .accessibilityIdentifier("online-edge-download-progress")
    }
}

/// Every stored block's span, and all their samples sorted by time with one
/// sample per instant. Nil when nothing is stored.
func onlinePrintable(_ blocks: [ChsOnlineWindow]) -> (covered: [Range<Date>], points: [CurrentPoint])? {
    guard !blocks.isEmpty else { return nil }
    var seen = Set<Date>()
    let points = blocks.flatMap(\.points).sorted { $0.time < $1.time }.filter { seen.insert($0.time).inserted }
    return (blocks.map { $0.start..<$0.end }, points)
}

func onlineGateShouldResumePendingFetch(from previous: ChsFitService.OnlineFetchState,
                                       to next: ChsFitService.OnlineFetchState,
                                       pendingFetchActive: Bool = false) -> Bool {
    guard next == .idle, !pendingFetchActive else { return false }
    switch previous {
    case .fetching, .deferred: return true
    case .idle, .failed: return false
    }
}
