// Slackwater — GPL v3. The located station list (My Location tile + Near Me by
// distance), its search overlay, map pane, and floating toolbar.
import CoreLocation
import SwiftUI
import StoreKit

// MARK: - Station list

/// What the map's pin-tap preview panel is showing: a station's own card, or
/// the explanation for one we know about and may never serve (issue #401).
///
/// An enum rather than a sixth `StationItem` case. `StationItem` is what this
/// app means by "a station you can open" — it is what favorites, offline
/// downloads, search ranking, the widget picker and every detail view are
/// typed on — and these are exactly the stations you cannot. The compiler
/// keeps them apart here; a new case would have made every one of those
/// switches carry an arm for a station with nothing to show.
enum MapPreview: Equatable {
    case station(StationItem)
    case unavailable(UnavailableStation)

    /// What the map needs: mark this pin, pan it clear of the panel.
    var selection: MapSelection {
        switch self {
        case .station(let s): MapSelection(s)
        case .unavailable(let s): MapSelection(s)
        }
    }
}

struct StationListView: View {
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @State private var reviewVisit = ReviewRequestVisit()
    @State private var path = NavigationPath()
    @State private var query = ""
    @State private var showSettings = false
    @State private var showDownloads = false
    @ObservedObject private var premium = PremiumStore.shared
    @State private var showPremium = seedsPremiumSheet
    @State private var premiumOpening = seededPremiumFeature
    @State private var searching = false
    @State private var results: [StationItem] = []
    @State private var completedSearch: SearchInput?
    /// Tides/Currents narrowing, nil = everything. One persisted value for
    /// Near Me, search and every detail's Nearby, so a pick carries between
    /// them; `SeriesFilterChips` writes it.
    @AppStorage(seriesFilterKey) private var seriesFilter: StationSeries?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // -openMap: launch straight into the map (manual offline verification hook).
    @State private var showMap = CommandLine.arguments.contains("-openMap")
    /// One-shot: set by the detail-header title tap (issue #32) or the Nearby
    /// map, read by `mapPane` as a camera override, then cleared by
    /// `.onAppear`. The next fix landing or user pan owns the camera after that.
    @State private var mapFocus: (item: StationItem, zoom: Double)?
    /// Bumped on every focus tap and used as `mapPane`'s `.id`, so a focus
    /// always REMOUNTS the map — even on the pin-tap path where `showMap` is
    /// already true and the map instance would otherwise survive the
    /// push/pop. Distinct from the coordinate so re-focusing the SAME
    /// station twice still counts.
    @State private var mapFocusToken = 0
    /// The locate FAB was tapped with no fix to center on yet — the first fix
    /// that lands recenters the map, exactly once.
    @State private var pendingLocate = false
    /// Open the first-run destination once per list lifetime; Settings replay opens its place directly.
    @State private var hasOpenedTourStation = false
    /// A link opened a station. Set before the first appear, it keeps the
    /// tour push from replacing the station the user asked for.
    @State private var hasOpenedLink = false
    @AppStorage(locationAskedKey) private var locationAsked = false
    /// One-shot like `mapFocus`: the locate remount lands at `locateZoom`
    /// instead of the discovery camera; cleared by the same `.onAppear`.
    @State private var locateFocus = false
    /// The pin-tap preview: the tapped station's card over the map, one tap
    /// from its full detail. Tapping open water (or swiping the card down)
    /// dismisses it.
    ///
    /// One state, not one per kind: the panel shows exactly one thing, and
    /// two optionals that must never both be set is a bug waiting for the
    /// tap that sets the second without clearing the first.
    @State private var mapPreviewCover: CGFloat = 0
    @State private var mapPreview: MapPreview?
    @State private var mapStationChoice: StationItem?
    @Environment(\.openURL) private var openURL
    @AppStorage(unitsKey, store: AppGroup.defaults) private var units = heightUnits()
    /// A unit change must rebuild the GeoJSON readings as well as the legend.
    @AppStorage(speedUnitKey, store: AppGroup.defaults) private var speedUnit = "kn"
    @ObservedObject private var loc = LocationService.shared
    @ObservedObject private var recents = RecentsStore.shared
    @ObservedObject private var favorites = FavoritesStore.shared
    @ObservedObject private var chosen = ChosenStationsStore.shared
    @ObservedObject private var chs = ChsFitService.shared
    // Size class, not device, picks the layout (web styles.css breakpoints):
    // regular = the ≥62rem persistent-sidebar grid; compact = the phone stack.
    // iPad Slide Over / narrow Split View is compact and gets the phone layout.
    @Environment(\.horizontalSizeClass) private var hSize

    /// The replacement chooser for a tombstoned station, if open.
    @State private var chooser: StationMatches?
    @State private var linkedRemovedStationID: String?
    /// Regular width opens the first row once, on the first appearance only.
    @State private var didAutoSelect = false
    /// The real, fixed FAB footprint — named so the clearance below is tied
    /// to the actual geometry (`fab()`'s circle + `fabBar`'s bottom padding)
    /// rather than a second, independently-editable literal.
    private static let fabSize: CGFloat = 56
    private static let fabBarBottomPadding: CGFloat = 24
    private static let fabFootprint: CGFloat = fabSize + fabBarBottomPadding
    /// Footprint plus the 16pt of breathing room the design intends — the
    /// bare footprint is flush contact (last card touching the FABs), which
    /// is not the floor we want. Both the base and the clamp use this.
    private static let fabClearanceBase: CGFloat = fabFootprint + 16
    /// Extra breathing room at large text sizes. NOT a correctness
    /// requirement: `fab()` is `.font(.system(size: 21))` inside a fixed 56pt
    /// frame plus `fabBar`'s 24pt bottom padding, so the footprint this has to
    /// clear is CONSTANT at every content-size category. A flat
    /// `fabClearanceBase` would already clear the FABs everywhere — the last
    /// card is not going to end up under them.
    ///
    /// What `@ScaledMetric` buys is proportion: at large sizes the gap grows
    /// with the rows around it instead of reading as a hairline (+210pt at
    /// AX5, measured). What it costs is that
    /// `@ScaledMetric` scales in BOTH directions, so below the default
    /// category it would shrink the gap below the intended margin — which is
    /// the only thing the `max(...)` clamp at the call site undoes. Kept
    /// because it is harmless and the measured behaviour is good; if it ever
    /// needs to go, the honest replacement is the flat base, not a rewrite.
    @ScaledMetric(relativeTo: .body) private var fabClearance: CGFloat = Self.fabClearanceBase

    private var regular: Bool { hSize == .regular }
    private var imperial: Bool { units == "imperial" }
    /// The fix the list ranks by — only while authorized.
    private var fix: (lat: Double, lon: Double)? {
        guard loc.authorized, let l = loc.location else { return nil }
        return (l.coordinate.latitude, l.coordinate.longitude)
    }
    /// What distances are measured from: the fix, then the last-opened
    /// station, then the Chesapeake Bay fallback on a genuine first run.
    private var anchor: (lat: Double, lon: Double) { loc.rankingAnchor }

    /// One definition, two attachment points (the root `.environment` below,
    /// and the re-forward into `.sheet(showDownloads)`) — kept as a single
    /// property so they can't drift apart.
    private var openChsRoute: (ChsRoute) -> Void { { path.append($0) } }

    /// The map-header title tap (issue #32): pop whatever detail is pushed,
    /// switch to the map, and hand it a one-shot focus on this station.
    /// Unconditional path reset (unlike the FAB toggle's `regular && showMap`
    /// case below) — this always fires FROM a pushed detail in both layouts,
    /// where the fabBar-toggle path only needs it at regular width.
    private var openMapFocused: (StationItem, Double) -> Void {
        { item, zoom in
            mapFocus = (item, zoom)
            mapFocusToken += 1
            path = NavigationPath()
            showMap = true
        }
    }

    private var reviewAvailable: Bool {
        scenePhase == .active && linkedRemovedStationID == nil &&
        !showMap && !searching && !showSettings && !showDownloads &&
        !showPremium && chooser == nil && !TourCoach.shared.armed
    }

