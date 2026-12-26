// Slackwater — GPL v3. The offline-downloads surface, ported from
// slackwater-web (OfflineStatus.tsx + OfflineManager.tsx and their tests):
//
//   OfflineStatusButton — the downloads row in the list footer. Answers
//     "what is this app doing about my connection" at a glance, and opens the
//     manager on tap (web OfflineStatus's onOpen).
//   OfflineManagerView  — the download manager: per-station state, progress,
//     what's queued / downloading / done / failed, and retry (web
//     OfflineManager's dialog).
//
// Deviations from the web, and why:
//   - No pause. The web pauses to ration a weekly cache re-fetch; here a
//     station is fitted once, and again only when an engine changes its recipe,
//     so there is nothing to ration and nothing to pause for.
//   - No Clear cache / expiry / "offline through <date>". A fitted harmonic
//     model does not expire — that whole axis of the web's UI has no meaning
//     on device.
//   - ONE list in queue order, not the web's Currents/Tides grouping. Order is
//     the feature here (proximity, and the promotion of whatever you opened);
//     grouping would hide exactly the thing the manager has to make visible.
//     The series is a per-row tag instead.
import SwiftUI
import Network

enum ManagedDownloadState: Equatable {
    case downloading, queued, retrying, failed, expired, notDownloaded, available, permanent
}

func downloadSortRank(_ state: ManagedDownloadState, remainingDays: Int?) -> Int {
    switch state {
    case .downloading: 0
    case .queued, .retrying: 100_000
    case .failed, .expired, .notDownloaded: 200_000
    case .available where (remainingDays ?? 0) <= 3: 200_000
    case .available: 300_000 + (remainingDays ?? 0)
    case .permanent: 400_000
    }
}

