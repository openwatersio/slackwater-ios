// Slackwater — GPL v3. M53: what going from 195 bundled stations to 3,125
// has to keep true. Three kinds of check live here:
//
//   1. The BUNDLE census — the generators are build-time scripts, so this is
//      the only thing standing between a botched regeneration and a shipped
//      binary with half a country missing.
//   2. The SCALE work, MEASURED rather than asserted — search and the distance
//      ranking each run the old shape beside the new one in the same test, so
//      the numbers in the commit message are numbers, not vibes.
//   3. The CANADA rule — Low Data Mode stays bounded and normal mode takes
//      every station in the active radius.
import MapLibre
import SwiftUI
import XCTest
@testable import Slackwater
import SlackwaterKit

@MainActor final class NationalScaleTests: XCTestCase {

    // MARK: - The bundle

    /// Counts by source. Floors, not equality: upstream adding stations should
    /// not break the build — losing them should.
    func testBundleCoversTheUsAndCanada() {
        func count(_ match: (StationItem) -> Bool) -> Int { StationItem.all.filter(match).count }
        let tides = count { if case .tide = $0 { true } else { false } }
        let currents = count { if case .current = $0 { true } else { false } }
        let chs = count { if case .chs = $0 { true } else { false } }
        XCTAssertGreaterThanOrEqual(tides, 1_100, "NOAA tide stations")
        XCTAssertGreaterThanOrEqual(currents, 800, "NOAA current stations")
        XCTAssertGreaterThanOrEqual(chs, 1_000, "CHS tide station identities")
        XCTAssertEqual(ChsCurrentGateInfo.all.count, 23,
                       "all curated gates ship at their measured tier")
        XCTAssertEqual(Set(StationItem.all.map(\.id)).count, StationItem.all.count,
                       "two stations sharing an id is a duplicate row, pin and model file")
        let hidden = CurrentStationRecord.all.filter { $0.referenceOnly == true }.count
        XCTAssertEqual(hidden, 16, "reference-only bins")
        XCTAssertEqual(currents, CurrentStationRecord.all.count - hidden, "every non-hidden record is listed once")
    }

    /// Both coasts, both countries, and a real curve at the far end of one —
    /// the bundle is not quietly a Pacific bundle with extras.
    func testFarStationsAreSearchableAndPredictable() throws {
        for query in ["boston", "san francisco", "key west", "halifax", "honolulu"] {
            XCTAssertFalse(StationItem.search(query, near: firstRunFix).isEmpty, "\"\(query)\" found nothing")
        }
        let boston = try XCTUnwrap(TideStationRecord.all.first { $0.name == "Boston" })
        let now = Date(timeIntervalSince1970: 1_785_000_000)
        let extremes = boston.engineStation.extremes(from: now, to: now.addingTimeInterval(30 * 3600))
        XCTAssertGreaterThanOrEqual(extremes.count, 3, "a day of Boston tide has 3-4 turns")
        let range = extremes.map(\.height).max()! - extremes.map(\.height).min()!
        XCTAssertGreaterThan(range, 1.5, "Boston's range is metres, not centimetres")
        XCTAssertLessThan(range, 6.0)
        XCTAssertEqual(boston.tz.identifier, "America/New_York",
                       "a national bundle needs a per-station zone, not the Pacific one")
    }

