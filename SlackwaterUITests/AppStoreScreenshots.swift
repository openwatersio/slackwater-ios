// Slackwater — GPL v3. The App Store sets (#4): six frames, shot once per
// device size App Store Connect requires. Same generator mechanism as
// WebsiteScreenshots — gated on SLACKWATER_SHOTS, driven by
// scripts/screenshots.sh, which pins the simulator, the 9:41 status bar and
// the directory the PNGs land in. That script's header carries the two
// commands; the frames are not committed.
//
// Everything that decides what is ON a frame is pinned: the app clock and the
// location fix and favorites come from `ShotWalk`, and each scrub instant is
// read off the station's own schedule rather than written down, so a
// regenerated harmonic bundle moves the frame instead of quietly flattening
// it. Frames are numbered because App Store Connect orders an upload by
// filename.
//
// Only the free widget previews are cropped from the Premium sheet. The live
// readings frame is the one paid feature in the set, and its exported caption
// says Premium; no other frame may show a paid feature, and none may imply
// navigation use.
import XCTest

final class AppStoreScreenshots: ShotWalk {
    /// How wide a slice of the world the map frame shows, in degrees of
    /// longitude across the map pane, and where it is centered. Regional, not
    /// continental: the chart style stops drawing coastline and bathymetry
    /// detail long before a continent fits, and a wider camera flattens the
    /// Salish Sea into one grey shape with the pins as specks. At this span
    /// the passes are passes and every pin sits on a place.
    private let mapSpanDegrees = 2.4
    private let mapCenter = "48.30,-123.20"

    /// One favorite, not `ShotWalk`'s two. A phone fits four cards above the
    /// FAB row, and the frame is about the three groups being on screen
    /// together — a second favorite pushes the Near Me header under the FABs.
    override func setUp() async throws {
        try await super.setUp()
        seededFavorites = "noaa/9444900"
    }

    override func launchShots(_ extra: [String] = [], scrubTo time: String? = nil,
                              epoch: String? = nil, instant: String? = nil) -> XCUIApplication {
        // These frames use bundled NOAA places; nearby Canadian downloads obscure the list.
        super.launchShots(extra + ["-chsResetModels", "-chsFitOnly", "none"],
                          scrubTo: time, epoch: epoch, instant: instant)
    }

    func testAppStoreShots() throws {
        try skipUnlessShooting()
        // Every accepted size is a portrait pixel count, and a simulator keeps
        // whatever orientation the last run left it in.
        XCUIDevice.shared.orientation = .portrait

        currentsInSlackWindow()
        tideMidRise()
        scrubbedUnderTheMoon()
        nearbyWithFavorites()
        mapAtRegionalScale()
        liveReadingsBesideThePrediction()
    }

    func testFreeWidgetPreviews() throws {
        try skipUnlessShooting()
        XCUIDevice.shared.orientation = .portrait
        freeWidgetPreviews()
    }

    // MARK: - 1. Currents inside a slack window

    private func currentsInSlackWindow() {
        // Three launches, the first two only to read the station. `-scrubInstant`
        // is a launch argument, so the instant has to be known before the app
        // starts, and the window the frame is about is the station's own — a
        // time written down here would go on producing a frame after the
        // harmonics moved under it, just not one inside a window.
        //
        // The schedule names the day's peaks and no slack: a harmonic station
        // with cross-axis flow never reaches zero, so its slack is the window
        // under the slack-window speed (current-charts §10). Parked just past
        // a peak, the pill counts down to that window's opening.
        var app = launchShots(scrubTo: "12:00")
        openSanJuanChannel(app)
        let peak = (scheduleTimes(app, naming: "Flood") + scheduleTimes(app, naming: "Ebb")).sorted().daytime

        app = launchShots(scrubTo: peak.minutesLater(1))
        openSanJuanChannel(app)
        settleScrub(app, at: localizedClock(peak.minutesLater(1)))
        let opening = commentaryPill(app).label
        guard opening.hasPrefix("Slack window in"), let wait = opening.minutesCounted else {
            return XCTFail("the pill past the \(peak) peak does not count down to a slack window: \(opening)")
        }
        // A quarter hour past the opening is well inside a window that lasts
        // the better part of an hour at this station's springs.
        let inside = peak.minutesLater(1 + wait + 15)

        app = launchShots(scrubTo: inside)
        openSanJuanChannel(app)
        assertCurrentDetailRendered(app)
        settleScrub(app, at: localizedClock(inside))
        XCTAssert(commentaryPill(app).label.hasPrefix("Slack window closes"),
                  "the currents frame is not inside a slack window: \(commentaryPill(app).label)")
        save(app, "01-currents-slack.png")
    }

    // MARK: - 2. A genuinely varied tide