    private var reviewOpportunity: Bool { reviewVisit.pending && path.isEmpty && reviewAvailable }

    var body: some View {
        Group {
            if regular {
                splitLayout
            } else {
                stackLayout
            }
        }
        // A pushed destination doesn't reliably
        // inherit environment attached to the NavigationStack itself when that
        // stack is NavigationSplitView's `detail:` column — attaching there
        // left `TideAtPortLink`'s `openTide` reading the default no-op on
        // iPad, tap included, in a live-logged repro. Attached here instead,
        // above BOTH layouts, delivery rides ordinary ancestor inheritance —
        // and there's exactly one attachment, so the two layouts can't drift.
        .environment(\.reviewVisitID, reviewVisit.id)
        .environment(\.reviewForecastLoaded) { visitID in
            guard reviewVisit.forecastDidLoad(visitID: visitID, isNavigating: !path.isEmpty,
                                             isActive: scenePhase == .active) else { return }
            ReviewRequestPolicy.shared.recordForecastUse(at: appNow())
        }
        .environment(\.openTideDetail) { path.append($0) }
        // The nearby-station link's push — appends (a step deeper), never the
        // path reset `open` does: the station being left stays on the back
        // stack, exactly as TideAtPortLink behaves.
        .environment(\.openStationItem) { item in
            switch item {
            case .tide(let s): path.append(NoaaRoute.tide(s))
            case .current(let s): path.append(NoaaRoute.current(s))
            case .chs(let info): path.append(ChsRoute.port(info))
            case .chsGate(let gate): path.append(ChsRoute.derivedGate(gate))
            case .chsCurrent(let gate): path.append(ChsRoute.currentGate(gate))
            }
        }
        // Same reasoning, same attachment point — every CHS push (an online
        // gate's honesty card, a Downloads-sheet row) rides this one closure,
        // never a NavigationLink (OpenChsRouteKey doc comment, Theme.swift).
        // Dismiss-then-append (OfflineManagerView's row tap) still lands here:
        // this appends to the ROOT stack's path regardless of which presented
        // sheet or pushed screen the tap came from, so a detail that opened
        // the sheet stays under the newly pushed route on the back stack —
        // correct behavior, not a side effect to work around.
        .environment(\.openChsRoute, { openChsRoute($0) })
        // Same attachment point, same reasoning — the detail header lives
        // inside a pushed detail in both layouts, so ordinary ancestor
        // inheritance from here is enough; no `.sheet` re-forward needed
        // because a station detail never appears inside Settings or Downloads.
        .environment(\.openMapFocused, { openMapFocused($0, $1) })
        // Search is modal: hide the base surface from accessibility while the
        // overlay is up (VoiceOver correctness, and hit-tests resolve to the
        // overlay's cards, not identically-named cards underneath).
        .accessibilityHidden(searching)
        .sheet(isPresented: $showSettings) {
            SettingsView(onReplayTour: replayTour).environment(\.openChsRoute, { openChsRoute($0) })
        }
        // Re-forwarded explicitly, not just inherited: `.sheet` content sits in
        // a separate presentation hierarchy that only crosses SYSTEM
        // environment keys (like `\.dismiss`) automatically — a custom key set
        // above the `.sheet(...)` call resolves to `openChsRoute`'s no-op
        // `defaultValue` inside it otherwise (confirmed live: the row's
        // `dismiss()` fired, the following `openChsRoute(route)` silently did
        // nothing). Every `.sheet` that can present `OfflineManagerView` needs
        // this same re-forward — see `ChsWaitingView` and `CurrentDetailView`.
        .sheet(isPresented: $showDownloads) { OfflineManagerView().environment(\.openChsRoute, { openChsRoute($0) }) }
        .sheet(isPresented: $showPremium, onDismiss: { premiumOpening = nil }) {
            PremiumView(opening: premiumOpening)
        }
        .onChange(of: path.count) { old, new in
            reviewVisit.navigationChanged(from: old, to: new, available: reviewAvailable)
        }
        .onChange(of: reviewAvailable) { _, available in
            reviewVisit.availabilityChanged(available)
        }
        .task(id: reviewOpportunity) {
            guard reviewOpportunity, !reviewRequestsDisabled else { return }
            // Let the back transition finish; a new destination or sheet cancels this task.
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            // TestFlight cannot display reviews; preserve its history for an App Store install.
            guard case .verified(let transaction) = try? await AppTransaction.shared,
                  !Task.isCancelled, reviewOpportunity else { return }
            guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  ReviewRequestPolicy.shared.consumeRequest(version: version, at: appNow(), environment: transaction.environment) else { return }
            requestReview()
            reviewVisit.pending = false
        }
        .onOpenURL(perform: handleDeepLink)
        .onContinueUserActivity(stationActivityType) { activity in
            guard let id = activity.userInfo?["stationID"] as? String,
                  let url = deepLink(forStationID: id) else { return }
            handleDeepLink(url)
        }
        // A tapped alert carries the same station link a share does.
        .onReceive(AlertTap.shared.$url) { url in
            guard let url else { return }
            handleDeepLink(url)
            // Cleared on the next turn: a value set from inside its own @Published emission is
            // overwritten when the emission finishes, and the link would open again later.
            Task { @MainActor in AlertTap.shared.url = nil }
        }
        .sheet(item: $chooser) { place in
            StationChooserSheet(place: place,
                                anchor: place.replacing.map { (lat: $0.lat, lon: $0.lon) } ?? anchor,
                                // Distances are from where the removed station was, named only when its tombstone can.
                                anchorName: place.replacing.flatMap { StationTombstone.byId[$0.id]?.name }) { item in
                if let dead = place.replacing?.id { favorites.replace(dead, with: item.id) }
                open(item)
            }
        }
        // Search covers everything — list, map, and (regular) the detail pane.
        .overlay { if searching { searchOverlay } }
        .onAppear {
            loc.refreshIfAuthorized()
            // A Canadian place keeps the tour armed on its waiting page until usable predictions arrive.
            if TourCoach.shared.armed, !hasOpenedTourStation, !hasOpenedLink,
               let item = StationItem.byId[tourStationID(near: loc.location?.coordinate)] {
                hasOpenedTourStation = true
                open(item)
            }
            // The one launch ask. After this, `askCard` is the way back to
            // the prompt for an app iOS has reset to undecided.
            if !locationAsked {
                locationAsked = true
                loc.request()
            }
        }
        // First connected launch: the auto-fit set around where this list is
        // ranked downloads in the background, nearest-first, and the nearby
        // online gates shown on the list prefetch. Interrupted work retries automatically.
        //
        // `anchor`, not `fix` (#178): the list ranks from `rankingAnchor` —
        // fix, then last-opened, then Chesapeake Bay — and adopting only on a live
        // fix would give a user who denied location, or whose fix has not
        // landed yet, a Near Me list ranked around one place and a download
        // set built around another: every row on the first screen left outside
        // the automatic queue. `adopt` is accretive and `prioritize`
        // re-sorts, so a real fix landing later still wins on `.onChange`.
        .task {
            ChsFitService.shared.prioritize(lat: anchor.lat, lon: anchor.lon,
                                             favorites: favorites.ids,
                                             visibleID: firstListItem?.id)
            ChsFitService.shared.startIfNeeded()
        }
        // iCloud can deliver favorites after the first task has run.
        .onChange(of: favorites.ids) { _, ids in
            ChsFitService.shared.prioritizeFavorites(ids, after: firstListItem?.id)
        }
        // A fix landing (or moving) re-orders what is still queued.
        .onChange(of: loc.location) { _, new in
            guard let l = new else { return }
            ChsFitService.shared.prioritize(lat: l.coordinate.latitude, lon: l.coordinate.longitude)
            if pendingLocate {
                pendingLocate = false
                if showMap { mapFocusToken += 1 }
            }
        }
    }

    /// A NOAA station's detail, resolved from the identity on the path. The
    /// record decodes here rather than in the row that pushed it (#317); a
    /// bundled id always has one, so the empty branch is unreachable.
    @ViewBuilder private func noaaDetail(_ route: NoaaRoute) -> some View {
        switch route {
        case .tide(let info):
            if let record = info.tideRecord { TideDetailView(record: record).id(record.id) }
        case .current(let info):
            if let record = info.currentRecord { CurrentDetailView(record: record).id(record.id) }
        }
    }