    /// Identity, not readings. The whole CHS licensing posture is one file's
    /// contents, so assert on the file.
    func testNoChsPredictionsAreBundled() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "chs-stations", withExtension: "json"))
        let json = String(decoding: try Data(contentsOf: url), as: UTF8.self).lowercased()
        for forbidden in ["constituent", "amplitude", "iwls", "datum"] {
            XCTAssertFalse(json.contains(forbidden),
                           "chs-stations.json carries \"\(forbidden)\" — identity only ships")
        }
    }

    /// Every region line renders — and none of them is the resolver's Salish
    /// gazetteer guessing about a station 4,000 km from the Salish Sea.
    func testEveryStationHasARegionAndNoneIsAGazetteerGuess() {
        for item in StationItem.all {
            XCTAssertFalse(item.region.isEmpty, "\(item.name) has no region line")
        }
        XCTAssertEqual(StationItem.all.first { $0.name == "Boston" }?.region, "MA")
        XCTAssertFalse(StationItem.all.contains { $0.region.hasSuffix(" of") },
                       "a dangling preposition survived the generators")
        XCTAssertFalse(StationItem.all.contains { $0.name == "Boston" && $0.region.contains("WA") },
                       "the 19-town Salish gazetteer leaked into a national context line")
    }

    // MARK: - Scale, measured

    /// Search at national scale. The M52 implementation runs beside the new one
    /// so the claim is measured: the win is not the matching (a scan of 3,125
    /// stations is milliseconds either way) — it is that the screen stops
    /// handing SwiftUI a thousand rows to diff on every keystroke.
    func testSearchIsBoundedAndLandsInsideAFrame() {
        let queries = ["p", "po", "por", "port", "port t", "boston", "b", "san", "halifax", "z"]
        /// The M52 implementation, verbatim: every match, sorted by name, with
        /// no cap. Anything less faithful would be measuring the sort.
        func naive(_ query: String) -> [StationItem] {
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            if q.isEmpty { return StationItem.all }
            var ranked: [(item: StationItem, rank: Int)] = []
            for s in StationItem.all {
                if let rank = s.searchRank(q) { ranked.append((s, rank)) }
            }
            ranked.sort { $0.rank == $1.rank ? $0.item.name < $1.item.name : $0.rank < $1.rank }
            return ranked.map(\.item)
        }
        var worstBefore = 0
        for q in queries {
            let shown = StationItem.search(q, near: firstRunFix)
            let every = naive(q)
            worstBefore = max(worstBefore, every.count)
            XCTAssertEqual(shown.count, min(every.count, StationItem.searchLimit),
                           "\"\(q)\" shows the wrong number of results")
            XCTAssertTrue(Set(shown.map(\.id)).isSubset(of: Set(every.map(\.id))),
                          "\"\(q)\" surfaced something the old matcher would not have")
        }
        // Nearest first, not alphabetical: the ordering change scale forced.
        let near = (lat: 42.35, lon: -71.05)  // Boston
        let ports = StationItem.search("port", near: near)
        XCTAssertLessThan(ports[0].km(fromLat: near.lat, lon: near.lon), 500,
                          "\"port\" in Boston must not answer with Alaska")
        let before = elapsed { for q in queries { _ = naive(q) } }
        let after = elapsed { for q in queries { _ = StationItem.search(q, near: firstRunFix) } }
        print(String(format: "M53 search · %d stations · %d queries: %.1f ms -> %.1f ms; " +
                     "worst result list %d rows -> %d",
                     StationItem.all.count, queries.count, before * 1000, after * 1000,
                     worstBefore, StationItem.searchLimit))
        XCTAssertGreaterThan(worstBefore, 500, "pick a query that used to flood the screen")
        XCTAssertLessThan(after / Double(queries.count), 0.016 * perfScale,
                          "a keystroke must land inside one 60 fps frame")
    }

    /// The Tides/Currents narrowing: a series-filtered search returns only
    /// that series and still fills its rows (the filter runs inside the scan,
    /// not over the truncated results), and the nearest-of-series helper —
    /// what the nearby links and the widget cache lean on — answers in kind.
    func testSeriesFilterNarrowsSearchAndNearest() throws {
        let currents = StationItem.search("", near: firstRunFix, series: .current)
        XCTAssertEqual(currents.count, StationItem.searchLimit)
        XCTAssertTrue(currents.allSatisfy { $0.series == .current })
        let tides = StationItem.search("port", near: firstRunFix, series: .tide)
        XCTAssertFalse(tides.isEmpty)
        XCTAssertTrue(tides.allSatisfy { $0.series == .tide })

        let nearest = try XCTUnwrap(
            StationItem.nearest(.current, toLat: firstRunFix.lat, lon: firstRunFix.lon))
        XCTAssertEqual(nearest.item.series, .current)
        // The first-run fix is Chesapeake Bay — current-station country.
        XCTAssertLessThan(nearest.km, nearbyStationRadiusKm)
    }

    /// A detail's Nearby rows: nearest first, never the station itself, and
    /// only the picked series when there is one.
    func testNearbyRanksNeighboursAndHonoursTheSeries() throws {
        let here = try XCTUnwrap(
            StationItem.nearest(.tide, toLat: firstRunFix.lat, lon: firstRunFix.lon)).item
        let any = StationItem.nearby(here, series: nil)
        XCTAssertEqual(any.count, 6)
        XCTAssertFalse(any.contains(here))
        let km = any.map { $0.km(fromLat: here.latitude, lon: here.longitude) }
        XCTAssertEqual(km, km.sorted())

        let currents = StationItem.nearby(here, series: .current)
        XCTAssertEqual(currents.count, 6)
        XCTAssertTrue(currents.allSatisfy { $0.series == .current })
    }

    func testTheNearbyMapMountsInViewOrForVoiceOverOnAShownPage() {
        for (visible, voiceOver, mounts) in [(false, false, false), (true, false, true), (false, true, true), (true, true, true)] {
            XCTAssertEqual(NearbySection.mountsMap(pageShown: true, mapVisible: visible, voiceOver: voiceOver), mounts,
                           "in view \(visible), VoiceOver \(voiceOver)")
            XCTAssertFalse(NearbySection.mountsMap(pageShown: false, mapVisible: visible, voiceOver: voiceOver),
                           "covered by another page: in view \(visible), VoiceOver \(voiceOver)")
        }
    }

    /// A map drawing out of sight freezes the page (#987).
    @MainActor func testTheNearbyMapIsMountedOnlyWhileInView() async throws {
        let saved = UserDefaults.standard.object(forKey: seriesFilterKey)
        defer { UserDefaults.standard.set(saved, forKey: seriesFilterKey) }
        UserDefaults.standard.removeObject(forKey: seriesFilterKey)
        let (window, page) = try await nearbyPage(above: 3_000, height: 800)
        defer { window.isHidden = true }
        func assertNoMap(_ message: String) async throws {
            // Long enough for a mount or a rebuild to show.
            for _ in 0..<20 {
                XCTAssertNil(find(MLNMapView.self, in: page), message)
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        func scroll(toMap: Bool) {
            page.setContentOffset(CGPoint(x: 0, y: toMap ? page.contentSize.height - page.bounds.height : 0), animated: false)
        }
        try await assertNoMap("the map mounted below the screen")
        scroll(toMap: true)
        let mounted = await eventually { self.find(MLNMapView.self, in: page) != nil }
        XCTAssertTrue(mounted, "the map never mounted in view")

        scroll(toMap: false)
        let gone = await eventually { self.find(MLNMapView.self, in: page) == nil }
        XCTAssertTrue(gone, "the map stayed mounted out of view")
        UserDefaults.standard.set(StationSeries.current.rawValue, forKey: seriesFilterKey)
        try await assertNoMap("a filter change rebuilt the map out of view")
        scroll(toMap: true)
        let back = await eventually { self.find(MLNMapView.self, in: page) != nil }
        XCTAssertTrue(back, "the map did not come back into view")
    }

    @MainActor func testANearbyMapAlreadyInViewMountsWithoutAScroll() async throws {
        let (window, page) = try await nearbyPage(above: 0, height: 2_500)
        defer { window.isHidden = true }
        let mounted = await eventually { self.find(MLNMapView.self, in: page) != nil }
        XCTAssertTrue(mounted, "the map waited for a scroll")
    }

    @MainActor private func nearbyPage(above: CGFloat, height: CGFloat) async throws -> (UIWindow, UIScrollView) {
        let here = try XCTUnwrap(StationItem.byId[TideStationRecord.fridayHarborID])
        let host = UIHostingController(rootView: ScrollView {
            Color.clear.frame(height: above)
            NearbySection(item: here)
        })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        let laidOut = await eventually {
            (self.find(UIScrollView.self, in: host.view)?.contentSize.height ?? 0) > above + 500
        }
        XCTAssertTrue(laidOut, "the page never laid out its rows")
        return (window, try XCTUnwrap(find(UIScrollView.self, in: host.view)))
    }

    @MainActor private func find<V: UIView>(_ type: V.Type, in view: UIView) -> V? {
        if let match = view as? V { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }

    @MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(200 * max(1, perfScale)) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    func testBearingIsTheInitialTrueCourse() {
        XCTAssertEqual(bearingDeg(0, 0, 1, 0), 0, accuracy: 1e-9)
        XCTAssertEqual(bearingDeg(0, 0, 0, 1), 90, accuracy: 1e-9)
        XCTAssertEqual(bearingDeg(0, 0, -1, 0), 180, accuracy: 1e-9)
        XCTAssertEqual(compassPoint(bearingDeg(0, 0, 0, -1)), "W")
        // Victoria to Friday Harbor runs east-northeast across Haro Strait.
        XCTAssertEqual(compassPoint(bearingDeg(48.4235, -123.3705, 48.5467, -123.0128)), "ENE")
    }

    /// The My Location cards cover both series where both exist, and never
    /// advertise a series a coast doesn't have: Annapolis gets a tide and a
    /// current card, Portsmouth (nearest current: another continent) gets one.
    func testHeroItemsCoverBothSeriesOnlyWhereBothAreNear() {
        let annapolis = StationItem.heroItems(
            ranked: StationItem.rankedByDistance(StationItem.all,
                                                 lat: firstRunFix.lat, lon: firstRunFix.lon),
            lat: firstRunFix.lat, lon: firstRunFix.lon)
        XCTAssertEqual(annapolis.count, 2)
        XCTAssertEqual(Set(annapolis.map(\.series)), [.tide, .current])

        let portsmouth = StationItem.heroItems(
            ranked: StationItem.rankedByDistance(StationItem.all, lat: 50.80, lon: -1.11),
            lat: 50.80, lon: -1.11)
        XCTAssertEqual(portsmouth.map(\.series), [.tide])
    }

    /// The list ranks the catalog inside `body`, which SwiftUI re-evaluates on
    /// every fit, favourite and unit switch. Memoised, a re-render is free.
    @MainActor
    func testRankedCatalogIsMemoisedPerFix() {
        let fix = firstRunFix
        _ = RankedStations.near(lat: 0, lon: 0)   // evict, so "cold" is cold
        let cold = elapsed { _ = RankedStations.near(lat: fix.lat, lon: fix.lon) }
        let warm = elapsed { for _ in 0..<20 { _ = RankedStations.near(lat: fix.lat, lon: fix.lon) } }
        print(String(format: "M53 ranking · %d stations: one sort %.1f ms, 20 re-renders %.2f ms",
                     StationItem.all.count, cold * 1000, warm * 1000))
        XCTAssertLessThan(warm, cold, "20 memoised re-renders must cost less than one sort")
        // A real move re-sorts; GPS jitter under ~100 m does not.
        XCTAssertEqual(RankedStations.near(lat: fix.lat + 0.00001, lon: fix.lon).ranked.first?.id,
                       RankedStations.near(lat: fix.lat, lon: fix.lon).ranked.first?.id)
    }

    /// The map builds for the CAMERA, not for the planet. A viewport's worth
    /// of pins is what a pan or a zoom pays for, and decimation caps that by
    /// SCREEN AREA — so this budget has to hold at a harbour and over a
    /// continent alike, which is the property that replaced the old
    /// world-build budget (1.45s for all 6,707 stations, every time the
    /// camera so much as blinked).
    func testPinSourceBuildsForTheCameraNotTheWorld() {
        let harbour = PinBox(south: 32.70, west: -80.05, north: 32.87, east: -79.83)
        let coast = PinBox(south: 25, west: -95, north: 45, east: -66)
        // Micro-tidal gauges, at an instant when Kemi Ajos's next turn is
        // more than 15h out, so its gauge searches past ±15h.
        let bothnia = PinBox(south: 63.5, west: 20.5, north: 66, east: 26)
        let kemiFarTurn = Date(timeIntervalSince1970: 1_783_375_200)
        for (name, box, zoom, now) in [("harbour", harbour, 11.5, appNow()), ("continent", coast, 4.2, appNow()),
                                       ("micro-tidal", bothnia, READING_MIN_ZOOM, kemiFarTurn)] {
            var items: [StationItem] = []
            let visible = elapsed { items = visibleStations(in: box, zoom: zoom) }
            if name == "micro-tidal" {
                XCTAssert(items.contains { $0.id == "ticon/kemi_ajos-100539-fin-fmi" }, "Kemi Ajos is drawn")
            }
            let build = elapsed { _ = pinFeatures(for: items, zoom: zoom, now: now) }
            print(String(format: "map %@ · z%.1f · %d of %d stations: scan %.1f ms, state %.1f ms",
                         name, zoom, items.count, StationItem.all.count,
                         visible * 1000, build * 1000))
            XCTAssertLessThan(visible + build, 0.25 * perfScale,
                              "\(name) rebuild must land well inside a camera move")
        }
    }

    /// `covers` decides whether a camera move can reuse the set already
    /// built, so a false yes is a screen of missing pins. The dateline is
    /// where it gets hard: a box's two endpoints can both sit inside another
    /// while the arc between them runs the long way around and leaves it.
    func testCoverageIsMeasuredAsAnArcNotTwoEndpoints() {
        let lat = (south: 0.0, north: 10.0)
        func box(_ west: Double, _ east: Double) -> PinBox {
            PinBox(south: lat.south, west: west, north: lat.north, east: east)
        }
        // The trap: both 100 and -100 are inside [-170, 170], but the arc
        // between them crosses the antimeridian, which is not.
        XCTAssertFalse(box(-170, 170).covers(box(100, -100)),
                       "a wrapped box is not covered just because its ends are inside")
        // A wrapped box does cover a narrower wrapped box inside it.
        XCTAssertTrue(box(170, -170).covers(box(175, -175)))
        XCTAssertFalse(box(175, -175).covers(box(170, -170)), "and not the other way")
        // The ordinary case still works, in both directions.
        XCTAssertTrue(box(-10, 10).covers(box(-5, 5)))
        XCTAssertFalse(box(-5, 5).covers(box(-10, 10)))
        // A padded box that swallowed the globe covers anything, wrapped or not.
        XCTAssertTrue(box(-180, 180).covers(box(100, -100)))
        // Latitude is still a plain containment test.
        XCTAssertFalse(box(-10, 10).covers(PinBox(south: -5, west: -5, north: 5, east: 5)))
    }

    /// Decimation's whole point: the work is bounded by what a screen can
    /// show. Zooming out must not multiply the pins — a continent gets the
    /// same handful of cells a harbour does, filled with its best-ranked
    /// stations.
    func testDecimationBoundsThePinCountAtEveryZoom() {
        let coast = PinBox(south: 25, west: -95, north: 45, east: -66)
        var counts: [Int] = []
        for zoom in [3.0, 5.0, 7.0] {
            let count = visibleStations(in: coast, zoom: zoom).count
            XCTAssertLessThan(count, 900, "z\(zoom) put \(count) pins on one screen")
            counts.append(count)
        }
        // Wider zooms cover the same water with fewer, larger cells, so they
        // can only ever keep fewer stations.
        XCTAssertEqual(counts, counts.sorted(), "zooming out must not add pins: \(counts)")
        // A harbour at detail zoom keeps nearly everything: the cells are
        // smaller than the gaps between stations.
        let harbour = PinBox(south: 32.70, west: -80.05, north: 32.87, east: -79.83)
        let dense = visibleStations(in: harbour, zoom: 12.5)
        let inBox = StationItem.all.filter { harbour.contains(lat: $0.latitude, lon: $0.longitude) }
        XCTAssertGreaterThan(Double(dense.count), Double(inBox.count) * 0.8,
                             "detail zoom should thin almost nothing")
    }

    func testFrippsInletPinOffersBothStationsAndHighlightsTheChosenOne() throws {
        let ids: Set<String> = ["noaa/8668498", "current:noaa/ACT7171"]
        let box = PinBox(south: 32.3399, west: -80.4651, north: 32.3401, east: -80.4649)
        for zoom in [12.5, 22.0] {
            let pins = visibleStations(in: box, zoom: zoom)
            XCTAssertEqual(pins.count, 1)
            let pin = try XCTUnwrap(pins.first)
            XCTAssertEqual(Set(stationsAtMapPin(pin).map(\.id)), ids)
            for id in ids {
                XCTAssertEqual(visibleStations(in: box, zoom: zoom, pinned: id).map(\.id), [id])
            }
        }
    }

    func testCatalogRoundingDoesNotHideStationsAtTheSameSpot() throws {
        let boxes: [(PinBox, Set<String>)] = [
            (PinBox(south: 40.3649, west: -73.9751, north: 40.3651, east: -73.9749),
             ["noaa/8531804", "current:noaa/ACT3886"]),
            (PinBox(south: 57.4499, west: -135.0334, north: 57.4501, east: -135.0332),
             ["noaa/TWC1785", "current:noaa/PCT4316"]),
        ]
        for (box, ids) in boxes {
            let pins = visibleStations(in: box, zoom: 22)
            XCTAssertEqual(pins.count, 1)
            let pin = try XCTUnwrap(pins.first)
            XCTAssertEqual(Set(stationsAtMapPin(pin).map(\.id)), ids)
            for id in ids {
                XCTAssertEqual(visibleStations(in: box, zoom: 22, pinned: id).map(\.id), [id])
            }
        }
    }

    /// A CHS station takes its state from what the offline sync has already
    /// stored, and only for pins the camera is actually looking at.
    func testChsStatesResolveOnlyForTheVisibleSet() throws {
        let chsPort = try XCTUnwrap(StationItem.all.first { $0.pinKind == "chs" })
        func stateFor(_ geojson: [String: Any], id: String) -> String? {
            let features = geojson["features"] as? [[String: Any]] ?? []
            let props = features.first { ($0["properties"] as? [String: Any])?["id"] as? String == id }
            return (props?["properties"] as? [String: Any])?["state"] as? String
        }
        // Nothing synced: the pin draws neutral rather than guessing.
        let cold = pinFeatures(for: [chsPort], zoom: 11.5)
        XCTAssertEqual(stateFor(cold, id: chsPort.id), "unknown")
        // A resolved state reaches the feature it belongs to.
        let synced = pinFeatures(for: [chsPort], zoom: 11.5,
                                 chsStates: [chsPort.id: PinState(state: "flood")])
        XCTAssertEqual(stateFor(synced, id: chsPort.id), "flood")
    }

    /// Task 5 fix round 1 shrank the pin's direction search to a 1h window
    /// and drew neutral whenever nothing turned up inside it — correct, but
    /// only 838/5,700 (station, moment) checks actually resolved a tone
    /// (~15% coverage): "declining to answer" isn't the same as "cheap and
    /// correct". Round 2 is the hybrid in `tidePinRisingHybrid`: a cheap
    /// two-sample check, its noise threshold weighted by each constituent's
    /// astronomical speed (not just amplitude — a diurnal station's peak
    /// slope is roughly half a semidiurnal one's at equal amplitude, so an
    /// amplitude-only proxy over-flagged diurnal stations as "near a turn"),
    /// that resolves almost every station directly and falls back to the
    /// exact search only for the ones actually near a turn. This asserts
    /// BOTH numbers the round-1 test was missing — coverage (should read
    /// ~100%, not a fraction) and correctness (mismatches against the 30h
    /// baseline, which must be zero) — at four times spread across a day,
    /// across the whole bundled tide set. Threshold sweep this shipped with
    /// (speed-weighted relative delta): 0.0003 → 2 wrong-signed trusted
    /// samples out of 5,700; 0.00033 → 0; shipped at 0.0004 for margin above
    /// that empirical floor (then 7.4% fell back to the exact search, versus
    /// 15% for the amplitude-only version of this same idea). The 1 cm floor
    /// added with the engine's pair filter (`PIN_TIDE_TURN_FLOOR_M`) sends more
    /// small-range stations to the exact search; coverage still clears 99%.
    ///
    /// Issue #15: one reference date leaves the ~27-day lunar declination
    /// cycle unsampled, and four probes 6h apart all share one alignment on
    /// the sampler's 30-min epoch grid. So: five day-starts spanning a lunar
    /// month, each day's four times shifted by a different odd-minute offset
    /// so no two dates land on the same grid phase.
    ///
    /// What the wider sweep taught (and the single date could not): the
    /// cheap pair snaps to the absolute 30-min grid and *straddles* `now`
    /// (the GOTCHA on `tidePinRisingHybrid`), so its answer is the window's
    /// net motion. When a turn falls inside that window the hybrid can
    /// honestly disagree with the exact-at-`now` baseline — a timing lag
    /// bounded by the window, self-correcting on the next style build, with
    /// the detail view authoritative. The original probes all sat 20 min
    /// into their window, the one grid phase where that band is narrowest
    /// (~0.5% of samples land in it at other phases). So the assertion that
    /// closes #15 is split to match the design: mismatches AWAY from a turn
    /// — the threshold trusting sampling noise, the failure the sweep was
    /// hunting — must be zero; near-turn straddle lag gets a rate bound.
    func testHybridDirectionHasFullCoverageAndMatchesBaseline() {
        let base = Date(timeIntervalSince1970: 1_785_000_000)
        var checkTimes: [Date] = []
        for (day, shiftMinutes) in [(0, 0.0), (7, 11.0), (13, 23.0), (20, 37.0), (27, 49.0)] {
            let dayStart = base.addingTimeInterval(Double(day) * 86_400)
            for hour in [0.0, 6.0, 12.0, 18.0] {
                checkTimes.append(dayStart.addingTimeInterval(hour * 3600 + shiftMinutes * 60))
            }
        }
        var resolved = 0
        var nearTurnLags = 0
        var mismatches: [String] = []
        for record in TideStationRecord.all {
            let station = record.engineStation
            for now in checkTimes {
                let baseline = record.cardState(at: now, station: station).rising
                guard let hybrid = tidePinRisingHybrid(record, at: now, station: station) else { continue }
                resolved += 1
                guard hybrid != baseline else { continue }
                let turnNearby = !station.extremes(
                    from: now.addingTimeInterval(-PIN_TIDE_DIFF_DT),
                    to: now.addingTimeInterval(PIN_TIDE_DIFF_DT)).isEmpty
                if turnNearby {
                    nearTurnLags += 1
                } else {
                    mismatches.append("\(record.id) at \(now): hybrid=\(hybrid) baseline=\(baseline)")
                }
            }
        }
        let checked = TideStationRecord.all.count * checkTimes.count
        let coveragePct = Double(resolved) / Double(checked) * 100
        print(String(format: "Hybrid direction: %d/%d resolved a tone (%.1f%% coverage), "
                     + "%d lagged within one window of a turn, %d disagreed away from one",
                     resolved, checked, coveragePct, nearTurnLags, mismatches.count))
        XCTAssertGreaterThan(coveragePct, 99.0, "the hybrid must not quietly fall back to mostly-neutral again")
        XCTAssertTrue(mismatches.isEmpty,
                      "hybrid trusted a wrong-signed sample with no turn within its window: \(mismatches.prefix(10))")
        XCTAssertLessThan(Double(nearTurnLags) / Double(resolved), 0.01,
                          "near-turn straddle lag should stay a rare, bounded timing artifact")
    }

    /// The runtime pin layers (offline-chart-packs spec §1/§5: the basemap is
    /// a style URL the app does not own; pins go in through the runtime API).
    /// The tap handler hit-tests these exact identifiers.
    func testRuntimePinLayersCarryTheTapContract() throws {
        let layers = stationPinLayers(source: stationShapeSource())
        let byId = Dictionary(uniqueKeysWithValues: layers.map { ($0.identifier, $0) })
        for id in ["station-pins-dot-plate", "station-pins-dot",
                   "station-pins-current-plate", "station-pins-current",
                   "station-pins-tide-plate", "station-pins-tide", "station-labels"] {
            XCTAssertNotNil(byId[id], "\(id) missing from the runtime pin layers")
        }
        // One band at every zoom: density is settled in the data now
        // (`visibleStations`), so no pin layer may gate itself by zoom — a
        // floor here would leave the wide zooms pinless.
        for id in ["station-pins-dot", "station-pins-current", "station-pins-tide"] {
            // Unset reads back as -infinity, not 0; either is "no floor".
            XCTAssertLessThanOrEqual(byId[id]?.minimumZoomLevel ?? .nan, 0,
                                     "\(id) must draw at every zoom")
        }
        // The labels ride the basemap's own fontstack, so offline packs cache
        // its glyph ranges as part of the style's needs. A stack of our own
        // here would be blank offline.
        // The getter normalizes the constant to an aggregate expression, so
        // assert on the stack's presence rather than expression equality.
        let labels = try XCTUnwrap(byId["station-labels"] as? MLNSymbolStyleLayer)
        XCTAssertTrue(String(describing: labels.textFontNames).contains("Noto Sans Regular"),
                      "station labels must use the basemap style's own fontstack")
    }

    // MARK: - Canada on demand

    /// Low Data Mode keeps the first-run budget bounded while preserving the
    /// normal 150 km download radius.
    @MainActor
    func testAutoFitSetIsBoundedAndAffordableFromAnyFix() {
        let service = ChsFitService.shared
        XCTAssertLessThan(service.queue.total, 60,
                          "the queue is the download set, not the 1,097-station catalog")
        XCTAssertGreaterThan(service.notQueued, 1_000, "the rest of Canada is on demand, not gone")
        for (place, fix, ports, gates) in [("Victoria", (lat: 48.4235, lon: -123.3705), 6, 2),
                                           ("Halifax", (lat: 44.65, lon: -63.57), 6, 0),
                                           ("Boston", (lat: 42.3601, lon: -71.0589), 0, 0),
                                           ("Detroit", (lat: 42.3314, lon: -83.0458), 0, 0)] {
            let set = ChsFitService.autoFitSet(lat: fix.lat, lon: fix.lon, constrained: true)
            let seconds = set.reduce(0) { $0 + $1.estimatedSeconds() }
            let far = set.map { distanceKm($0.latitude, $0.longitude, fix.lat, fix.lon) }.max() ?? 0
            print(String(format: "M53 auto-fit from %@: %d ports + %d gates, ~%.1f min, within %.0f km",
                         place, set.filter { !$0.isCurrent }.count, set.filter(\.isCurrent).count,
                         seconds / 60, far))
            XCTAssertEqual(set.filter { !$0.isCurrent }.count, ports,
                           "\(place) auto-fits only the ports within reach of the fix")
            XCTAssertEqual(set.filter(\.isCurrent).count, gates,
                           "\(place) auto-fits only the passes within reach of the fix")
            XCTAssertLessThan(seconds, 10 * 60, "\(place)'s first run must not be an afternoon")
            XCTAssertLessThanOrEqual(far, ChsFitService.autoFitRadiusKm,
                                     "\(place) downloads nothing beyond the radius")
        }
    }

    /// #205: the radius guards ports as well as gates. Boston and Detroit are
    /// the cases the Victoria/Halifax pair above cannot see, because both of
    /// those fixes sit on top of Canadian water — an unguarded port budget
    /// looks identical to a guarded one from inside the country.
    ///
    /// Boston is the reported fix. Its nearest CHS ports are Montréal Jetée #1
    /// at 402 km — a river gauge 400 km inland — and Seal Cove NB across the
    /// Gulf of Maine, while the nearest station in its ranked list is NOAA
    /// Boston at 1 km. Downloading Canada there is pure waste, and the ranking
    /// proves it can never be seen: the first CHS entry is ~385th.
    @MainActor
    func testFarFromCanadaDownloadsNothing() {
        for (place, fix) in [("Boston", (lat: 42.3601, lon: -71.0589)),
                             ("Detroit", (lat: 42.3314, lon: -83.0458)),
                             ("Denver", (lat: 39.7392, lon: -104.9903)),
                             ("Austin", (lat: 30.2672, lon: -97.7431))] {
            XCTAssertTrue(ChsFitService.autoFitSet(lat: fix.lat, lon: fix.lon).isEmpty,
                          "\(place) is far from every CHS station and must fit none of them")
            XCTAssertTrue(ChsFitService.autoPrefetchGates(lat: fix.lat, lon: fix.lon).isEmpty,
                          "\(place) must fetch no online gate windows either")
            let (ranked, _) = RankedStations.near(lat: fix.lat, lon: fix.lon)
            let firstChs = ranked.prefix(5).contains { item in
                switch item {
                case .chs, .chsCurrent, .chsGate: return true
                case .tide, .current: return false
                }
            }
            XCTAssertFalse(firstChs, "\(place): no CHS row reaches the first screen, so none is left uncovered")
        }
    }

    /// The manager's bulk currents action, and why #8 needs no region picker.
    ///
    /// The radius is right for ports and leaves gates stranded: Quatsino Narrows is far from Victoria, so a Victoria fix leaves it out,
    /// and a passage planned from the dock crosses gates well past 150 km.
    /// Every fittable gate in the country is seven stations and minutes — the
    /// 1,058 ports are hours — so the whole set is the selection, and "the
    /// Gulf Islands" never has to become a place you pick.
    @MainActor
    func testEveryCanadianGateIsOneAffordableDownload() {
        let service = ChsFitService.shared
        let offered = service.gatesToDownload
        XCTAssertTrue(offered.allSatisfy(\.isCurrent),
                      "the bulk action is currents only — ports are the hours-long series")
        let everyGate = offered + service.queue.jobs.filter(\.isCurrent)
        XCTAssertEqual(Set(everyGate.map(\.id)),
                       Set(ChsCurrentGateInfo.all.filter { !$0.isOnline }.map(\.id)),
                       "every fittable gate is either already queued or one tap from it")
        XCTAssertTrue(everyGate.contains { $0.id == StationSuccessors.resolve("chs-quatsino-narrows") },
                      "the distant fitted gate remains available through the bulk download")
        let seconds = everyGate.reduce(0) { $0 + $1.estimatedSeconds() }
        XCTAssertLessThan(seconds, 30 * 60,
                          "all of Canada's gates must stay minutes, not an afternoon")
        print(String(format: "#8 bulk currents: %d gates, ~%.0f min", everyGate.count, seconds / 60))
    }

    /// A US fix near the border is the case the radius must NOT break: a Puget
    /// Sound sailor works Canadian water daily, and Bellingham has 84 CHS ports
    /// and Boundary Pass inside 150 km.
    @MainActor
    func testBorderFixKeepsCanadianCoverage() {
        for (place, fix) in [("Bellingham", (lat: 48.7519, lon: -122.4787)),
                             ("Port Angeles", (lat: 48.1181, lon: -123.4307)),
                             ("Eastport ME", (lat: 44.9062, lon: -66.9899))] {
            let set = ChsFitService.autoFitSet(lat: fix.lat, lon: fix.lon, constrained: true)
            XCTAssertEqual(set.filter { !$0.isCurrent }.count, ChsFitService.autoFitPorts,
                           "\(place) is inside the radius and must still get its ports")
        }
        XCTAssertFalse(ChsFitService.autoFitSet(lat: 48.7519, lon: -122.4787,
                                                constrained: true).filter(\.isCurrent).isEmpty,
                       "Bellingham has Salish passes in reach and must fit them")
    }

    /// #178, second half: what the first screen SHOWS and what a first run
    /// DOWNLOADS have to be the same stations. The hero and the four Near Me
    /// rows are the entire first screen of a Canadian first run, and every CHS
    /// entry in them must be covered — by the fit queue if it can be fitted, by
    /// the online prefetch if it cannot. An uncovered one sits on "Tap to
    /// download" with nothing on its way, which is the reported bug.
    ///
    /// The online half is why this is not just a restatement of `autoFitSet`:
    /// Tillicum Bridge is 3.4 km from downtown Victoria and Second Narrows is
    /// in Vancouver harbour, and `candidates` excludes both at the source.
    @MainActor
    func testFirstScreenIsEntirelyCoveredByWhatTheFirstRunDownloads() {
        // `StationListView.locatedSections`: hero is `ranked.first`, Near Me is
        // the next four when there is a fix.
        let firstScreen = 5
        for (place, fix) in [("Victoria", (lat: 48.4235, lon: -123.3705)),
                             ("Vancouver", (lat: 49.2867, lon: -123.1120)),
                             ("Nanaimo", (lat: 49.1659, lon: -123.9401))] {
            let (ranked, _) = RankedStations.near(lat: fix.lat, lon: fix.lon)
            let covered = Set(ChsFitService.autoFitSet(lat: fix.lat, lon: fix.lon).map(\.id))
                .union(ChsFitService.autoPrefetchGates(lat: fix.lat, lon: fix.lon).map(\.id))
            for item in ranked.prefix(firstScreen) {
                switch item {
                // Bundled: constituents ship in the app, the card renders a
                // number on frame one and never shows a status strip at all.
                case .tide, .current: continue
                // A derived gate rides its reference port's fit, so what has
                // to be covered is that port, not this id.
                case .chsGate(let gate):
                    XCTAssertTrue(covered.contains(gate.reference),
                                  "\(place): \(gate.name) is on the first screen, its reference port is not downloading")
                case .chs, .chsCurrent:
                    XCTAssertTrue(covered.contains(item.id),
                                  "\(place): \(item.name) is on the first screen and nothing downloads it")
                }
            }
        }
    }

    /// Low Data Mode keeps online prefetch nearest-first, capped, and radius-limited.
    @MainActor
    func testOnlinePrefetchIsBoundedLikeTheFitBudget() {
        let victoriaFix = (lat: 48.4235, lon: -123.3705)
        let victoria = ChsFitService.autoPrefetchGates(lat: victoriaFix.lat, lon: victoriaFix.lon,
                                                       constrained: true)
        XCTAssertFalse(victoria.isEmpty, "Victoria's nearest pass is 3.4 km away and must not be left to a tap")
        XCTAssertEqual(victoria.first?.id, StationSuccessors.resolve("chs-tillicum-bridge"),
                       "nearest first, like every other download decision")
        XCTAssertLessThanOrEqual(victoria.count, ChsFitService.autoFitGates)
        XCTAssertTrue(victoria.allSatisfy(\.isOnline), "a fittable gate belongs in the queue, not here")
        for gate in victoria {
            XCTAssertLessThanOrEqual(distanceKm(gate.latitude, gate.longitude, victoriaFix.lat, victoriaFix.lon),
                                     ChsFitService.autoFitRadiusKm)
        }
        XCTAssertTrue(ChsFitService.autoPrefetchGates(lat: 44.65, lon: -63.57).isEmpty,
                      "Halifax fetches no Salish passes")
    }

    /// A Canadian station outside the auto-fit set stays visible and searchable
    /// without presenting navigation as a download action.
    @MainActor
    func testOnDemandStationIsVisibleWithoutAnActionPrompt() throws {
        let service = ChsFitService.shared
        let far = try XCTUnwrap(ChsStationInfo.all.first {
            !service.isQueued($0.id) && $0.longitude > -66   // Atlantic Canada
        })
        XCTAssertTrue(StationItem.search(far.name.lowercased(), near: firstRunFix).contains { $0.id == far.id },
                      "an undownloaded station still has to be findable")
        let before = listCardStatus(id: far.id)
        if Connectivity.shared.online {
            XCTAssertEqual(before, .notQueued)
            XCTAssertFalse(before.showsIndicator,
                           "ordinary navigation must not read as a download action")
        } else {
            XCTAssertEqual(before, .notDownloaded)
            XCTAssertEqual(before.label, "Not downloaded")
        }
        service.promote(far.id)   // what ChsDetailView does on appear
        XCTAssertTrue(service.isQueued(far.id))
        XCTAssertEqual(service.queue.position(far.id), 1, "what you opened is next up")
        XCTAssertTrue([.queued, .notDownloaded].contains(listCardStatus(id: far.id)),
                      "once queued it reports the automatic download state")
    }
}