    private func tideMidRise() {
        // Seattle on a full moon: a mixed tide at its spring range, with the
        // diurnal inequality that makes one of the day's two highs plainly
        // taller than the other.
        var app = launchShots(scrubTo: "12:00")
        openStation(app, search: "seattle", named: "Seattle")
        let high = scheduleTimes(app, naming: "HIGH").daytime
        // A quarter cycle before the high is where a semidiurnal tide runs
        // fastest, so the frame carries the movement chevrons and a rate of
        // rise rather than a turn's flat water.
        let rising = high.hoursEarlier(3)

        app = launchShots(scrubTo: rising)
        openStation(app, search: "seattle", named: "Seattle")
        settleScrub(app, at: localizedClock(rising))
        XCTAssert(leadReading(app).label.hasPrefix("Rising"),
                  "the tide frame should be mid-rise, not \(leadReading(app).label)")
        save(app, "02-tide-rising.png")
    }

    // MARK: - 3. The scrubber, parked away from now

    private func scrubbedUnderTheMoon() {
        // Parked at night, which is the frame's whole point twice over: the
        // sky behind the strip is dark with the full moon in it, and the
        // centerline is hours off `now`, so the return-to-now pill is on
        // screen saying this is a timeline you move rather than a table you
        // read. Parked by launch argument rather than by a synthesised drag —
        // the strip's magnet pulls a released drag onto the nearest stop, and
        // which stop that is depends on the device's strip width.
        let app = launchShots(scrubTo: "23:30")
        openFridayHarbor(app)
        settleScrub(app, at: localizedClock("23:30"))
        XCTAssert(app.buttons["Return to now"].appears(within: 5),
                  "the centerline is not parked off now")
        save(app, "03-scrubber.png")
    }

    // MARK: - 4. Nearby list with Favorites

    private func nearbyWithFavorites() {
        let app = launchShots()
        XCTAssert(app.staticTexts["My Location"].appears(within: 10))
        XCTAssert(app.staticTexts["Favorites"].appears(within: 10),
                  "the seeded favorites never grouped")
        XCTAssert(app.staticTexts["Near Me"].appears(within: 10))
        settleLayout(app.staticTexts["Near Me"].firstMatch)
        save(app, "04-nearby.png")
    }

    // MARK: - 5. The map

    private func mapAtRegionalScale() {
        // The camera is set at launch and the pane's width is not the
        // window's — iPad puts the map in the split's detail column — so the
        // zoom that frames `mapSpanDegrees` is measured on THIS device and
        // the map relaunched with it. Without that, one written-down zoom
        // frames the coast on the phone and half the Pacific on the iPad.
        var app = launchShots(["-openMap", "-mapCenter", mapCenter])
        let canvas = app.otherElements["map-canvas"].firstMatch
        XCTAssert(canvas.appears(within: 10))
        let paneWidth = settled { canvas.frame.width }
        // MapLibre's world is 512 points across at zoom 0 (the same constant
        // `tapPin` works in).
        let zoom = log2(paneWidth * 360 / mapSpanDegrees / 512)

        app = launchShots(["-openMap", "-mapCenter", mapCenter,
                           "-mapZoom", String(format: "%.3f", zoom)])
        XCTAssert(app.otherElements["map-canvas"].firstMatch.appears(within: 10))
        sleep(5)  // nothing the map draws reaches the accessibility tree
        save(app, "05-map.png")
    }

    // MARK: - 6. Live readings (Premium)

    private func liveReadingsBesideThePrediction() {
        // The fixture gauge reads above the prediction, so the white line and
        // the shaded gap are both on screen. Numbered last so the five free
        // captures keep their names; the exporter places it after the tides.
        let app = launchShots(["-seedPremium", "-liveFixture"])
        openFridayHarbor(app)
        XCTAssert(app.descendants(matching: .any)["detail-live-legend"].firstMatch.appears(within: 20),
                  "the live line never drew")
        settleLayout(app.descendants(matching: .any)["detail-live-legend"].firstMatch)
        save(app, "06-live.png")
    }

    // MARK: - Helpers