    /// iPhone (and iPad Slide Over): the map swaps in-place for the list;
    /// both FABs persist over either (the left one as Search or My Location).
    private var stackLayout: some View {
        NavigationStack(path: $path) {
            ZStack {
                if showMap { mapPane } else { listPane }
                fabBar
            }
            .navigationDestination(for: TideStationRecord.self) { TideDetailView(record: $0).id($0.id) }
            .navigationDestination(for: CurrentStationRecord.self) { CurrentDetailView(record: $0).id($0.id) }
            .navigationDestination(for: NoaaRoute.self) { noaaDetail($0) }
            .navigationDestination(for: DerivedGateRecord.self) { DerivedGateDetailView(record: $0).id($0.gate.id) }
            .navigationDestination(for: ChsRoute.self) { ChsDetailView(route: $0).id($0.stationID) }
            .navigationDestination(for: UnavailableStation.self) { UnavailableDetailView(station: $0).id($0.id) }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    /// Regular width — the web's tablet-and-up layout (styles.css ≥62rem):
    /// the list earns permanent space as a 320pt sidebar (20rem on web), and
    /// the detail is the content pane with its own stack so a row or map-pin
    /// tap replaces what's shown rather than covering the list.
    /// The FABs live in the sidebar column (the list is always on
    /// screen, so the sidebar is where you act), and the toggle drives the
    /// detail pane's content — map ⇄ placeholder/detail. Opening the map
    /// clears the shown detail; a pin tap swaps back and opens it.
    private var splitLayout: some View {
        NavigationSplitView(columnVisibility: .constant(.doubleColumn)) {
            ZStack {
                listPane
                fabBar
            }
            .navigationSplitViewColumnWidth(320)
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    if showMap { mapPane } else { detailPlaceholder }
                }
                // .id(station) — a second station of the SAME kind lands at the
                // same depth with the same destination type, which is the same
                // SwiftUI identity: @State survives, so the detail kept the
                // previous station's built `timeline` (guarded `if timeline ==
                // nil`) and its map camera (set once in `makeUIView`, and
                // `updateUIView` is a no-op). The header title updated, the
                // chart and map did not — build 13 on iPad, most visible in
                // the split layout where a sidebar tap swaps the pane without
                // a pop. A different station is a different view; say so.
                .navigationDestination(for: TideStationRecord.self) { TideDetailView(record: $0).id($0.id) }
                .navigationDestination(for: CurrentStationRecord.self) { CurrentDetailView(record: $0).id($0.id) }
                .navigationDestination(for: NoaaRoute.self) { noaaDetail($0) }
                .navigationDestination(for: DerivedGateRecord.self) { DerivedGateDetailView(record: $0).id($0.gate.id) }
                .navigationDestination(for: ChsRoute.self) { ChsDetailView(route: $0).id($0.stationID) }
            .navigationDestination(for: UnavailableStation.self) { UnavailableDetailView(station: $0).id($0.id) }
                .toolbar(.hidden, for: .navigationBar)
            }
            // A regular-width launch opens on the first row rather than the
            // "Pick a station" placeholder: the My Location station when
            // there is a fix, else the first row the list renders. Once only,
            // and only into an empty pane — coming back from a detail leaves
            // the placeholder alone, and an existing pick is never overridden.
            .onAppear {
                guard !didAutoSelect else { return }
                didAutoSelect = true
                guard path.isEmpty, !showMap, let first = firstListItem else { return }
                RecentsStore.shared.skipNextRecordID = first.id
                open(first)
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    /// The first row the list actually renders: the My Location hero when a fix
    /// has landed, else the leading Favorite (Favorites is the top group without
    /// a hero), else the nearest station — Near Me's first card.
    private var firstListItem: StationItem? {
        let a = anchor
        if fix == nil, let favorite = items(favorites.ids).first { return favorite }
        let near = RankedStations.near(lat: a.lat, lon: a.lon)
        return near.ranked.first.flatMap { StationItem.byId[near.groups.shown($0.id)] }
    }

    /// The content pane before any pick — same canvas, an invitation, not blank.
    private var detailPlaceholder: some View {
        ZStack {
            CanvasBackground()
            VStack(spacing: 14) {
                Image(systemName: "water.waves")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(SN.foam.opacity(0.5))
                Text("Pick a station")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(SN.paper.opacity(0.9))
                Text("Tides and currents open here.")
                    .font(.footnote)
                    .foregroundStyle(SN.foam.opacity(0.55))
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    /// The list surface both layouts share: canvas + grouped List. Search
    /// lives on the floating button; utilities are at the end of the list.
    private var listPane: some View {
            ZStack {
                CanvasBackground()
                // A List (not ScrollView) so the group rows carry native
                // .swipeActions — restyled to the same canvas: clear rows,
                // no separators, no insets.
                List {
                    Group {
                        if let id = linkedRemovedStationID {
                            sectionLabel(String(localized: "Station unavailable", comment: "Unavailable-stations section heading."))
                            removedCard(id).padding(.bottom, 12)
                        }
                        locatedSections
                        footer
                        // max: never shrinks below the intended footprint + margin at small text sizes.
                        Color.clear.frame(height: max(fabClearance, Self.fabClearanceBase))  // scroll clear of the FABs
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
                // Named so UI tests scroll THIS container: at regular width the
                // detail pane is a scroll view too, and since it opens on a
                // station, "the first scroll view" is ambiguous.
                .accessibilityIdentifier("station-list")
            }
            .toolbar(.hidden, for: .navigationBar)
    }

    /// The in-place map surface: no header or close; the List FAB is the way
    /// back.
    private var mapPane: some View {
        // `mapFocus` wins when set (header-title tap #32, Nearby map): centers
        // on that station at the zoom it asked for rather than the
        // fix/discovery camera. `.id(mapFocusToken)` forces a remount on every
        // focus, so `makeUIView` handles the camera even on the pin-tap path
        // where the pane is already mounted (`showMap` stayed true across the
        // push/pop).
        ZStack(alignment: .bottom) {
            MapViewRepresentable(
                center: mapCenterOverride
                    ?? mapFocus.map { CLLocationCoordinate2D(latitude: $0.item.latitude, longitude: $0.item.longitude) }
                    ?? fix.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    ?? RecentsStore.shared.lastOpened.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    }
                    // Match the list's first-run ranking area.
                    ?? CLLocationCoordinate2D(latitude: firstRunFix.lat, longitude: firstRunFix.lon),
                zoom: mapFocus?.zoom ?? (locateFocus ? locateZoom : discoveryZoom),
                selected: mapPreview?.selection,
                previewCover: mapPreviewCover,
                onSelect: { item in
                    if stationsAtMapPin(item).count > 1 { mapStationChoice = item }
                    else { previewMapStation(item) }
                },
                onSelectUnavailable: { station in
                    withAnimation(reduceMotion ? nil : .snappy) { mapPreview = .unavailable(station) }
                },
                onDeselect: { withAnimation(reduceMotion ? nil : .snappy) { mapPreview = nil } }
            )
            .id(mapFocusToken)
            .accessibilityIdentifier("map-canvas")
            // Consumed once: the next appearance of this pane (fab toggle, a
            // fresh pick) starts from the fix/discovery camera again, not a
            // stale focus from a station visited an hour ago. The preview
            // resets with it.
            .onAppear {
                mapFocus = nil
                locateFocus = false
                mapPreview = nil
                mapStationChoice = nil
            }
            .ignoresSafeArea()

            // The pin-tap preview: our own bottom panel, NOT a `.sheet` —
            // `.sheet(item:)` re-negotiates detents when the item swaps and
            // UIKit falls back to full height, an iteration of fixed and
            // measured detents could not stop. Here the panel hugs the card
            // by construction. `.id(item.id)` is load-bearing: without it a
            // second pin tap updates the same card view and its `@State`
            // graph never re-resolves — the new station wears the old one's
            // curve.
            VStack(spacing: 8) {
                if let preview = mapPreview {
                    previewPanel(preview)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                mapLegend.padding(.horizontal, 80)
            }
            .padding(.bottom, 11)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { mapPreviewCover = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            // Match the Dynamic Island's edge spacing, measured from the screen, not the safe area.
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .sheet(item: $mapStationChoice) { pin in
            NavigationStack {
                List(stationsAtMapPin(pin)) { item in
                    Button {
                        mapStationChoice = nil
                        previewMapStation(item)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(item.placeLabel)
                            Text(item.kindLabel).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("map-station:\(item.id)")
                }
                .navigationTitle("Pick a station")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { mapStationChoice = nil }
                    }
                }
            }
        }
        .background(SN.canvas.ignoresSafeArea())
    }

    private func previewMapStation(_ item: StationItem) {
        withAnimation(reduceMotion ? nil : .snappy) { mapPreview = .station(item) }
    }

    private var mapLegend: some View {
        Button { showSettings = true } label: {
            VStack(spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { mapLegendEntries }
                    VStack(spacing: 3) { mapLegendEntries }
                }
                .fontWeight(.medium)
                // App Store review notes promise this disclaimer on the map.
                Text("Not for navigation.")
            }
            .font(.caption2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(SN.foam)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            // On iOS 26, plain buttons otherwise pass taps between the rows through to the map.
            .contentShape(RoundedRectangle(cornerRadius: 24))
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24))
            .shadow(color: SN.shadow.opacity(0.4), radius: 10, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Settings"))
        .accessibilityIdentifier("map-disclaimer")
    }

    @ViewBuilder private var mapLegendEntries: some View {
        mapLegendEntry(String(localized: "Tides", comment: "Tide category, filter, or height-unit heading."),
                       unit: heightUnit(imperial: imperial), symbol: "circle.fill")
        mapLegendEntry(String(localized: "Currents", comment: "Current category, filter, or speed-unit heading."),
                       unit: speedUnitLabel(speedUnit), symbol: "arrow.up")
    }

    private func mapLegendEntry(_ title: String, unit: String, symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text("\(title) \(unit)", comment: "Two adjacent values: nearby distance and bearing, or map category and unit.")
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(title) \(spokenUnit(unit))", comment: "Two adjacent values: nearby distance and bearing, or map category and unit."))
    }

    /// The preview panel: what the tapped pin has to say, over the map.
    /// Swipe down (or tap open water) dismisses. A station's card opens its
    /// detail on a second tap; an unavailable station's explanation has
    /// nothing to open, which is the whole point of it.
    /// The card itself over the map — no slab, no grabber. `StationCard`
    /// already brings its own rounded chrome and shadow, so wrapping it in a
    /// second container just drew a box around a box. The canvas backing is
    /// still needed: the card's own fill is 5% white, made for the list's
    /// dark ground, and over imagery it would be a ghost.
    @ViewBuilder private func previewPanel(_ preview: MapPreview) -> some View {
        Group {
            switch preview {
            case .station(let item):
                cardFace(item, eager: true)
                    .frame(minHeight: 168)   // a fresh card is short until its curve resolves
                    .background(SN.canvas, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: SN.shadow.opacity(0.4), radius: 14, y: 8)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        mapPreview = nil
                        if regular { showMap = false }  // the detail pane shows the pick
                        open(item)
                    }
                    .accessibilityIdentifier("map-preview-card")
                    .accessibilityAddTraits(.isButton)
            // No tap-to-open: there is nothing to open, which is the point.
            case .unavailable(let station):
                unavailableCard(station)
                    // The whole card opens the page, not just the trailing
                    // link — the station card beside it is tappable across its
                    // whole surface, and a card that looks the same but only
                    // answers on one word is a card people think is dead.
                    .contentShape(Rectangle())
                    .onTapGesture { openUnavailable(station) }
                    // ChsAmberCard bakes a 16pt horizontal inset for the
                    // list, where it is one row among many. Here it IS the
                    // panel, so the inset is cancelled and `previewPanel`'s
                    // own 12 applies — the same gutter the station card gets.
                    // ponytail: negative padding rather than an inset
                    // parameter on a component with four other callers.
                    .padding(.horizontal, -16)
                    // Its fill is `accent.opacity(0.1)`, made for the list's
                    // dark ground. Over imagery that is a ghost, so the slab
                    // the station card gets is needed here too.
                    .background(SN.canvas, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: SN.shadow.opacity(0.4), radius: 14, y: 8)
            }
        }
        .id(preview.selection.id)
        .padding(.horizontal, 12)
        .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
            guard drag.translation.height > 40 else { return }
            withAnimation(reduceMotion ? nil : .snappy) { mapPreview = nil }
        })
    }

    /// The ring's card: almost wordless on purpose (issue #401). Someone who
    /// tapped a ring in a harbour is asking "is this app broken", and that
    /// answer is a short status; the licence argument, the ask and the nearest
    /// alternatives are all a tap away in `UnavailableDetailView`.
    ///
    /// NO REGION on the headline, which is why the second line is a bare
    /// status. `region` is the country for 9 of the 139 rows — Alboran and
    /// Valencia are filed under "Spain", F3platform under "Netherlands" — so
    /// "Netherlands — predictions unavailable" is a card claiming a whole country
    /// is unavailable while the app ships 137 Dutch stations. The place is
    /// already on screen under the card; the detail page's header carries it
    /// in the one spot where it reads as context rather than as the subject.
    ///
    /// Steel, not amber: amber is this app's word for "these numbers aren't
    /// what you think", and there are no numbers here. It is the same
    /// `PIN_NEUTRAL` the ring on the map is drawn in — one meaning, one value.
    private func unavailableCard(_ station: UnavailableStation) -> some View {
        ChsAmberCard(title: station.name,
                     headline: "Predictions unavailable.",
                     action: "About this station",
                     identifier: "unavailable-station-card",
                     icon: "lock",
                     accent: SN.steel,
                     iconLabel: "Unavailable") {
            openUnavailable(station)
        }
    }

    /// Settings' "Show the tour again". A sheet dismissal does not re-fire
    /// this view's `.onAppear`, so the
    /// existing armed-tour `.onAppear` path can never claim this — open the
    /// station directly instead. `open` pushes it, and the pushed detail's
    /// own `begin()` fires once its timeline builds, the same as any other
    /// first-run open.
    private func replayTour() {
        TourCoach.shared.replay()
        guard let item = StationItem.byId[tourStationID(near: loc.location?.coordinate)] else { return }
        hasOpenedTourStation = true
        open(item)
    }

    /// Push an unavailable station's page. One definition, two callers (the
    /// card's link and the card itself), so the two cannot drift.
    private func openUnavailable(_ station: UnavailableStation) {
        mapPreview = nil
        if regular { showMap = false }  // the detail pane shows the pick
        path.append(station)
    }

    /// The app's URL scheme (Info.plist CFBundleURLTypes). Widgets emit
    /// both routes: locked accessory widgets → premium (the Premium sheet), home widgets
    /// and the free ones' deepLink → station/<id> (HomeWidgets.swift). Named
    /// rather than inline because user activities and alert taps route
    /// through it too.
    private func handleDeepLink(_ url: URL) {
        // A universal link arrives here too, not through a separate callback.
        if let link = stationLink(from: url) {
            // A slug this build doesn't know — an older build, or a station
            // that has since left the bundle — opens nothing. It can never open
            // something else: a slug is allocated once and never reused.
            if let item = stationItem(for: link) { openLinked(item, at: link.instant) }
            return
        }
        guard url.scheme == "slackwater" else { return }
        switch url.host {
        #if PREMIUM_ENABLED
        case "premium": premiumOpening = .lockScreen; showPremium = true
        #endif
        // `stationID(from:)`, never `pathComponents` — see DeepLink.swift.
        case "station":
            let id = stationID(from: url)
            if let item = StationItem.byId[id] {
                openLinked(item)
            } else if StationTombstone.byId[id] != nil {
                path = NavigationPath()
                showMap = false
                showSettings = false
                showDownloads = false
                showPremium = false
                searching = false
                chooser = nil
                mapStationChoice = nil
                linkedRemovedStationID = id
            }
        default: break
        }
    }

    /// A link that cold-launches a first run races `.onAppear`'s tour push,
    /// and SwiftUI does not order the two. Either way the linked station
    /// wins: landing first, it stops the push; landing second, it replaces
    /// the pushed station, and the tour moves to the station the user
    /// actually asked for.
    private func openLinked(_ item: StationItem, at instant: Date? = nil) {
        mapStationChoice = nil
        hasOpenedLink = true
        if hasOpenedTourStation { TourCoach.shared.handOff(to: item.id) }
        open(item, at: instant)
    }

    /// Show a station picked anywhere (row tap in regular, map pin tap in
    /// both). Replaces the path rather than appending to it: in the split
    /// layout that swaps the shown detail; in the stack the path is empty
    /// here anyway.
    ///
    /// `at` is the moment a shared link carried; the pushed detail scrubs to
    /// it (ScrubDetailScaffold). Nil — every other caller — means "now".
    private func open(_ item: StationItem, at instant: Date? = nil) {
        linkedRemovedStationID = nil
        #if STILLWELL_COMPARISON
        LinkedInstant.shared.request = .init(station: item.id)
        #endif
        LinkedInstant.shared.pending = instant.map { .init(station: item.id, at: $0) }
        // Regular width: the sidebar (and its focused search field) stays on
        // screen when a detail opens, so the keyboard would sit over the new
        // detail — drop it. On iPhone the push dismisses it anyway. Only a text
        // field gives way: the open chart holds first responder for the arrow
        // keys, and opening its own station again keeps it on screen.
        if UIApplication.shared.connectedScenes.contains(where: {
            ($0 as? UIWindowScene)?.windows.contains(where: \.isEditingText) == true
        }) {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
        }
        // One mutation, not a reset followed by an append: the stack never
        // observes an intermediate empty path.
        var next = NavigationPath()
        switch item {
        case .tide(let s): next.append(NoaaRoute.tide(s))
        case .current(let s): next.append(NoaaRoute.current(s))
        // Every CHS station routes the same way, fitted or not: ChsDetailView
        // shows the real detail when the model is there and the ⚠️ download
        // explanation when it isn't. A tap is never a dead tap.
        case .chs(let info): next.append(ChsRoute.port(info))
        case .chsGate(let gate): next.append(ChsRoute.derivedGate(gate))
        case .chsCurrent(let gate): next.append(ChsRoute.currentGate(gate))
        }
        if path != next { reviewVisit.beginVisit() }
        path = next
    }

    // The stations: My Location → Favorites → Near Me → Recents —
    // search is the discovery path for the rest of the catalog. Without a fix
    // the ranking anchors on the Chesapeake Bay fallback, and the My Location slot
    // holds the amber denied card when location is off. Dedupe: ListGroups —
    // each station renders once, My Location > Favorites > Near Me > Recents.
    @ViewBuilder private var locatedSections: some View {
        let anchor = anchor
        // Ranked once per fix, not once per render (RankedStations).
        // Same-named stations collapse to their nearest in Near Me only;
        // Recents are uncollapsed (explicit picks stay exact). The rest are behind
        // the chooser on each station page, and a pick there is the one shown.
        let (ranked, places) = RankedStations.near(lat: anchor.lat, lon: anchor.lon)
        // Both series under My Location: the nearest station plus the nearest
        // of the other series inside the nearby radius — "closest" must not
        // mean tide or current by accident of geography.
        // A chosen namesake stands in for the nearest here too, as in Near Me.
        let heroItems = fix == nil ? []
            : StationItem.heroItems(ranked: ranked, lat: anchor.lat, lon: anchor.lon)
                .compactMap { StationItem.byId[places.shown($0.id)] }
        // The filter narrows Near Me only. The hero cards stay unfiltered
        // (they answer "where am I", not "what am I looking for"), and
        // Favorites/Recents are explicit picks a filter must not hide.
        let nearIds = seriesFilter.map { series in
            places.shownIds.filter { StationItem.byId[$0]?.series == series }
        } ?? places.shownIds
        let heroIds = heroItems.map(\.id)
        let favoriteIds = favorites.ids.filter { $0 != linkedRemovedStationID }
        // With hero cards the nearest is already on screen — 4 more; without, 5.
        let nearCount = fix == nil ? 5 : 4
        let groups = ListGroups(heroIds: heroIds,
                                favoriteIds: favoriteIds,
                                // Uncollapsed on purpose: a station opened via the chooser is an explicit
                                // pick, same principle StationGroups grants Favorites — collapsing it
                                // would let Recents silently show and reopen the nearest namesake
                                // instead. Near Me stays collapsed: distance ranking is not user choice.
                                recentIds: recents.ids,
                                rankedIds: nearIds,
                                nearCount: nearCount)

        // The automatic tier is what the list is rendering, and `ListGroups`
        // has just computed exactly that — except for the filter, which the
        // cohort must ignore (spec §What "in view" means). Filtering to
        // Currents says what the user wants to LOOK at, not what to fetch, so
        // the cohort takes the SAME nearCount prefix off the unfiltered
        // ranking. `seriesFilter` is `@AppStorage`, so a filtered cohort also
        // persists: a chip left on would make every later launch download
        // currents only. Worse, with no hero (`fix == nil`) `capture` keys
        // novelty on the id set, so a chip tap would re-capture and reset
        // the session answer — a filter undoing a "Not now", which is exactly
        // the flap the latch exists to prevent. Unfiltered, the chips cannot
        // reach it. Second pass only when a chip is on: with no filter
        // `nearIds` IS `places.shownIds` and `groups` is already the answer.
        let cohortGroups = seriesFilter == nil ? groups
            : ListGroups(heroIds: heroIds, favoriteIds: favoriteIds,
                         recentIds: recents.ids, rankedIds: places.shownIds,
                         nearCount: nearCount)
        let downloads = DownloadListContext(groups: cohortGroups, ranked: ranked, hasFix: fix != nil)
        let nearestID = downloads.nearestID
        // The strip renders a zero-height row rather than EmptyView
        // precisely so this modifier has somewhere to live (DownloadStrip).
        DownloadStrip(
            state: downloadStripState(cohort: chs.cohort, queue: chs.queue,
                                      online: chs.onlineDownloads, tier: chs.tier,
                                      declined: chs.suppressDownloadOffer(nearestID: nearestID, authorized: loc.authorized),
                                      remaining: chs.remainingBeyondCohort),
            onOpen: { showDownloads = true },
            onAccept: {
                if let next = chs.tier.next { ChsFitService.shared.accept(next, nearestID: nearestID) }
            },
            onDecline: { ChsFitService.shared.recordDownloadAnswer(nearestID: nearestID) })
            // On CHANGE, not on every body evaluation. Dispatching the
            // capture from inside the builder ran it on every render, and a
            // render happens on every queue tick — so a capture could land
            // mid-flight in the list's own row animations, publish, and
            // force a second update the list had not finished the first of.
            // UICollectionView aborts the app for that, which is how it
            // showed up: an intermittent crash while removing a favourite,
            // reproducible in ListAndFavoritesTests about half the time.
            //
            // `capture` is already idempotent (it returns false unless the
            // place is new), so this is not a correctness change — it is the
            // difference between asking it constantly and asking it when the
            // answer can differ.
            .onChange(of: downloads, initial: true) { _, context in
                ChsFitService.shared.captureCohort(ids: context.ids, heroID: context.heroID)
            }

        // My Location slot: the hero tile, its locating state, the amber
        // denied card, or — the choice never made — the ask card. Keep the
        // slot mounted while Core Location finds a fix.
        Group {
            if let fix, !heroItems.isEmpty {
                MyLocationTile(items: heroItems, fix: fix, imperial: imperial,
                               approximate: loc.accuracyAuthorization == .reducedAccuracy) { item in
                    itemCard(item, km: item.km(fromLat: fix.lat, lon: fix.lon), live: true)
                }
                    .transition(.opacity)
            } else if loc.authorized || loc.locating {
                // `locating` covers the launch ask: the system prompt is up
                // over this list, so the slot says it is finding a location.
                MyLocationLoadingTile(locating: loc.locating, fallback: fallbackLocationText)
                    .transition(.opacity)
            } else if loc.denied {
                VStack(alignment: .leading, spacing: 4) {
                    sectionLabel(String(localized: "My Location", comment: "Current-location section heading."))
                    unavailableCard
                }
            } else {
                // .notDetermined with no ask in flight. Not a first run, which
                // asks on appear: iOS's "Ask Next Time Or When I Share" (or an
                // expired "Allow Once") resets an answered app back to
                // undecided, and launch asks only once (`locationAsked`), so
                // this card is the way back to the prompt.
                VStack(alignment: .leading, spacing: 4) {
                    sectionLabel(String(localized: "My Location", comment: "Current-location section heading."))
                    askCard
                }
            }
        }
        .animation(.easeInOut(duration: 0.25),
                   value: fix.map { formatCoord(lat: $0.lat, lon: $0.lon) })

        // Favorites: starred stations, insertion order, managed by swipe.
        // Iterated by ID, not by resolved item: a favorite whose station has
        // left the bundle still gets a row (issue #91). Everywhere else a
        // resolve miss can only be a station the ranking itself produced, so
        // there is nothing to miss.
        if !groups.favorites.isEmpty {
            sectionLabel(String(localized: "Favorites", comment: "Favorite-stations section heading."))
            ForEach(groups.favorites, id: \.self) { id in
                if let item = StationItem.byId[id] {
                    itemCard(item, live: true)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                        // Remove re-files to Recents — neutral tint, no
                        // destructive full-swipe.
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { favorites.toggle(id) } label: {
                                Label("Unfavorite", systemImage: "star.slash")
                            }
                            .tint(SN.steel)
                        }
                } else {
                    removedCard(id)  // ChsAmberCard brings its own horizontal inset
                        .padding(.bottom, 12)
                }
            }
        }

        HStack(alignment: .firstTextBaseline) {
            MonoLabel(text: fix == nil && recents.lastOpened == nil
                        ? "Chesapeake Bay"
                        : String(localized: "Near Me", comment: "Nearby-stations section heading."),
                      isHeader: true)
            Spacer(minLength: 8)
            SeriesFilterChips()
        }
        .padding(.horizontal, 26)
        .padding(.top, 14)
        .padding(.bottom, 4)
        ForEach(items(groups.nearMe)) { item in
            itemCard(item, km: item.km(fromLat: anchor.lat, lon: anchor.lon))
                .padding(.horizontal, 16)
                // 8 + 4 = the 12pt gap Favorites gets from its single `.padding(.bottom, 12)`.
                .padding(.top, 8)
                .padding(.bottom, 4)
                .swipeActions(edge: .leading) {
                    Button { favorites.toggle(item.id) } label: {
                        Label("Favorite", systemImage: "star.fill")
                    }
                    .tint(SN.sun)
                }
        }

        // Recents after Near Me: recently viewed, most recent
        // first, minus everything already shown above. Same cards as Near Me;
        // no distance — a recent is an explicit pick, not a ranked one.
        let recentItems = items(groups.recents)
        if !recentItems.isEmpty {
            sectionLabel(String(localized: "Recents", comment: "Recent-stations section heading."))
            ForEach(recentItems) { item in
                itemCard(item)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .swipeActions(edge: .trailing) {
                        // True deletion — red destructive full-swipe.
                        Button(role: .destructive) { recents.remove(item.id) } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button { favorites.toggle(item.id) } label: {
                            Label("Favorite", systemImage: "star.fill")
                        }
                        .tint(SN.sun)
                    }
            }
        }
    }

    private func items(_ ids: [String]) -> [StationItem] {
        ids.compactMap { StationItem.byId[$0] }
    }

    private func sectionLabel(_ text: String) -> some View {
        MonoLabel(text: text, isHeader: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 26)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    /// Row activation in both layouts: the tap drives the path directly, never
    /// a hidden NavigationLink behind the card. The My Location tile is ONE
    /// List row holding two cards, and a row activates every link inside it —
    /// one tap there pushes both stations (#359). Same
    /// closure-not-NavigationLink rule the detail-to-detail environment keys
    /// follow (Theme.swift), and what the search results and map pins do.
    @ViewBuilder private func activatable<V: View>(_ view: V, _ item: StationItem) -> some View {
        // `.contain` groups the card's texts under one container while keeping
        // each addressable. The platform audit still reports every line inside
        // as its own small hit region; one element per card is the fix (#438).
        view.contentShape(Rectangle()).onTapGesture { open(item) }
            .accessibilityElement(children: .contain)
    }

    private var liveListVisible: Bool {
        #if PREMIUM_ENABLED
        premium.isPremium && (regular || (path.isEmpty && !showMap)) && !searching &&
            !showSettings && !showDownloads && !showPremium && chooser == nil
        #else
        false
        #endif
    }

    @ViewBuilder private func itemCard(_ item: StationItem, km: Double? = nil, live: Bool = false) -> some View {
        activatable(StationItemCard(item: item, imperial: imperial, km: km, liveEnabled: live && liveListVisible), item)
    }

    /// Explains a tombstoned station and offers alternatives near its last location.
    @ViewBuilder private func removedCard(_ id: String) -> some View {
        let gone = StationTombstone.byId[id]
        let isFavorite = favorites.contains(id)
        let copy = RemovedStationCopy(id: id, tombstone: gone, isFavorite: isFavorite)
        let origin = copy.origin(fallback: anchor)
        ChsAmberCard(title: copy.title,
                     headline: copy.headline,
                     expectation: copy.expectation,
                     action: String(localized: "Choose another station", comment: "Removed-station action."),
                     identifier: "removed-station-card",
                     icon: "mappin.slash",
                     iconLabel: String(localized: "Station removed", comment: "VoiceOver label for a removed-station icon.")) {
            chooser = StationMatches(place: gone?.name ?? String(localized: "Removed station", comment: "Removed-station chooser title."),
                                     matches: nearest(to: origin),
                                     replacing: .init(id: id, lat: origin.lat, lon: origin.lon))
        }
        .swipeActions(edge: .trailing) {
            if isFavorite {
                Button(role: .destructive) {
                    favorites.forget(id)
                    if linkedRemovedStationID == id { linkedRemovedStationID = nil }
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    /// The five stations nearest a point, for the replacement chooser.
    /// Deliberately not `RankedStations.near`: that memoises exactly one fix,
    /// and asking it about a removed station's position would evict the user's
    /// own ranking and re-sort the whole catalog on the next render. This runs
    /// once, on a tap.
    private func nearest(to origin: (lat: Double, lon: Double)) -> [StationItem] {
        Array(StationItem.rankedByDistance(StationItem.all, lat: origin.lat, lon: origin.lon)
            .prefix(5))
    }

    private var fallbackLocationText: String {
        let place = recents.lastOpened?.name ?? "Chesapeake Bay"
        return String(localized: "Showing places near \(place)", comment: "My Location fallback when there is no device location. The argument is the last-opened place name or the unchanged proper name Chesapeake Bay; displayed distances are from that place.")
    }

    /// Location never answered — same card shape as `unavailableCard`, but the
    /// action is the ask itself, not a trip to Settings: `.notDetermined` is
    /// the one state iOS still lets the app prompt from.
    private var askCard: some View {
        ChsAmberCard(title: String(localized: "Location unavailable", comment: "Location-denied card title."),
                     headline: fallbackLocationText,
                     action: String(localized: "Find tides near me", comment: "Request location permission action."),
                     identifier: "location-ask-card",
                     icon: "location.fill",
                     accent: SN.leaf,
                     iconLabel: String(localized: "Location", comment: "VoiceOver location icon label.")) {
            loc.request()
        }
    }

    /// Location denied — the app's one amber card (ChsAmberCard carries the
    /// contrast story), deep linking to where the permission is changed.
    private var unavailableCard: some View {
        ChsAmberCard(title: String(localized: "Location unavailable", comment: "Location-denied card title."),
                     headline: fallbackLocationText,
                     action: String(localized: "Go to Settings", comment: "Open iOS Settings to enable location."),
                     identifier: "location-denied-card",
                     icon: "location.slash",
                     iconLabel: String(localized: "Location unavailable", comment: "VoiceOver location-denied icon label.")) {
            if let url = SettingsPlatform.current.settingsURL(for: .location) {
                UIApplication.shared.open(url)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 20) {
            VStack(spacing: 0) {
                OfflineStatusButton { showDownloads = true }
                Rectangle().fill(SN.foam.opacity(0.12)).frame(height: 1)
                Button {
                    showSettings = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "gearshape").frame(width: 28)
                        Text("Settings")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SN.foam.opacity(0.4))
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if PREMIUM_ENABLED
                    Rectangle().fill(SN.foam.opacity(0.12)).frame(height: 1)
                    Button {
                        premiumOpening = nil
                        showPremium = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles").frame(width: 28)
                                .foregroundStyle(premium.hasPurchased ? SN.leaf : SN.foam)
                            if premium.hasPurchased {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(localized: "Slackwater supporter", comment: "Main list button for an active Premium supporter."))
                                    Text("You have Premium — thank you.")
                                        .font(.caption)
                                        .foregroundStyle(SN.foam.opacity(0.6))
                                }
                                .padding(.vertical, 8)
                            } else {
                                Text(String(localized: "Support Slackwater", comment: "Button that opens the Premium sheet, on the main list and in Settings."))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SN.foam.opacity(0.4))
                        }
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("support-slackwater")
                #endif
            }
            .font(.body)
            .foregroundStyle(SN.foam)
            .padding(.horizontal, 16)
            .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 20))

            VStack(spacing: 4) {
                Text("Slackwater").font(.subheadline.weight(.semibold))
                Text("by Open Waters").font(.caption)
            }
            .foregroundStyle(SN.foam.opacity(0.55))
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 24)
    }

    // MARK: - Floating toolbar (search bottom-left over the list, My Location
    // bottom-left over the map, list ⇄ map bottom-right over both)

    private var fabBar: some View {
        HStack {
            // Over the map the left FAB locates instead of searching — the
            // list toggle is one tap away and search lives there.
            fab(showMap ? "location" : "magnifyingglass",
                label: showMap
                    ? String(localized: "My Location", comment: "Map action using the person's location.")
                    : String(localized: "Search", comment: "Station search action.")) {
                if showMap { locateMe() } else { openSearch() }
            }
            Spacer()
            fab(showMap ? "list.bullet" : "map", label: showMap
                ? String(localized: "List", comment: "Switch to station list.")
                : String(localized: "Map", comment: "Switch to station map.")) {
                showMap.toggle()
                // Regular width: opening the map replaces the shown detail;
                // toggling back lands on the placeholder (the toggle is a
                // full surface swap, not a stack push).
                if regular && showMap { path = NavigationPath() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, Self.fabBarBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // The FABs sit above the map pane in the layout ZStack, so they would
        // float ON the preview panel. Duck while it owns the bottom edge.
        .opacity(mapPreview == nil ? 1 : 0)
        .allowsHitTesting(mapPreview == nil)
        .animation(.snappy, value: mapPreview == nil)
    }

    /// The toolbar button: 56pt glass circle.
    private func fab(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(SN.foam)
                .frame(width: Self.fabSize, height: Self.fabSize)
                .glassEffect(.regular.interactive(), in: Circle())
                .shadow(color: SN.shadow.opacity(0.4), radius: 10, y: 6)
        }
        .accessibilityLabel(label)
    }

    /// The map's locate FAB. With a fix: remount (`mapFocusToken`) so
    /// `makeUIView` recenters on it at `locateZoom` — the fix is already first
    /// in `mapPane`'s camera chain — and refresh it in the background. Without one: ask (or
    /// re-request), and let the `.onChange(of: loc.location)` above recenter
    /// when it lands. Denied goes to Settings, the only place the answer can
    /// change.
    private func locateMe() {
        if loc.denied {
            if let url = SettingsPlatform.current.settingsURL(for: .location) { openURL(url) }
            return
        }
        locateFocus = true
        if fix != nil { mapFocusToken += 1 } else { pendingLocate = true }
        loc.request()
    }

    // MARK: - Search (bottom input above the keyboard, results above —
    // the Weather-app pattern)

    private func openSearch() {
        query = ""       // a new search never inherits the last query
        results = []
        completedSearch = nil
        searching = true
    }

    /// Everything the ranking reads, as one `.task(id:)` key.
    private struct SearchInput: Equatable {
        var query: String
        var series: StationSeries?
        var lat: Double
        var lon: Double
    }

    private var searchInput: SearchInput {
        SearchInput(query: query, series: seriesFilter, lat: anchor.lat, lon: anchor.lon)
    }

    /// Ranking the catalog costs about a frame on a slow machine (40 ms on a
    /// hosted CI runner), so done in the body on every keystroke it stalls the
    /// main thread mid-burst and the next keystroke is dropped (#474). Coalesce
    /// the burst and rank off the main actor; an empty query ranks at once so
    /// opening search shows the nearest stations without a pause.
    private func rankResults(_ input: SearchInput) async {
        if !input.query.isEmpty {
            guard (try? await Task.sleep(for: .milliseconds(120))) != nil else { return }
        }
        let ranked = await Task.detached(priority: .userInitiated) {
            StationItem.search(input.query, near: (input.lat, input.lon), series: input.series)
        }.value
        // A later keystroke cancels this task but cannot stop the ranking
        // already running. A one-letter query matches thousands of stations
        // and sorts slower than the full word, so it returns second and would
        // overwrite the answer (CI showed "d" results under "deception").
        guard !Task.isCancelled else { return }
        results = ranked
        completedSearch = input
    }

    private var searchOverlay: some View {
        // Results scroll UNDER the chips and the input, dissolving toward
        // the bottom edge (the Weather-app search treatment): the scroll
        // surface fills the overlay and the controls float over its faded
        // tail, rather than owning their own slice of the screen.
        ZStack(alignment: .bottom) {
            CanvasBackground()
            ScrollView {
                    VStack(spacing: 12) {
                        if results.isEmpty, completedSearch == searchInput {
                            Text("No matches", comment: "Empty station-search result; the search and series filters remain available.")
                                .foregroundStyle(SN.foam.opacity(0.62))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 6)
                                .accessibilityIdentifier("search-no-matches")
                        }
                        // Nationally a two-letter query matches a thousand
                        // stations. Showing the nearest 60 is the useful
                        // answer; saying so is the honest one — and it says so
                        // ABOVE the results, where it is read, not 60 cards
                        // down where nobody scrolls.
                        if results.count == StationItem.searchLimit {
                            MonoLabel(text: String(localized: "Nearest \(StationItem.searchLimit) — keep typing to narrow", comment: "Station search limit notice. The integer is the maximum result count."),
                                      color: SN.foam.opacity(0.5), tracking: 1.2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 6)
                                .padding(.bottom, 2)
                                .accessibilityIdentifier("search-truncated")
                        }
                        // The overlay covers the whole screen, sidebar and
                        // detail pane alike, so on iPad one column stretched
                        // a card built for 320–400pt across 1,300pt. Adaptive
                        // columns cap a card below twice the minimum: one
                        // column on iPhone, two in iPad portrait, three in
                        // landscape, with no size-class branch.
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 12)],
                                  spacing: 12) {
                            ForEach(results) { item in
                                resultCard(item)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    // Room to scroll the last card clear of the floating
                    // controls and the fade under them.
                    .padding(.bottom, 190)
            }
            // The dissolve runs from just above the floating controls to the
            // overlay's very bottom edge. A mask changes rendering only —
            // rows inside the fade still scroll and hit-test.
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 170)
                }
            }
            VStack(spacing: 0) {
                // The same chips as the Near Me header — one filter, both
                // surfaces — sitting above the input, thumb-reachable.
                SeriesFilterChips()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                searchBar
            }
            // The controls float over tappable results, and glass (unlike
            // the flat background it replaced) is not a hit-test barrier — an
            // unguarded tap on the input's padding would open the faded card
            // BEHIND the field. The whole control region claims its taps and
            // spends them on focus; the chips and the X, being buttons, still
            // win their own.
            .contentShape(Rectangle())
            .onTapGesture { searchFocused = true }
        }
        .onAppear { searchFocused = true }  // keyboard up immediately
        .task(id: searchInput) { await rankResults(searchInput) }
    }

    /// The station's ordinary card, by kind — what a search result and the
    /// map's pin-tap preview both render. `eager` resolves the curve in init
    /// (first frame complete, for the preview's slide-up); the derived-gate
    /// card has no eager path and keeps its fade-in.
    @ViewBuilder private func cardFace(_ item: StationItem, eager: Bool = false) -> some View {
        StationItemCard(item: item, imperial: imperial, eager: eager)
    }

    /// A search result: the ordinary card, tapping opens the detail and
    /// closes search (the overlay sits outside the nav stacks, so results
    /// drive `open` directly rather than riding hidden links).
    private func resultCard(_ item: StationItem) -> some View {
        cardFace(item)
            .contentShape(Rectangle())
            .onTapGesture {
                searching = false
                open(item)
            }
    }

    /// The bottom bar: input pill + the X glass circle beside it —
    /// one tap exits search and drops the keyboard.
    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(SN.foam.opacity(0.7))
                TextField("Harbor, bay, or channel", text: $query)
                    .font(.body)
                    .foregroundStyle(SN.paper)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(SN.foam.opacity(0.5))
                    }
                    .accessibilityLabel("Clear search text")
                }
            }
            .padding(.horizontal, 16)
            // Content sizes the pill, `minHeight`
            // keeps the 48pt look at default sizes. A fixed `.frame(height: 48)`
            // left the field's text hanging out of its own capsule at
            // accessibility sizes. `TextField` fails the way an `Image` does,
            // NOT the way a `Text` does: it reports its intrinsic line height
            // (65pt at AX5) and draws past a smaller frame, where a `Text`
            // would have quietly truncated instead. Visible either way here,
            // since the capsule is a background, not a clip.
            .padding(.vertical, 13)
            .frame(minHeight: 48)
            .glassEffect(.regular.interactive(), in: Capsule())

            Button {
                searching = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(SN.foam)
                    .frame(width: 48, height: 48)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// The My Location hero: MY LOCATION eyebrow with the location arrow and,
/// opposite it, the fix coordinates in mono (3 decimal places), over the
/// nearest stations' ordinary cards (distance rendered in each card's own
/// identity column — same as every other card). Usually two cards — the
/// nearest tide and the nearest current station (StationItem.heroItems) —
/// one where the other series has no nearby coverage.
///
/// The coordinates share the eyebrow's row (#42): on their own line under the
/// card they buy a full row of tile height for one short mono string, and
/// leave the eyebrow row half-empty above it — the card ends up sandwiched in
/// padding that encodes nothing.
struct MyLocationTile<Card: View>: View {
    let items: [StationItem]
    let fix: (lat: Double, lon: Double)
    let imperial: Bool
    var approximate = false
    @ViewBuilder let card: (StationItem) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "location.north.fill")
                    .font(.caption2)
                    .rotationEffect(.degrees(45))
                MonoLabel(text: String(localized: "My Location", comment: "Current-location section heading."),
                          color: SN.foam.opacity(0.9), isHeader: true)
                Spacer(minLength: 8)
                Text(approximate
                     ? String(localized: "Approximate location", comment: "My Location status when iOS supplies an approximate rather than precise location; replaces precise-looking coordinates.")
                     : formatCoord(lat: fix.lat, lon: fix.lon))
                    .font(.caption2.monospaced())
                    .foregroundStyle(SN.foam.opacity(0.55))
                    // Deliberately neither shrunk to fit nor line-limited: the
                    // A truncated position is worse than a wrapped one,
                    // and no app text shrinks to fit (TypeScaleTests).
                    // At the largest accessibility sizes this wraps and the
                    // row grows.
            }
            .foregroundStyle(SN.foam.opacity(0.9))
            // sectionLabel's three paddings (private to this file) — a header
            // over a plain card, not a box (#253).
            .padding(.horizontal, 26)
            .padding(.top, 14)
            .padding(.bottom, 4)
            VStack(spacing: 12) {
                ForEach(items) { item in
                    card(item)
                        .padding(.horizontal, 16)
                }
            }
        }
    }
}

