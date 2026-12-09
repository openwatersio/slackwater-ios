// Slackwater — GPL v3. Speed-unit formatting (web units.ts parity) and the
// list dedupe rule (My Location > Favorites > Near Me > Recents), plus the
// FavoritesStore round trip behind the detail star and list swipes.
import XCTest
@testable import Slackwater

@MainActor final class UnitsAndGroupsTests: XCTestCase {
    func testHeightDefaultsFollowRegionRatherThanLanguage() {
        let suite = "HeightUnits.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for (identifier, expected) in [("en_US", "imperial"), ("fr_US", "imperial"),
                                       ("en_FR", "metric"), ("fi_FI", "metric"),
                                       ("en_GB", "metric"), ("en_CA", "metric"),
                                       ("en", "metric")] {
            XCTAssertEqual(heightUnits(defaults: defaults, locale: Locale(identifier: identifier)), expected, identifier)
        }
        XCTAssertNil(defaults.object(forKey: unitsKey), "A regional fallback must not become a saved or cloud preference")
    }

    func testSavedHeightPreferenceWinsOverRegionAndLanguageChanges() {
        let suite = "HeightUnits.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("imperial", forKey: unitsKey)
        XCTAssertEqual(heightUnits(defaults: defaults, locale: Locale(identifier: "en_FR")), "imperial")
        XCTAssertEqual(heightUnits(defaults: defaults, locale: Locale(identifier: "fi_FI")), "imperial")
        defaults.set("metric", forKey: unitsKey)
        XCTAssertEqual(heightUnits(defaults: defaults, locale: Locale(identifier: "en_US")), "metric")
    }

    // MARK: - formatSpeed mirrors web units.ts (kn | kmh | ms, one decimal)

    func testFormatSpeedUnits() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(formatSpeed(6.0, unit: "kn", locale: english), "6.0")
        XCTAssertEqual(formatSpeed(6.0, unit: "kmh", locale: english), "11.1")   // 6 × 1.852
        XCTAssertEqual(formatSpeed(6.0, unit: "ms", locale: english), "3.1")     // 6 × 0.514444
        // Near-zero negatives lose their sign (web unsign), post-conversion.
        XCTAssertEqual(formatSpeed(-0.02, unit: "kn", locale: english), "0.0")
        XCTAssertEqual(formatSpeed(-0.02, unit: "kmh", locale: english), "0.0")
        // An unknown value falls back to knots, like the web's default.
        XCTAssertEqual(formatSpeed(2.5, unit: "furlongs", locale: english), "2.5")
    }

    func testReadoutRoundingMatchesTheExistingHalfAwayFromZeroRule() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(formatSpeed(-0.05, unit: "kn", locale: english), "-0.1")
        XCTAssertEqual(formatNm(10.5 * 1.852, locale: english), "11 nm")
    }

    /// Only a height that prints as zero loses its sign: metres print a finer digit than feet.
    func testAHeightKeepsItsMinusUnlessItPrintsAsZero() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(formatHeight(-0.04, imperial: false, locale: english), "-0.04")
        XCTAssertEqual(formatHeight(-0.004, imperial: false, locale: english), "0.00")
        XCTAssertEqual(formatHeight(-0.04 / 3.28084, imperial: true, locale: english), "0.0")
        XCTAssertEqual(formatHeight(-0.06 / 3.28084, imperial: true, locale: english), "-0.1")
        XCTAssertEqual(formatSpeed(-0.04, unit: "kn", locale: english), "0.0")
        XCTAssertEqual(formatSpeed(-0.06, unit: "kn", locale: english), "-0.1")
    }

    func testSpeedUnitLabels() {
        XCTAssertEqual(speedUnitLabel("kn"), "kn")
        XCTAssertEqual(speedUnitLabel("kmh"), "km/h")
        XCTAssertEqual(speedUnitLabel("ms"), "m/s")
    }

    func testReadoutNumbersUseLocaleDecimalSeparator() {
        let french = Locale(identifier: "fr_FR")
        XCTAssertEqual(formatHeight(1.5, imperial: false, locale: french), "1,50")
        XCTAssertEqual(formatSpeed(6, unit: "kmh", locale: french), "11,1")
        XCTAssertEqual(formatNm(2.2224, locale: french), "1,2 nm")
    }

    /// The switch changes what a current card renders: same knots in, a
    /// different readout string per setting.
    func testSpeedUnitSwitchChangesReadout() {
        let knots = 3.4
        let english = Locale(identifier: "en_US")
        let kn = "\(formatSpeed(knots, unit: "kn", locale: english)) \(speedUnitLabel("kn"))"
        let kmh = "\(formatSpeed(knots, unit: "kmh", locale: english)) \(speedUnitLabel("kmh"))"
        XCTAssertEqual(kn, "3.4 kn")
        XCTAssertEqual(kmh, "6.3 km/h")
        XCTAssertNotEqual(kn, kmh)
    }

    /// Degrees are three digits like a chart bearing (#822); compass stays the default.
    func testSetFormats() {
        XCTAssertEqual(formatSet(225, format: "compass"), "SW")
        XCTAssertEqual(formatSet(225, format: "degrees"), "225°")
        XCTAssertEqual(formatSet(45.4, format: "degrees"), "045°")
        XCTAssertEqual(formatSet(359.6, format: "degrees"), "000°")
        XCTAssertEqual(formatSet(-90, format: "degrees"), "270°")
        XCTAssertEqual(formatSet(225, format: "unsupported"), "SW")
    }

    // MARK: - Dedupe rule: each station renders in at most one group
    // (M4.5 precedence: My Location > Favorites > Near Me > Recents)

    func testHeroExcludedAndNearbyRecentShowsUnderNearMe() {
        let g = ListGroups(heroIds: ["a"], favoriteIds: [], recentIds: ["a", "b"],
                           rankedIds: ["a", "b", "c", "d"], nearCount: 4)
        XCTAssertFalse(g.nearMe.contains("a"), "hero must not repeat in Near Me")
        XCTAssertEqual(g.nearMe, ["b", "c", "d"])
        XCTAssertEqual(g.recents, [],
                       "a station both nearby and recent shows under Near Me only")
    }

    func testFavoritesExcludedFromNearMeAndRecents() {
        let g = ListGroups(heroIds: [], favoriteIds: ["b"], recentIds: ["b", "c", "z"],
                           rankedIds: ["a", "b", "c", "d", "e"], nearCount: 3)
        XCTAssertEqual(g.favorites, ["b"])
        XCTAssertEqual(g.nearMe, ["a", "c", "d"], "Near Me backfills past excluded ids")
        XCTAssertEqual(g.recents, ["z"], "Recents holds only stations not shown above")
    }

    /// Exclusion is render-time only: drop the hero/favorite (or fall past the
    /// Near Me cut) and the persisted recent surfaces again.
    func testExclusionIsRenderTimeOnly() {
        let hidden = ListGroups(heroIds: ["a"], favoriteIds: ["b"], recentIds: ["a", "b"],
                                rankedIds: ["a", "b"], nearCount: 2)
        XCTAssertEqual(hidden.recents, [])
        let restored = ListGroups(heroIds: [], favoriteIds: [], recentIds: ["a", "b"],
                                  rankedIds: ["a", "b", "c"], nearCount: 1)
        XCTAssertEqual(restored.nearMe, ["a"])
        XCTAssertEqual(restored.recents, ["b"],
                       "a recent past the Near Me cut surfaces in Recents")
    }

    // MARK: - Station regions: one distance unit, compass points intact (M50)

    /// NOAA's bearings ("6.6 nm SSE of") ride on a current's name and on a few
    /// tide regions, as the station database normalizes them. Two things must
    /// hold on every name and region line.
    func testBundledRegionsAreNauticalAndShoutTheirCompassPoints() {
        let titleCased = try! NSRegularExpression(
            pattern: "\\b(Nne|Ene|Ese|Sse|Ssw|Wsw|Wnw|Nnw|Ne|Se|Sw|Nw)\\b")
        // A distance, not a proper noun: Deepwater Point sits on the Miles
        // River (a subordinate current station since #268).
        let statute = try! NSRegularExpression(pattern: "\\b\\d+(?:\\.\\d+)?\\s*(?:mi\\.|miles?)\\b",
                                               options: .caseInsensitive)
        let lines = StationItem.all.flatMap { [$0.name, $0.region] }
        XCTAssertFalse(lines.isEmpty, "no bundled stations — did the resources ship?")
        for line in lines {
            let r = NSRange(line.startIndex..., in: line)
            XCTAssertNil(titleCased.firstMatch(in: line, range: r),
                         "compass abbreviation title-cased in \"\(line)\" (SSE, not Sse)")
            XCTAssertNil(statute.firstMatch(in: line, range: r),
                         "statute miles in \"\(line)\" — the distance pill speaks nm")
        }
    }

    /// The specific card Bryan found: "7.6 mi. Sse" is now "6.6 nm SSE".
    func testDiscoveryIslandSubtitleRendersFixed() {
        let names = StationItem.all.map(\.name).filter { $0.hasPrefix("Discovery Island,") }
        // Three since #268: the subordinate current station 2.6 nm SSE joined.
        XCTAssertEqual(Set(names), ["Discovery Island, 3.0 nm NE of", "Discovery Island, 6.6 nm SSE of",
                                    "Discovery Island, 2.6 nm SSE of"])
    }

    // MARK: - One entry per place (M50 matching-station grouping)

    func testSameNamedStationsCollapseToTheNearest() {
        let ranked = StationItem.all.sorted {
            $0.km(fromLat: firstRunFix.lat, lon: firstRunFix.lon) <
            $1.km(fromLat: firstRunFix.lat, lon: firstRunFix.lon)
        }
        let places = StationGroups(ranked: ranked)
        let canal = ranked.filter { $0.name == "Cape Cod Canal" }
        XCTAssertEqual(canal.count, 4, "the collision this exists for: four gauges along one canal")
        let shown = places.collapse(canal.map(\.id))
        XCTAssertEqual(shown, [canal[0].id], "one entry per name, the nearest")
        XCTAssertEqual(places.shownIds, places.collapse(ranked.map(\.id)),
                       "the memoised list is the same collapse the per-render call made")
        XCTAssertEqual(places.shown(canal[1].id), canal[0].id)
        XCTAssertEqual(places.matches(canal[0]).map(\.id), canal.map(\.id),
                       "the chooser still offers them all, nearest first")
    }

    /// A tide and a current station sharing a name are separate entries: a
    /// Currents filter must not lose a current behind a nearer tide namesake,
    /// and the chooser offers one series.
    func testSameNamedStationsCollapseWithinTheirSeries() throws {
        let places = StationGroups(ranked: StationItem.all)
        let northEnd = StationItem.all.filter { $0.name == "North End" }
        let tide = try XCTUnwrap(northEnd.first { $0.series == .tide })
        let current = try XCTUnwrap(northEnd.first { $0.series == .current })
        XCTAssertEqual(places.shown(tide.id), tide.id)
        XCTAssertEqual(StationItem.byId[places.shown(current.id)]?.series, .current)
        XCTAssertEqual(places.matches(tide).map(\.id), [tide.id])
        XCTAssertGreaterThan(places.matches(current).count, 1)
        XCTAssert(places.matches(current).allSatisfy { $0.series == .current })
    }

    /// A namesake picked in the chooser takes its place's entry wherever the
    /// place ranks; the chooser itself stays nearest first.
    func testChosenNamesakeTakesThePlace() {
        let ranked = StationItem.rankedByDistance(StationItem.all, lat: firstRunFix.lat, lon: firstRunFix.lon)
        let canal = ranked.filter { $0.name == "Cape Cod Canal" }
        let far = canal[3]
        let places = StationGroups(ranked: ranked, chosen: [far.id])
        XCTAssertEqual(places.shown(canal[0].id), far.id)
        XCTAssertEqual(places.collapse(canal.map(\.id)), [far.id])
        XCTAssert(places.shownIds.contains(far.id))
        XCTAssertFalse(places.shownIds.contains(canal[0].id))
        XCTAssertEqual(places.matches(canal[0]).map(\.id), canal.map(\.id))

        let stale = StationGroups(ranked: ranked, chosen: ["noaa/gone"])
        XCTAssertEqual(stale.shown(far.id), canal[0].id, "a pick that left the bundle falls back to the nearest")
    }

    /// iCloud carries one key per place: every key fits the 64-byte limit, and
    /// a pick reads back as the id it holds, whatever its key was named for.
    func testCloudPicksFitTheKeyLimitAndReadBackById() {
        let longest = StationItem.all.map { ChosenStationsStore.cloudKey($0.placeKey).utf8.count }.max() ?? 0
        XCTAssertLessThanOrEqual(longest, 64)
        let canal = StationItem.all.filter { $0.name == "Cape Cod Canal" }
        let raw: [String: Any] = [
            ChosenStationsStore.cloudKey(canal[0].placeKey): canal[1].id,
            ChosenStationsStore.cloudKey("tide|A Name The Catalog No Longer Uses"): canal[2].id,
            ChosenStationsStore.cloudPrefix + "stale": "noaa/gone",
            "slackwater.fav.x": 1.0,
        ]
        XCTAssertEqual(ChosenStationsStore.picks(raw), [canal[1].id, canal[2].id])
    }

    /// A pick is a station id. Builds before the catalog could rename a
    /// station kept it under the station's name; those read back by their
    /// values, so a rename in the catalog cannot orphan them.
    func testPicksSurviveTheNameTheyWereKeyedBy() throws {
        let d = UserDefaults(suiteName: #function)!
        defer { d.removePersistentDomain(forName: #function) }
        let canal = StationItem.all.filter { $0.name == "Cape Cod Canal" }
        d.set(["tide|Cape Cod Canal, before its rename": canal[1].id], forKey: AppGroup.chosenStationsKey)
        XCTAssertEqual(ChosenStationsStore.load(d), [canal[1].id])
        d.set([canal[2].id], forKey: AppGroup.chosenStationsKey)
        XCTAssertEqual(ChosenStationsStore.load(d), [canal[2].id])
    }

    /// Choosing a namesake replaces the pick for its place and leaves every
    /// other place's pick alone; a group answers with its nearest chosen member.
    func testChoosingReplacesThePlacesPickOnly() throws {
        let canal = StationItem.all.filter { $0.name == "Cape Cod Canal" }
        let friday = try XCTUnwrap(StationItem.byId[TideStationRecord.fridayHarborID])
        let before: Set<String> = [canal[1].id, friday.id]
        let after = ChosenStationsStore.choosing(canal[2], in: before)
        XCTAssertEqual(after, [canal[2].id, friday.id])
        let ranked = StationItem.rankedByDistance(canal, lat: firstRunFix.lat, lon: firstRunFix.lon)
        XCTAssertEqual(ChosenStationsStore.chosen(in: ranked, from: after)?.id, canal[2].id)
        XCTAssertNil(ChosenStationsStore.chosen(in: ranked, from: [friday.id]))
    }

    /// A chooser row names where its station sits, not just how far it is.
    func testPlaceLabelSpellsOutTheLandmark() {
        let label = { (name: String) in Set(StationItem.all.filter { $0.name == name }.map(\.placeLabel)) }
        XCTAssertEqual(label("Bailey Cut"), ["0.7 nm west of Bailey Cut"])
        XCTAssertEqual(label("Calaveras Point"), ["west of Calaveras Point"])
        XCTAssertEqual(label("Cape Cod Canal"), ["Cape Cod Canal, Sagamore", "Cape Cod Canal, Bournedale",
                                                 "Cape Cod Canal, Bourne Bridge", "Cape Cod Canal, RR. Bridge"])
    }

    /// A unique name is untouched — and gets no chooser (one option is noise).
    func testUniqueNameIsItsOwnEntry() {
        let ranked = StationItem.all
        let places = StationGroups(ranked: ranked)
        let friday = ranked.first { $0.id == TideStationRecord.fridayHarborID }!
        XCTAssertEqual(places.shown(friday.id), friday.id)
        XCTAssertEqual(places.matches(friday).count, 1)
    }

    /// Collapse keeps input order and drops the duplicates behind it — the
    /// Recents case (visit two Cape Cod Canal gauges, see one row).
    func testCollapseKeepsOrderAndDedupes() {
        let ranked = StationItem.all.sorted {
            $0.km(fromLat: firstRunFix.lat, lon: firstRunFix.lon) <
            $1.km(fromLat: firstRunFix.lat, lon: firstRunFix.lon)
        }
        let places = StationGroups(ranked: ranked)
        let canal = ranked.filter { $0.name == "Cape Cod Canal" }
        XCTAssertEqual(canal.count, 4)
        let friday = TideStationRecord.fridayHarborID
        XCTAssertEqual(places.collapse([canal[2].id, friday, canal[0].id]),
                       [canal[0].id, friday])
    }

    /// Series and provider are what a chooser row says when the names match.
    func testKindLabelsDistinguishSeriesAndProvider() {
        let byId = Dictionary(StationItem.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byId[TideStationRecord.fridayHarborID]?.kindLabel, "Tide · NOAA")
        XCTAssertEqual(byId["jma/MZ"]?.kindLabel, "Tide · JMA")
        XCTAssertEqual(byId["ticon/maizuru-hd24-jpn-jodc_jcg"]?.kindLabel, "Tide · TICON-4")
        XCTAssertEqual(stationFixture("dmi/26239", "Test", 0, 0).kindLabel, "Tide · DMI")
        XCTAssertEqual(stationFixture("jhod/0089", "Test", 0, 0).kindLabel, "Tide · Japan Coast Guard")
        XCTAssertEqual(stationFixture("linz/070", "Test", 0, 0).kindLabel, "Tide · LINZ")
        XCTAssertEqual(stationFixture("kartverket/ANX", "Test", 0, 0).kindLabel, "Tide · Kartverket")
        XCTAssertEqual(byId["current:noaa/PUG1744"]?.kindLabel, "Current · NOAA")
        XCTAssertEqual(byId[StationSuccessors.resolve("chs-victoria")]?.kindLabel, "Tide · CHS")
        XCTAssertEqual(byId[StationSuccessors.resolve("chs-active-pass")]?.kindLabel, "Current · CHS")
    }

    /// Nearby's caption names only the series (#1006).
    func testKindNamesLeaveOutTheProvider() {
        let byId = Dictionary(StationItem.all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byId[TideStationRecord.fridayHarborID]?.kindName, "Tide")
        XCTAssertEqual(byId["jma/MZ"]?.kindName, "Tide")
        XCTAssertEqual(byId["current:noaa/PUG1744"]?.kindName, "Current")
        XCTAssertEqual(byId[StationSuccessors.resolve("chs-victoria")]?.kindName, "Tide")
        XCTAssertEqual(byId[StationSuccessors.resolve("chs-active-pass")]?.kindName, "Current")
    }

    // MARK: - Distance ranking (#317)

    private func stationFixture(_ id: String, _ name: String,
                                _ lat: Double, _ lon: Double) -> StationItem {
        .tide(StationIndexInfo(TideStationRecord(
            id: id, name: name, region: "Test", aliases: [],
            latitude: lat, longitude: lon, timezone: "America/Vancouver",
            chartDatum: "Chart", datumOffset: 0,
            constituents: [.init(name: "M2", amplitude: 1.0, phase: 0)])))
    }

    /// The ordering contract the list and `StationGroups` depend on, against
    /// the comparator spelling it replaces.
    func testRankedByDistanceMatchesComparatorOrder() {
        let fix = (lat: 48.545, lon: -123.013)
        let items = [
            stationFixture("far", "Far Harbor", 50.0, -125.0),
            stationFixture("wilson-north", "Point Wilson", 48.60, -123.02),
            stationFixture("near", "Near Bay", 48.55, -123.02),
            stationFixture("wilson-south", "Point Wilson", 48.20, -123.10),
        ]
        let expected = items.sorted {
            $0.km(fromLat: fix.lat, lon: fix.lon) < $1.km(fromLat: fix.lat, lon: fix.lon)
        }
        let ranked = StationItem.rankedByDistance(items, lat: fix.lat, lon: fix.lon)
        XCTAssertEqual(ranked.map(\.id), expected.map(\.id))
        XCTAssertEqual(ranked.map(\.id), ["near", "wilson-north", "wilson-south", "far"])
        XCTAssertEqual(StationGroups(ranked: ranked).collapse(["wilson-south", "wilson-north"]),
                       ["wilson-north"], "the first station of a name is the nearest")
    }

    /// Co-located stations keep catalog order — the tide and current halves of
    /// one place share coordinates, and the list must not reshuffle them.
    func testEqualDistancesKeepCatalogOrder() {
        let a = stationFixture("a", "Twin", 48.6, -123.0)
        let b = stationFixture("b", "Twin", 48.6, -123.0)
        let ranked = StationItem.rankedByDistance([a, b], lat: 48.5, lon: -123.0)
        XCTAssertEqual(ranked.map(\.id), ["a", "b"])
        XCTAssertEqual(StationItem.rankedByDistance([b, a], lat: 48.5, lon: -123.0).map(\.id),
                       ["b", "a"])
    }

    /// The real catalog, not a fixture: nothing sorts ahead of a station
    /// closer than it.
    func testBundledCatalogRanksMonotonically() {
        let ranked = StationItem.rankedByDistance(StationItem.all,
                                                  lat: firstRunFix.lat, lon: firstRunFix.lon)
        XCTAssertEqual(ranked.count, StationItem.all.count)
        let km = ranked.map { $0.km(fromLat: firstRunFix.lat, lon: firstRunFix.lon) }
        XCTAssertEqual(km, km.sorted())
    }

    // MARK: - RecentsStore auto-select skip (M52 handshake, #3)

    /// The skip is scoped to the station auto-select opened. An unfitted CHS
    /// station's waiting view records nothing, so a bare flag would survive it
    /// and silently drop the next station the user genuinely opens (#3).
    @MainActor
    func testAutoSelectSkipDoesNotLeakToNextStation() {
        let store = RecentsStore.shared
        let auto = "auto-\(UUID().uuidString)"
        let opened = "opened-\(UUID().uuidString)"
        // Auto-select lands on an unfitted CHS station: skip armed, nothing
        // ever recorded for it. The user then opens another station.
        store.skipNextRecordID = auto
        store.record(opened)
        XCTAssertTrue(store.ids.contains(opened),
                      "a genuinely opened station must not be eaten by a stale auto-select skip")
        XCTAssertNil(store.skipNextRecordID, "any record attempt disarms the skip")
        // The normal handshake still holds: the auto-opened detail itself is
        // skipped once, then counts as viewed on a real revisit.
        store.skipNextRecordID = auto
        store.record(auto)
        XCTAssertFalse(store.ids.contains(auto), "the auto-opened detail is not the user viewing a station")
        store.record(auto)
        XCTAssertTrue(store.ids.contains(auto), "a later genuine open must record")
        store.remove(opened)
        store.remove(auto)
    }

    // MARK: - FavoritesStore round trip (ends clean — App Group defaults)

    @MainActor
    func testFavoriteToggleRoundTrip() {
        let store = FavoritesStore.shared
        let id = "test-station-\(UUID().uuidString)"
        XCTAssertFalse(store.contains(id))
        store.toggle(id)
        XCTAssertTrue(store.contains(id), "toggle must add a new favorite")
        XCTAssertEqual(AppGroup.defaults.stringArray(forKey: AppGroup.favoritesKey)?.contains(id), true)
        store.toggle(id)
        XCTAssertFalse(store.contains(id), "second toggle must remove it")
        // Spec §9: unfavoriting re-files to Recents.
        XCTAssertTrue(RecentsStore.shared.ids.contains(id))
        RecentsStore.shared.remove(id)
        XCTAssertFalse(RecentsStore.shared.ids.contains(id), "remove must clear the recent")
    }
}