    private func freeWidgetPreviews() {
        let app = launchShots()
        guard app.windows.firstMatch.frame.width < app.windows.firstMatch.frame.height else { return }
        // The free widgets sit on the Premium sheet, under the comparison table.
        let support = app.buttons["support-slackwater"]
        scrollTo(support, in: app)
        support.tap()
        XCTAssert(app.navigationBars["Slackwater Premium"].appears(within: 5))
        let heading = app.staticTexts["Home screen — free"].firstMatch
        let next = app.staticTexts["Next Event"].firstMatch
        // The sheet pins Get Premium at the bottom; the crop must stay clear of it. The
        // first card's example marks the sheet as settled, and the bounds are read again
        // afterwards: the buy button grows by a price line once the product loads.
        XCTAssert(app.otherElements["premium-preview-print"].appears(within: 10))
        scrollTo(next, in: app, visibleFrame: premiumContentFrame(in: app))
        settleLayout(next)
        var bounds = premiumContentFrame(in: app)
        // A swipe lands where it lands, and one that carries the heading under the bar
        // leaves the first preview cut. Drag the heading back to the top of the content.
        if heading.frame.minY < bounds.minY + 12 {
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: bounds.midX, dy: bounds.midY))
            let end = start.withOffset(CGVector(dx: 0, dy: bounds.minY + 12 - heading.frame.minY))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            settleLayout(next)
            bounds = premiumContentFrame(in: app)
        }
        // Measured from the sheet's edge, which is inset from the window on iPad.
        let crop = CGRect(x: heading.frame.minX, y: heading.frame.maxY + 10,
                          width: min(364, bounds.width - 2 * (heading.frame.minX - bounds.minX)),
                          height: next.frame.minY - heading.frame.maxY - 20)
        XCTAssert(heading.isHittable && next.isHittable)
        XCTAssertGreaterThan(crop.height, 330, "both widget previews must be loaded")
        XCTAssert(bounds.contains(crop), "widget previews must be entirely visible above the buy button")
        let shot = XCUIScreen.main.screenshot().image
        let pixels = crop.applying(CGAffineTransform(scaleX: shot.scale, y: shot.scale))
        guard let image = shot.cgImage?.cropping(to: pixels),
              let data = UIImage(cgImage: image).pngData() else {
            XCTFail("could not crop the free widget previews")
            return
        }
        do {
            try data.write(to: URL(fileURLWithPath: shotDir + "/widgets.png"))
        } catch {
            XCTFail("could not save widget previews: \(error)")
        }
    }

    private func openSanJuanChannel(_ app: XCUIApplication) {
        openStation(app, search: "san juan channel", named: "San Juan Channel, south entrance")
    }

    private func openStation(_ app: XCUIApplication, search: String, named: String) {
        openSearch(app, search)
        pickSearchResult(app, app.staticTexts[named].firstMatch)
        XCTAssert(leadReading(app).appears(within: 10), "\(named) detail did not render")
    }

    /// Every time on today's schedule whose row names `stop` — "HIGH",
    /// "Flood" — as 24-hour "HH:mm". Today's group is the only one expanded on
    /// arrival, so these are today's rows and no scrolling is needed to reach
    /// them: the labels are in the tree whether or not the rows are on screen.
    private func scheduleTimes(_ app: XCUIApplication, naming stop: String) -> [String] {
        let times = scheduleRows(app)
            .filter { $0.label.localizedCaseInsensitiveContains(stop) }
            .compactMap { row -> String? in
                (row.value as? String)?.clock24
            }
        XCTAssertFalse(times.isEmpty, "no \(stop) row on today's schedule: "
                       + scheduleRows(app).map { "\($0.label) = \(String(describing: $0.value))" }.joined(separator: "; "))
        return times
    }

}

private extension String {
    /// A localized clock → "13:22".
    var clock24: String? {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("jm")
        guard let date = formatter.date(from: self) else { return nil }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        guard let hour = parts.hour, let minute = parts.minute else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }

    /// "13:22" → (13, 22).
    var hourMinute: (Int, Int) {
        let parts = split(separator: ":")
        return (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
    }

    /// "13:22" → "13:52" for 30. Same calendar day: every caller steps on
    /// from a daytime peak by less than a tide.
    func minutesLater(_ minutes: Int) -> String {
        let (h, m) = hourMinute
        let total = min(h * 60 + m + minutes, 23 * 60 + 59)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// "Slack window in 2 hours, 14 minutes" → 134. English, as the walk runs.
    var minutesCounted: Int? {
        func count(_ unit: String) -> Int? {
            guard let match = range(of: "[0-9]+(?= \(unit))", options: .regularExpression) else { return nil }
            return Int(self[match])
        }
        let hours = count("hour"), minutes = count("minute")
        guard hours != nil || minutes != nil else { return nil }
        return (hours ?? 0) * 60 + (minutes ?? 0)
    }

    /// "13:22" → "10:22". Same calendar day by construction — every caller
    /// steps back from an afternoon stop.
    func hoursEarlier(_ hours: Int) -> String {
        let (h, m) = hourMinute
        return String(format: "%02d:%02d", max(h - hours, 0), m)
    }
}

private extension Array where Element == String {
    /// The first stop at or after 11:00, else the last of the day — a frame
    /// wants a stop in daylight, and every station these walks open has one.
    var daytime: String { first { $0 >= "11:00" } ?? last! }
}