struct MyLocationLoadingTile: View {
    let locating: Bool
    let fallback: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "location.north.fill")
                    .font(.caption2)
                    .rotationEffect(.degrees(45))
                MonoLabel(text: String(localized: "My Location", comment: "Current-location section heading."),
                          color: SN.foam.opacity(0.9), isHeader: true)
            }
            // sectionLabel's three paddings (private to this file) — a header
            // over a plain card, not a box (#253).
            .padding(.horizontal, 26)
            .padding(.top, 14)
            .padding(.bottom, 4)

            HStack(spacing: 12) {
                if locating { ProgressView().tint(SN.leaf) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(locating
                         ? String(localized: "Finding your location…")
                         : String(localized: "Location unavailable", comment: "Location-denied card title."))
                        .font(.callout)
                    Text(fallback).font(.footnote)
                }
                .foregroundStyle(SN.foam.opacity(0.7))
                Spacer()
            }
            .frame(minHeight: 96)
            .padding(.horizontal, 20)
            .background(SN.cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 16)
        }
    }
}

/// What the removed-station card says, and where its "Choose another station"
/// list ranks from. Only a CHS tombstone says the station was withdrawn: that
/// is what CHS did. Any other station left because Slackwater stopped carrying
/// it, which says nothing about its publisher.
struct RemovedStationCopy {
    let title: String
    let headline: String
    let expectation: String
    private let position: (lat: Double, lon: Double)?