func rowStatus(_ job: ChsJob, online: Bool, position: Int? = nil,
               at now: Date = appNow()) -> String {
    switch job.status {
    case .ready: return String(localized: "Available offline", comment: "Offline-download status.")
    case .failed: return String(localized: "Download failed", comment: "Prediction download failed; already downloaded predictions remain usable.")
    case .downloading:
        guard online else { return String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.") }
        return String(localized: "Downloading…", comment: "Prediction download in progress; also used for the action while downloading.")
    case .pending:
        guard online else { return String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.") }
        if let due = job.retryAfter, due > now {
            let minutes = max(1, Int((due.timeIntervalSince(now) / 60).rounded(.up)))
            return String(localized: "Retrying in \(minutes) min", comment: "Compact retry delay. The integer is a number of minutes; 'min' remains invariant.")
        }
        return position.map {
            $0 <= 1
                ? String(localized: "Waiting · next", comment: "Download status for the first queued station.")
                : String(localized: "Waiting · \(ordinal($0)) in line", comment: "Download status. The value is a locale-formatted queue position.")
        } ?? String(localized: "Waiting", comment: "Download status.")
    }
}

private enum ManagedDownload: Identifiable {
    case fitted(ChsJob)
    case online(ChsCurrentGateInfo)

    var id: String {
        switch self {
        case .fitted(let job): "fitted-\(job.id)"
        case .online(let gate): "online-\(gate.id)"
        }
    }
}

/// What the indicator beside the gear is saying.
///
/// ponytail: three states today. The reserved fourth is `.live` — when a
/// connection will mean we're serving realtime observations in preference to
/// the offline predictions. Deliberately NOT built; adding the case and one
/// branch below is the whole change when it is.
enum OfflineIndicatorState: Equatable {
    case downloading(ready: Int, total: Int)
    case online
    case offline
}

struct OfflineStatusButton: View {
    let onOpen: () -> Void
    @ObservedObject private var service = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared

    private func state(_ count: DownloadCount) -> OfflineIndicatorState {
        if net.online, count.active, !networkKillSwitch {
            return .downloading(ready: count.ready, total: count.total)
        }
        return net.online ? .online : .offline
    }

    private var hasPermanentFailure: Bool {
        service.queue.failed > 0 || service.onlineStates.keys.contains {
            if case .failed = service.onlineState($0) { return true }
            return false
        }
    }

    var body: some View {
        // Once per render: every read of the online summary stats each gate's
        // window on disk, and the state below is read five times.
        let count = DownloadCount(queue: service.queue, online: service.onlineDownloads)
        let state = state(count)
        let tint = tint(state, count)
        Button(action: onOpen) {
            HStack(spacing: 12) {
                ZStack {
                    if case .downloading(let ready, let total) = state {
                        Circle()
                            .trim(from: 0, to: total > 0 ? CGFloat(ready) / CGFloat(total) : 0)
                            .stroke(SN.leaf, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 28, height: 28)
                    }
                    Image(systemName: icon(state))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(tint)
                }
                .frame(width: 28, height: 28)
                Text("Downloads")
                    .foregroundStyle(SN.foam)
                Spacer(minLength: 8)
                if case .downloading(let ready, let total) = state {
                    Text("\(ready)/\(total)")
                        .font(.subheadline)
                        .foregroundStyle(tint)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SN.foam.opacity(0.4))
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Offline downloads")
        .accessibilityValue(spoken(state, count))
        .accessibilityIdentifier("offline-status")
    }

    private func icon(_ state: OfflineIndicatorState) -> String {
        switch state {
        case .downloading: "arrow.down"
        case .online: "antenna.radiowaves.left.and.right"
        case .offline: "antenna.radiowaves.left.and.right.slash"
        }
    }

    /// Amber only when the state actually needs attention: stalled downloads,
    /// or no signal with stations still missing. Everything else is calm.
    private func tint(_ state: OfflineIndicatorState, _ count: DownloadCount) -> Color {
        switch state {
        case .downloading: hasPermanentFailure ? SN.amber : SN.leaf
        case .online: hasPermanentFailure ? SN.amber : SN.foam.opacity(0.8)
        case .offline: count.complete ? SN.leaf : SN.amber
        }
    }

    private func spoken(_ state: OfflineIndicatorState, _ count: DownloadCount) -> String {
        switch state {
        case .downloading(let ready, let total): String(localized: "Downloading, \(ready) of \(total) ready", comment: "VoiceOver download summary. Values are ready and total station counts.")
        case .online: count.complete
            ? String(localized: "Online, all stations downloaded", comment: "VoiceOver network and download summary.")
            : String(localized: "Online", comment: "VoiceOver network status.")
        case .offline: count.complete
            ? String(localized: "Offline, all stations downloaded", comment: "VoiceOver network and download summary.")
            : String(localized: "Offline, \(count.total - count.ready) still to download", comment: "VoiceOver network and download summary. The integer is a station count; vary by plural.")
        }
    }
}

struct DownloaderConnectionIndicator: View {
    @ObservedObject private var net = Connectivity.shared

    var body: some View {
        Image(systemName: net.online
            ? "antenna.radiowaves.left.and.right"
            : "antenna.radiowaves.left.and.right.slash")
            .foregroundStyle(SN.foam.opacity(0.75))
            .accessibilityLabel("Downloads")
            .accessibilityValue(net.online ? String(localized: "Online", comment: "VoiceOver network status.") : String(localized: "Offline", comment: "Compact network status."))
            .accessibilityIdentifier("downloader-connection")
    }
}

/// The Downloads row's status: the reach and activity lines over the action.
/// A station's own card lays the two parts out apart.
struct OnlineDownloadStatus: View {
    let gate: ChsCurrentGateInfo
    let window: ChsOnlineWindow?
    let update: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            OnlineDownloadLines(gate: gate, window: window)
            OnlineDownloadAction(gate: gate, window: window, update: update)
        }
        .font(.footnote)
        .multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("download-status-\(gate.legacyID ?? gate.id)")
    }
}

/// How far the stored copy reaches, and any download, queue or failure line.
struct OnlineDownloadLines: View {
    let gate: ChsCurrentGateInfo
    let window: ChsOnlineWindow?
    @ObservedObject private var service = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared

    private var validity: String {
        guard let window else { return String(localized: "Not downloaded", comment: "Predictions are not stored on this device.") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gate.tz
        let now = appNow()
        let cachedEnd = window.shortCoverageEnd(anchor: dayLocal(now, gate.tz), through: now)
        let end = window.offlineValidUntil(predictionEnd: service.onlinePredictionEnds[gate.id] ?? cachedEnd)
        return onlineDownloadValidity(end: end, now: now, calendar: calendar)
    }

    private var activity: String? {
        switch service.onlineState(gate.id) {
        case .fetching: return net.online ? String(localized: "Downloading…", comment: "Prediction download in progress; also used for the action while downloading.") : String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.")
        case .failed: return String(localized: "Download failed", comment: "Prediction download failed; already downloaded predictions remain usable.")
        case .deferred(let due):
            guard net.online else { return String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.") }
            let minutes = max(1, Int((due.timeIntervalSince(appNow()) / 60).rounded(.up)))
            return String(localized: "Retrying in \(minutes) min", comment: "Compact retry delay. The integer is a number of minutes; 'min' remains invariant.")
        case .idle: return service.onlinePosition(gate.id) == nil ? nil : String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.")
        }
    }

    private var activityTint: Color {
        switch service.onlineState(gate.id) {
        case .failed: SN.amber
        case .fetching where net.online: SN.leaf
        default: SN.foam.opacity(0.62)
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(validity)
                .foregroundStyle(SN.foam.opacity(0.62))
            if let activity {
                Text(activity)
                    .foregroundStyle(activityTint)
            }
        }
    }
}

/// Update now (Download before the first fetch), or progress while one runs.
/// Only online, where it can succeed.
struct OnlineDownloadAction: View {
    let gate: ChsCurrentGateInfo
    let window: ChsOnlineWindow?
    let update: () -> Void
    @ObservedObject private var service = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared

    var body: some View {
        Group {
            if net.online {
                if service.onlineState(gate.id) == .fetching {
                    StationDownloadProgress(value: service.onlineProgress[gate.id] ?? 0)
                        .frame(width: 100)
                } else {
                    Text(window == nil ? String(localized: "Download", comment: "Offline-prediction action.") : String(localized: "Update now", comment: "Fetch fresh predictions for a previously downloaded station. Available only while online."))
                        .fontWeight(.semibold)
                        .foregroundStyle(SN.leaf)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: update)
                        .focusable()
                        .onKeyPress(keys: [.return, .space]) { _ in
                            update()
                            return .handled
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { update() }
                        .accessibilityIdentifier("download-update-\(gate.legacyID ?? gate.id)")
                }
            }
        }
    }
}

// MARK: - The manager

/// Sheet presentation (from the indicator): the list plus its own Done.
struct OfflineManagerView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OfflineManagerList()
                .navigationTitle("Downloads")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(SN.canvas, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .foregroundStyle(SN.leaf)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

struct OfflineManagerList: View {
    @ObservedObject private var service = ChsFitService.shared
    @ObservedObject private var net = Connectivity.shared
    @ObservedObject private var charts = ChartPackManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openChsRoute) private var openChsRoute
    // Glyph-in-slot sizing (issue #14): the glyph
    // scales with type, the slot scales with it so it can't overflow the row.

    private var queue: ChsQueue { service.queue }
    /// The online (fit-reject) gates that belong in this manager: every gate
    /// the service is fetching (the summary counts exactly those, so each
    /// needs a row), the ones a fix would prefetch, plus any already on disk.
    ///
    /// Bounded by the same radius as the prefetch itself (#205), because a row
    /// here is a promise the app can keep. `autoPrefetchGates` refuses a gate
    /// beyond `autoFitRadiusKm`, and all nine online gates are Salish or BC
    /// coast — so listing them from, say, Massachusetts adds nine rows that
    /// can never become ready. The radius, not `autoPrefetchGates` itself:
    /// that caps at `autoFitGates`, and a Victoria fix has more online gates
    /// in reach than the prefetch budget spends. In range and un-fetched is a legitimate
    /// row — it says "Not downloaded" and a tap fetches it.
    ///
    /// The on-disk half keeps a gate the user opened by hand and then sailed
    /// away from: its window is real, expires like any other, and the manager
    /// is the only place to refresh it. The disk read costs nothing new —
    /// `sortRank` already loads every online row's window on every render.
    private var onlineGates: [ChsCurrentGateInfo] {
        let anchor = LocationService.shared.rankingAnchor
        return ChsCurrentGateInfo.all.filter {
            guard $0.isOnline else { return false }
            if service.isFetchingOnline($0.id) { return true }
            let km = distanceKm($0.latitude, $0.longitude, anchor.lat, anchor.lon)
            return km <= ChsFitService.autoFitRadiusKm || ChsModelStore.loadOnline($0.id)?.blocks.isEmpty == false
                || ChsModelStore.loadLegacyOnline($0.id)?.blocks.isEmpty == false
        }
    }
    private var downloads: [ManagedDownload] {
        let items = queue.jobs.map(ManagedDownload.fitted) + onlineGates.map(ManagedDownload.online)
        return items.enumerated().sorted { lhs, rhs in
            let left = sortRank(lhs.element)
            let right = sortRank(rhs.element)
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
    }

    var body: some View {
        ScrollView {
            // Lazy, and the list is bounded by construction (M53): the queue
            // is the DOWNLOAD SET — the active radius, whatever you opened, and
            // completed downloads — not the 1,097-station catalog.
            // Rendering all of Canada here was the old shape and would have
            // been an unbounded list of rows nobody scrolls.
            LazyVStack(alignment: .leading, spacing: 14) {
                tierSection
                summary
                ForEach(downloads) { download in
                    switch download {
                    case .fitted(let job): row(job)
                    case .online(let gate): onlineRow(gate)
                    }
                }
                chartsCard
            }
            .padding(16)
            .padding(.bottom, 30)
        }
        .background(CanvasBackground())
        .accessibilityIdentifier("downloads-manager")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { DownloaderConnectionIndicator() }
                .sharedBackgroundVisibility(.hidden)
        }
    }

    // MARK: Tiers

    // Downloads can open from a detail screen while the list is offscreen.
    private var nearestStationID: String? {
        let location = LocationService.shared
        guard location.authorized, let fix = location.location else { return nil }
        return RankedStations.near(lat: fix.coordinate.latitude, lon: fix.coordinate.longitude).ranked.first?.id
    }

    @ViewBuilder private var tierSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Canadian tides and currents").font(.headline)
            Text("Canadian data requirements mean we download tide and current predictions individually.")
                .font(.subheadline)
                .foregroundStyle(SN.foam.opacity(0.75))
            Text("Station data is always free.")
                .font(.subheadline)
                .foregroundStyle(SN.foam.opacity(0.75))
            Text("Choose any combination. Slackwater will take care of the downloads.")
                .font(.footnote)
                .foregroundStyle(SN.foam.opacity(0.62))
            downloadChoice("Nearby", selected: true,
                           seconds: service.estimatedSeconds(for: .inView),
                           id: "download-tier-in-view") {}
            downloadChoice("Within 25 km", selected: service.tier != .inView,
                           seconds: service.estimatedSeconds(for: .nearby),
                           id: "download-tier-nearby-accept") {
                service.accept(service.tier == .inView ? .nearby : .inView, nearestID: nearestStationID)
            }
            downloadChoice("Within 150 km", selected: service.tier == .everything,
                           seconds: service.estimatedSeconds(for: .everything),
                           id: "download-tier-everything-toggle") {
                service.accept(service.tier == .everything ? .nearby : .everything, nearestID: nearestStationID)
            }
            downloadChoice("All current stations", selected: service.allCurrentsSelected,
                           seconds: service.allCurrentsSeconds,
                           id: "download-all-currents") { service.setAllCurrents(!service.allCurrentsSelected) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(SN.cardStroke, lineWidth: 0.5))
    }

    private func downloadChoice(_ title: LocalizedStringKey, selected: Bool,
                                seconds: Double, id: String, action: @escaping () -> Void) -> some View {
        // Buttons survive queue updates that can swallow a UISwitch gesture (#462).
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundStyle(SN.leaf)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if seconds > 0 {
                        Text("Estimated time: \(durationPhrase(seconds))")
                            .font(.footnote)
                            .foregroundStyle(SN.foam.opacity(0.62))
                    } else {
                        Text("Available offline")
                            .font(.footnote)
                            .foregroundStyle(SN.foam.opacity(0.62))
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            // A counter and a bar are progress through a download set. With no
            // set they are "0 of 0 ready" over an empty track, which reads as a
            // stalled download rather than as nothing to do (#205) — the
            // sentence below carries the whole state on its own.
            //
            // The counter is the download set, the same count the list strip and
            // the Live Activity show. The rows can outnumber it: an in-range gate
            // nothing is fetching is an offer ("Not downloaded"), and a window
            // kept on disk from an earlier session is a holding, not a download.
            // A row can also read "Download failed" while counted ready: its
            // refresh failed, but the predictions it holds still cover today.
            // Rows of offers alone are still "nothing to do", so the guard is
            // the count, not the rows.
            let count = DownloadCount(queue: queue, online: service.onlineDownloads)
            if count.total > 0 {
                MonoLabel(text: String(localized: "\(count.ready) of \(count.total) ready", comment: "Offline-download progress. Values are ready and total station counts."))
                ProgressView(value: Double(count.ready), total: Double(count.total))
                    .tint(failedCount > 0 ? SN.amber : SN.leaf)
            }
            if !summaryLine.isEmpty {
                Text(summaryLine)
                    .font(.footnote)
                    .lineSpacing(3)
                    .foregroundStyle(SN.foam.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if net.online, deferredCount > 0 {
                Button { service.retryNow() } label: {
                    Text("Retry now")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SN.leaf)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("downloads-retry-now")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(SN.cardStroke, lineWidth: 0.5))
    }

    /// The map's own downloads. One card, not a row per pack: the tiers are
    /// automatic, so the only questions a user has here are whether the chart
    /// is ready and how to top it up before leaving signal.
    private var chartsCard: some View {
        let state = charts.summary
        return VStack(alignment: .leading, spacing: 10) {
            MonoLabel(text: state.total == 0
                ? String(localized: "Charts", comment: "Offline-map card title.")
                : String(localized: "Charts · \(state.ready) of \(state.total) ready", comment: "Offline-map card title. Values are ready and total area counts."))
            if state.total > 0 {
                ProgressView(value: Double(state.ready), total: Double(max(state.total, 1)))
                    .tint(state.failed > 0 ? SN.amber : SN.leaf)
            }
            Text(chartsLine(state))
                .font(.footnote)
                .lineSpacing(3)
                .foregroundStyle(SN.foam.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)
            if net.online {
                Button { charts.refresh() } label: {
                    Text(state.failed > 0
                        ? String(localized: "Retry \(state.failed) unfinished", comment: "Retry unfinished offline-map areas. The integer is an area count; vary by plural.")
                        : String(localized: "Refresh charts", comment: "Refresh offline maps action."))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(state.failed > 0 ? SN.amber : SN.leaf)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("charts-refresh")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(SN.cardStroke, lineWidth: 0.5))
    }

    private func chartsLine(_ state: ChartPackSummary) -> String {
        let held = state.bytes > 0
            ? String(localized: "Holding \(ByteCountFormatter.string(fromByteCount: state.bytes, countStyle: .file)).", comment: "Offline-map storage size. The value is a localized byte count.")
            : nil
        let base: String
        if state.total == 0 {
            base = net.online
                ? String(localized: "Preparing the map for offline use…", comment: "Offline-map download status.")
                : String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.")
        } else if state.failed > 0 {
            base = String(localized: "Some map areas haven't finished. They resume on their own when you're connected.", comment: "Offline-map download failure status.")
        } else if state.downloading {
            base = net.online
                ? String(localized: "Downloading map areas — the world, the water around you, and your saved stations.", comment: "Offline-map download status.")
                : String(localized: "Queued", comment: "Prediction or map download waiting to run. The connection indicator separately shows online/offline status.")
        } else {
            base = String(localized: "The map works offline here: the world, the water around you, and your saved stations.", comment: "Offline-map availability summary.")
        }
        return [base, held].compactMap { $0 }.joined(separator: " ")
    }

    /// What the manager is honest about at national scale (M53): this list is
    /// the download SET, not the catalog. "Done" means the nearby stations
    /// are on the device — and the sentence has to say, every time, that the
    /// rest of Canada is one tap away rather than missing.
    private var summaryLine: String {
        // Nothing in reach (#205). Every other branch below describes a
        // download set, and away from Canadian water there isn't one — the
        // radius means a US or inland fix legitimately has zero rows, and
        // "Downloading Canadian tidal and current predictions…" over an empty
        // list is the sentence that started this. Says what is true and what
        // the app can still do, which for that user is everything: the NOAA
        // and TICON stations they are actually near are bundled.
        if downloads.isEmpty {
            return [String(localized: "No Canadian predictions to download here — you're outside the range where they'd be useful. Stations near you work offline already.", comment: "Offline-download summary outside Canadian coverage."), onDemandLine]
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        return onDemandLine
    }

    private var onDemandLine: String {
        let rest = service.notQueued
        guard rest > 0 else { return "" }
        return String(localized: "\(rest) more Canadian stations are searchable everywhere — open one and it downloads.", comment: "Offline-download catalog note. The integer is a station count; vary by plural.")
    }

    private var failedCount: Int {
        queue.failed + onlineGates.count {
            if case .failed = service.onlineState($0.id) { return true }
            return false
        }
    }
    private var deferredCount: Int {
        queue.deferred() + onlineGates.count {
            if case .deferred = service.onlineState($0.id) { return true }
            return false
        }
    }

    // MARK: Rows

    private func statusText(_ job: ChsJob) -> String {
        rowStatus(job, online: net.online, position: queue.position(job.id))
    }

    private func statusTint(_ job: ChsJob) -> Color {
        switch job.status {
        case .pending: return SN.foam.opacity(0.5)
        case .downloading: return SN.leaf
        case .ready: return SN.leaf
        case .failed: return SN.amber
        }
    }

    private func onlineWindow(_ gate: ChsCurrentGateInfo) -> ChsOnlineWindow? {
        ChsModelStore.loadOnline(gate.id)?.reachBlock(today: todayLocal(gate.tz),
                                                     predictionEnd: service.onlinePredictionEnds[gate.id])
            ?? ChsModelStore.loadLegacyOnline(gate.id)?.reachBlock(today: todayLocal(gate.tz))
    }

    private func remainingDays(_ gate: ChsCurrentGateInfo) -> Int? {
        guard let window = onlineWindow(gate) else { return nil }
        let calendar = gateCalendar(gate)
        let now = appNow()
        let cachedEnd = window.shortCoverageEnd(anchor: dayLocal(now, gate.tz), through: now)
        let end = window.offlineValidUntil(predictionEnd: service.onlinePredictionEnds[gate.id] ?? cachedEnd)
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                       to: calendar.startOfDay(for: end)).day
    }

    private func managedState(_ download: ManagedDownload) -> (state: ManagedDownloadState, days: Int?) {
        switch download {
        case .fitted(let job):
            if job.status == .downloading || service.isProvisional(job.id) { return (.downloading, nil) }
            if job.status == .pending {
                return ((job.retryAfter ?? .distantPast) > appNow() ? .retrying : .queued, nil)
            }
            if job.status == .failed { return (.failed, nil) }
            return (.permanent, nil)
        case .online(let gate):
            switch service.onlineState(gate.id) {
            case .fetching: return (.downloading, nil)
            case .failed: return (.failed, nil)
            case .deferred: return (.retrying, nil)
            case .idle:
                if service.onlinePosition(gate.id) != nil { return (.queued, nil) }
            }
            guard onlineWindow(gate) != nil else { return (.notDownloaded, nil) }
            let days = remainingDays(gate) ?? 0
            return (days < 0 ? .expired : .available, days)
        }
    }

    private func sortRank(_ download: ManagedDownload) -> Int {
        let value = managedState(download)
        return downloadSortRank(value.state, remainingDays: value.days)
    }

    private func gateCalendar(_ gate: ChsCurrentGateInfo) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gate.tz
        return calendar
    }

    private func onlineRow(_ gate: ChsCurrentGateInfo) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(gate.name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(SN.paper)
                    .lineLimit(1)
                Text("Current · \(gate.region)")
                    .font(.caption)
                    .foregroundStyle(SN.foam.opacity(0.55))
                    .lineLimit(1)
                if onlineWindow(gate)?.hasVectors == false {
                    Text("Approximate axis speed")
                        .font(.caption)
                        .foregroundStyle(SN.foam.opacity(0.7))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                dismiss()
                openChsRoute(.currentGate(gate))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            OnlineDownloadStatus(gate: gate, window: onlineWindow(gate)) {
                service.fetchOnline(gate)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("download-row-\(gate.legacyID ?? gate.id)")
    }

    /// This job's navigation target — a job is identity only (ChsJob's doc
    /// comment), so the route is looked up from the same bundled catalogs the
    /// list and search already key off of. `ChsFitService.candidates` builds
    /// every job from exactly these two arrays, so the lookup always succeeds
    /// in practice; `nil` is handled anyway (issue #33's own instruction) so a
    /// row can never crash if that ever stops being true.
    private func route(for job: ChsJob) -> ChsRoute? {
        if job.isCurrent {
            return ChsCurrentGateInfo.all.first { $0.id == job.id }.map { .currentGate($0) }
        }
        return ChsStationInfo.all.first { $0.id == job.id }.map { .port($0) }
    }

    /// The job as a `StationItem`, for the row glyph's tone binding.
    private func item(for job: ChsJob) -> StationItem? {
        switch route(for: job) {
        case .currentGate(let gate): .chsCurrent(gate)
        case .port(let port): .chs(port)
        case .derivedGate, nil: nil  // derived gates never hold a job
        }
    }

    /// A tap opens the station's own detail — closes Downloads first, then
    /// pushes: `openChsRoute` always appends to the ROOT stack's path, so this
    /// works identically whether Downloads was reached from the list's status
    /// button or a detail's amber "See all downloads" card. A detail that
    /// presented the sheet stays exactly where it was on the back stack, under
    /// the newly pushed route — correct back-stack behavior (issue #33 §3),
    /// not something to special-case per presenting context.
    private func row(_ job: ChsJob) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(job.name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(SN.paper)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    // The promotion, made visible: this is the one you opened.
                    // On the subtitle line, so a badge never truncates a name.
                    if queue.isPromoted(job.id) {
                        MonoLabel(text: String(localized: "You opened", comment: "Marks a download promoted because its station was opened."), color: SN.amber, tracking: 1.2)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(SN.amber.opacity(0.16), in: Capsule())
                    }
                    Text(job.isCurrent
                        ? String(localized: "Current · \(job.region)", comment: "Download row station type and region. The value is catalog data.")
                        : String(localized: "Tide · \(job.region)", comment: "Download row station type and region. The value is catalog data."))
                        .font(.caption)
                        .foregroundStyle(SN.foam.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 5) {
                Text(statusText(job))
                    .font(.footnote)
                    .foregroundStyle(statusTint(job))
                if job.status == .downloading {
                    StationDownloadProgress(value: job.downloadProgress)
                        .frame(width: 100)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        // Gesture, never a Button/NavigationLink wrapper: this sheet can be
        // presented over the iPad split detail column, where Button press
        // tracking goes dead below the strip but tap gestures keep working
        // (same rule `activatable`/`TideAtPortLink` follow).
        .contentShape(Rectangle())
        .onTapGesture {
            guard let route = route(for: job) else { return }
            dismiss()
            openChsRoute(route)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("download-row-\(ChsModelStore.legacyIDs[job.id] ?? job.id)")
    }
}

extension ChsOnlineWindow {
    /// A confirmed cutoff is itself viewable. Other downloads need a full
    /// forward strip for the day they advertise.
    func offlineValidUntil(predictionEnd: Date?) -> Date {
        if predictionEnd == end { return end }
        return end.addingTimeInterval(-Timeline.forwardHours * 3600)
    }
}