    init(id: String, tombstone: StationTombstone?, isFavorite: Bool) {
        title = tombstone?.name ?? String(localized: "Station removed", comment: "Removed-station card title.")
        position = tombstone.map { (lat: $0.latitude, lon: $0.longitude) }
        if let tombstone, tombstone.isChsWithdrawal {
            headline = String(localized: "\(tombstone.region) — no longer published.", comment: "Removed-station explanation. The value is the station region.")
            expectation = isFavorite
                ? String(localized: "It has been withdrawn from the hydrographic service, so it has no readings to show. Swipe to remove it.", comment: "Removed favorite-station explanation.")
                : String(localized: "It has been withdrawn from the hydrographic service, so it has no readings to show.", comment: "Removed-station explanation.")
        } else {
            headline = tombstone.map {
                String(localized: "\($0.region) — no longer in Slackwater.", comment: "Removed-station explanation for a station Slackwater stopped carrying, not one its publisher withdrew. The value is the station region.")
            } ?? String(localized: "This station is no longer in Slackwater.", comment: "Removed-station explanation for a station Slackwater stopped carrying, not one its publisher withdrew.")
            expectation = isFavorite
                ? String(localized: "Slackwater no longer carries this station, so it has no readings to show. Swipe to remove it.", comment: "Removed favorite-station explanation for a station Slackwater stopped carrying, not one its publisher withdrew.")
                : String(localized: "Slackwater no longer carries this station, so it has no readings to show.", comment: "Removed-station explanation for a station Slackwater stopped carrying, not one its publisher withdrew.")
        }
    }

    /// Where the removed station was, else `fallback`.
    func origin(fallback: (lat: Double, lon: Double)) -> (lat: Double, lon: Double) {
        position ?? fallback
    }
}

/// A first fix can promote a nearby row without changing the combined IDs.
/// The offer follows the physical station even when the list shows a namesake.
struct DownloadListContext: Equatable {
    let ids: [String]
    let heroID: String?
    let nearestID: String?

    init(groups: ListGroups, ranked: [StationItem], hasFix: Bool) {
        ids = groups.heroIds + groups.nearMe
        heroID = groups.heroIds.first
        nearestID = hasFix ? ranked.first?.id : nil
    }
}
