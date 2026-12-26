// Slackwater — GPL v3. The shared base for the UI-test classes that walk the
// app's surfaces and save screenshots. They double as the smoke check that
// every interaction actually responds.
//
// The app opens on the list, which asks for location on its first appear —
// tests seed or reset that state explicitly (-seedLocationAsk /
// -resetLocationAsk) because a UserDefaults value passed as a launch argument
// would mask in-app writes.
//
// The suite is split across several classes because XCTest distributes parallel
// work per CLASS, not per test: with `parallelizable` set on this target in
// TestPlans/Slackwater.xctestplan, each class gets its own simulator clone. The
// four screenshot classes are weight-balanced from measured durations so the
// clones finish together, and every live-IWLS test lives in LiveFetchTests so
// those requests stay sequential however many clones run — a clone is its own
// process, and the fetcher's request pacing cannot coordinate across processes.
import UIKit
import XCTest
import notify

@MainActor class ScreenshotTestCase: XCTestCase {
    let shotDir = ProcessInfo.processInfo.environment["M1_SHOT_DIR"] ?? "/tmp"
    static let fixtureNow = "1788868800"
    static let fixtureDate = Date(timeIntervalSince1970: TimeInterval(fixtureNow)!)
    private var fixtureNotifyTokens: [String: Int32] = [:]

    /// One miss is the whole report. Left to continue, a test that lost one
    /// race walks on into four more waits, each scaled 4× on CI, and buries
    /// the first cause under a ten-minute cascade (#474).
    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        // Orientation outlives a test on its simulator clone, so the next class there inherits it.
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        for token in fixtureNotifyTokens.values { notify_cancel(token) }
        fixtureNotifyTokens.removeAll()
        try await super.tearDown()
    }

    func testArguments(_ args: [String], live: Bool = false, resetSettings: Bool = true) -> [String] {
        // -resetSeriesFilter / -resetChosenStations: the Tides/Currents pick and
        // chooser picks persist, and one test's pick would otherwise change
        // the next test's lists.
        // -seedTour: arm() now fires on every launch, so without this every
        // detail-opening test would grow an unexpected coach mark.
        // -seedLocationAsk: the list asks for location on its first appear,
        // and a test without a location flag would otherwise raise the real
        // system prompt. A test of that first appear passes -resetLocationAsk.
        // -uiTestQuiet: no animations, so the app has none to finish and
        // XCUITest's wait for them cannot spend its 60 s timeout before every
        // event and every query (#556, SlackwaterApp.swift). The screenshot
        // walks (`launchShots`) build their own arguments and keep the app as
        // users see it.
        var result = args + ["-noCloudSync", "-resetSeriesFilter", "-resetChosenStations",
                             "-currentFillOff", "-chartPacksOff", "-seedTour", "-uiTestQuiet",
                             "-nowEpoch", Self.fixtureNow]
        if !args.contains("-resetLocationAsk") { result.append("-seedLocationAsk") }
        // Opt out only when a relaunch is asserting persisted preferences. The fixed clock
        // keeps a free day an earlier test started running, so it is reset with them.
        if resetSettings { result += ["-resetUnits", "-resetComfortCurrent", "-resetSkyBodies", "-resetFreeDay"] }
        if !live && !args.contains("-chsFixture") && !args.contains("-networkKillSwitch") {
            result.append("-networkKillSwitch")
        }
        return result
    }

    func releaseFixture(_ token: String, _ checkpoint: String) {
        let name = "org.openwaters.slackwater.ui.\(token).\(checkpoint)"
        var registration: Int32 = 0
        XCTAssertEqual(name.withCString { notify_register_check($0, &registration) },
                       UInt32(NOTIFY_STATUS_OK), "could not register UI fixture checkpoint \(checkpoint)")
        fixtureNotifyTokens[name] = registration
        XCTAssertEqual(notify_set_state(registration, 1), UInt32(NOTIFY_STATUS_OK),
                       "could not set UI fixture checkpoint \(checkpoint)")
        XCTAssertEqual(name.withCString { notify_post($0) }, UInt32(NOTIFY_STATUS_OK),
                       "could not publish UI fixture checkpoint \(checkpoint)")
    }

    /// Wait for a condition `waitForExistence` cannot express — hittability,
    /// keyboard focus, a label the app rewrites when the work behind it lands.
    /// Generous by default: on a machine running parallel simulator clones a
    /// wait that passes costs nothing, while one that is too short costs an
    /// intermittent failure, the worst thing a guard suite can carry.
    /// Returns rather than asserts — the caller's own assertion, taken after
    /// the wait, is what reports the failure and names it.
    ///
    /// Wait for the noun the next line reads. An element that stays in the
    /// tree and rewrites itself — the commentary pill on a jump — is hittable
    /// before the app has processed the tap, so `isHittable == true` alone is
    /// satisfied at t=0 and the label is read mid-transition (#341). Put the
    /// label condition in the predicate: `"isHittable == true AND label
    /// CONTAINS ' in '"`. Timeout scaling cannot reach a wait that never waits.
    @discardableResult
    func waitFor(_ element: XCUIElement, _ condition: String,
                 timeout: TimeInterval = 10) -> Bool {
        let met = XCTNSPredicateExpectation(predicate: NSPredicate(format: condition),
                                            object: element)
        return XCTWaiter().wait(for: [met], timeout: scaled(timeout)) == .completed
    }

    /// Polls `condition` on this machine's clock, for a state no one element's predicate can express.
    func eventually(within timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(scaled(timeout))
        while !condition() {
            guard Date.now < deadline else { return false }
            usleep(250_000)
        }
        return true
    }

    func openSearch(_ app: XCUIApplication, _ text: String) {
        let fab = app.buttons["Search"].firstMatch
        XCTAssert(fab.appears(within: 10), "search FAB did not appear")
        // retap if dropped — once search opens the FAB is a11y-hidden, so no double-fire
        let field = app.textFields.firstMatch
        var opened = false
        for _ in 0..<3 {
            if fab.exists, fab.isHittable { fab.tap() }
            if field.appears(within: 5) { opened = true; break }
        }
        XCTAssert(opened, "search input did not appear")
        _ = focused(field)
        type(text, into: field)
    }

    /// `typeText`, checked. A loaded runner drops keystrokes while typeText
    /// reports success ("malibu" landed as "m", "deception" as "dec"), and a
    /// whole-string retype drops them the same way. So the retype clears the
    /// field and goes one character at a time, confirming each before the
    /// next. The assertion judges and reports one settled read; a re-read
    /// after the deadline prints `holds "Friday", not "Friday"` (#474).
    ///
    /// The field can also lose keyboard focus between keystrokes — seen twice
    /// on CI, the query stopping after "f" and after "fr" with "Neither
    /// element nor any descendant has keyboard focus". `typeText` throws
    /// rather than retrying, and a whole-string call throws mid-string with
    /// nothing to catch it, so every pass goes one keystroke at a time and
    /// each keystroke first makes sure the field still has focus.
    func type(_ text: String, into field: XCUIElement, expecting expected: String? = nil) {
        let expected = expected ?? text
        for ch in text { focused(field).typeText(String(ch)) }
        var observed = valueLanded(in: field, expecting: expected)
        for _ in 0..<2 where observed != expected {
            // Over-delete: `observed` may itself be mid-landing, and deleting
            // past empty costs nothing.
            focused(field).typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,
                                           count: observed.count + expected.count))
            var prefix = ""
            for ch in expected {
                prefix.append(ch)
                focused(field).typeText(String(ch))
                if !waitFor(field, holdsValue(prefix), timeout: 2) { break }
            }
            observed = valueLanded(in: field, expecting: expected)
        }
        XCTAssertEqual(observed, expected, "the search field never took the query")
    }

    /// Restore focus at the trailing edge so retyping resumes after the existing query.
    @discardableResult
    private func focused(_ field: XCUIElement) -> XCUIElement {
        if NSPredicate(format: "hasKeyboardFocus == true").evaluate(with: field) { return field }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        XCTAssert(waitFor(field, "hasKeyboardFocus == true", timeout: 5),
                  "the search field would not take keyboard focus")
        return field
    }

    private func holdsValue(_ value: String) -> String {
        NSPredicate(format: "value == %@", value).predicateFormat
    }

    /// Wait for `field` to hold `expected`, a second per character, then hand
    /// back a settled read either way so the caller judges and reports the
    /// same string. An empty field reads as its placeholder.
    private func valueLanded(in field: XCUIElement, expecting expected: String) -> String {
        if waitFor(field, holdsValue(expected), timeout: max(2, Double(expected.count))) {
            return expected
        }
        return settled { field.value as? String ?? "" }
    }

    /// Open the Downloads sheet from the list footer, retapping like
    /// openSearch: a loaded runner drops taps on a button that never moved (#368).
    func openDownloads(_ app: XCUIApplication) {
        let indicator = app.buttons["offline-status"].firstMatch
        scrollTo(indicator, in: app)
        let title = app.navigationBars["Downloads"]
        for _ in 0..<3 {
            // A sheet that arrived late obscures the indicator, so it cannot take a retap.
            if !title.exists, indicator.exists, indicator.isHittable { indicator.tap() }
            if title.appears(within: 5) { return }
        }
        XCTFail("the indicator did not open the downloads manager")
    }

    // Hosted runners can drop a short tap on a downloads choice after the sheet reopens.
    func tapDownloadChoice(_ choice: XCUIElement) {
        settleLayout(choice)
        choice.press(forDuration: 0.15)
    }

    func openSettings(_ app: XCUIApplication) {
        let button = app.buttons["Settings"].firstMatch
        scrollTo(button, in: app)
        button.tap()
    }

    /// Tap a search result and confirm the pick actually landed. The overlay
    /// closes itself on a successful pick, so the search field disappearing
    /// IS the landed signal — and the one queryable thing a dropped tap
    /// leaves unchanged. Same dropped-tap mechanism and bounded retap as
    /// openSearch's FAB: under clone load a tap can land mid-refilter (each
    /// keystroke re-ranks the results) and die silently. Retapping cannot
    /// double-fire — once the overlay closes, the result card is gone.
    func pickSearchResult(_ app: XCUIApplication, _ result: XCUIElement) {
        XCTAssert(result.appears(within: 10), "search result did not appear")
        let field = app.textFields.firstMatch
        for _ in 0..<3 {
            // `exists`, not `isHittable`: a result under the search bar reads
            // as not hittable yet takes the tap (ten "Boston" hits since #268
            // put the tide station fourth, under the bar). The guard is for a
            // result that vanished mid-refilter, and `exists` is that test.
            if result.exists { result.tap() }
            if field.disappears(within: 5) { return }
        }
        XCTFail("tap on a search result never closed the search overlay")
    }

    /// The X glass circle beside the bottom input.
    func closeSearch(_ app: XCUIApplication) {
        app.buttons["Close search"].firstMatch.tap()
        XCTAssert(stationList(app).appears(within: 5))
    }

    func stationList(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["station-list"].firstMatch
    }

    /// Leave a detail through its back button and confirm the pop landed. A
    /// back tap taken while the detail is still settling is dropped — the
    /// offline lane lost it on `main` (#378) and
    /// `testM43FavoritesAndSwipeActions` lost it on #552 — so this is a
    /// bounded retap on a landed signal, `pickSearchResult`'s shape.
    ///
    /// The signal is the button leaving: the list has none, and neither does
    /// the iPad's empty detail pane, while the sidebar's list is on screen
    /// before AND after the pop and cannot say whether it landed. A pop that
    /// returns to another detail names it as `landed` instead, since that
    /// detail has a back button of its own.
    func goBack(_ app: XCUIApplication, to landed: XCUIElement? = nil) {
        let back = app.buttons["detail-back"].firstMatch
        XCTAssert(back.appears(within: 5), "no back button on the detail")
        var popped = false
        for _ in 0..<3 {
            if back.exists { back.tap() }
            let done = landed.map { $0.appears(within: 5) } ?? back.disappears(within: 5)
            if done { popped = true; break }
        }
        XCTAssert(popped, "the back tap did not leave the detail")
    }

    /// The list's own scroll container. `app.swipeUp()` gestures at the centre
    /// of the whole app, which in the iPad split lands in the DETAIL pane and
    /// scrolls nothing — the sidebar list has to be swiped directly. The pane
    /// opens on a station, so "the first scroll view" is the detail's as often
    /// as the list's: go by identifier, and only then guess.
    func listContainer(_ app: XCUIApplication) -> XCUIElement {
        let named = stationList(app)
        if named.exists { return named }
        for query in [app.tables, app.collectionViews, app.scrollViews] {
            let el = query.firstMatch
            if el.exists { return el }
        }
        return app
    }

    /// Use the target's container because the iPad sidebar stays mounted beside other scroll views.
    ///
    /// Locates the target through `snapshot()`, which comes back empty for an
    /// element that has left the tree, where a property read fails the test
    /// outright, as it does for a row re-sorted out of a lazy stack (#786).
    /// `isHittable` is the one live read, taken only once the snapshot puts
    /// the target in view. The container is read through its properties: a
    /// snapshot would copy its whole subtree on every check.
    func scrollTo(_ el: XCUIElement, in app: XCUIApplication,
                  within preferredContainer: XCUIElement? = nil, visibleFrame: CGRect? = nil) {
        // A lazy row needs its scroll container before it appears in the accessibility tree.
        if let preferredContainer, !preferredContainer.appears(within: 5) {
            XCTFail("preferred scroll container did not appear")
            return
        }
        var container = preferredContainer ?? listContainer(app)
        let reachable = {
            guard let target = try? el.snapshot(), !target.frame.isEmpty, container.exists else { return false }
            var bounds = container.frame.intersection(app.windows.firstMatch.frame)
            // Reserve a bottom margin for floating controls; this does not measure their safe-area-adjusted frames.
            if container.identifier == "station-list" { bounds.size.height -= 80 }
            if let visibleFrame { bounds = bounds.intersection(visibleFrame) }
            return bounds.contains(target.frame) && el.isHittable
        }
        var inReach = false, pinned = preferredContainer != nil
        for attempt in 0...10 {
            let target = try? el.snapshot()
            if !pinned, let target, let found = scrollContainer(holding: target, in: app) {
                (container, pinned) = found
            }
            if reachable() {
                _ = settled { (try? el.snapshot())?.frame }
                inReach = reachable()
                if inReach { break }
            }
            if attempt < 10 {
                if !container.exists, preferredContainer == nil { container = listContainer(app) }
                // A swipe can carry a short row past the sheet's top edge.
                if let target, !target.frame.isEmpty, target.frame.minY < (visibleFrame?.minY ?? container.frame.minY) {
                    container.swipeDown(velocity: .slow)
                } else {
                    container.swipeUp(velocity: .slow)
                }
            }
        }
        if inReach { return }
        _ = settled { (try? el.snapshot())?.frame }
        let found = (try? el.snapshot()).map { "\($0.identifier) \($0.frame)" } ?? "missing"
        let box = container.exists ? "\(container.identifier) \(container.frame)" : "missing"
        XCTAssert(reachable(), "could not scroll element within reach: target \(found), container \(box)")
    }

    func premiumContentFrame(in app: XCUIApplication) -> CGRect {
        let bar = app.navigationBars["Slackwater Premium"].frame
        let buy = app.buttons["premium-buy"]
        // The opaque footer starts 12 points above its button (PremiumPurchaseControls).
        let bottom = buy.exists ? buy.frame.minY - 12
            : app.scrollViews.containing(.any, identifier: "premium-table").firstMatch.frame.maxY
        return CGRect(x: bar.minX, y: bar.maxY, width: bar.width, height: bottom - bar.maxY)
    }

    /// The scroll view around `target`, queried by its own identifier when it
    /// has one (`pinned`): a `containing` query stops resolving once the target leaves.
    private func scrollContainer(holding target: any XCUIElementSnapshot,
                                 in app: XCUIApplication) -> (XCUIElement, pinned: Bool)? {
        let identifier = target.identifier.isEmpty ? target.label : target.identifier
        for query in [app.tables, app.collectionViews, app.scrollViews] {
            let match = query.containing(target.elementType, identifier: identifier).firstMatch
            guard match.exists else { continue }
            let name = match.identifier
            return name.isEmpty ? (match, false) : (query.matching(identifier: name).firstMatch, true)
        }
        return nil
    }

    /// Pan the timeline strip under its fixed centerline (drag left = later).
    /// Targets the strip element itself so the drag lands on it at any size —
    /// a window-normalized offset (dy 0.8) misses the strip on iPad.
    func scrubStrip(_ app: XCUIApplication) {
        let strip = app.otherElements["timeline-strip"].firstMatch
        XCTAssert(strip.appears(within: 5), "timeline strip missing")
        // A scrub starts moving promptly so the alert long-press recognizer cannot claim it.
        strip.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo:
                strip.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)),
                // Hosted runners can recognize the pan late; keep moving long enough to scroll before lifting.
                withVelocity: XCUIGestureVelocity(rawValue: 100), thenHoldForDuration: 0)
        XCTAssertFalse(app.descendants(matching: .any)["alert-sheet"].exists, "scrubbing opened the alert sheet")
    }

    /// Bring the whole strip into view so its Now pill clears system chrome (#634).
    func returnToNow(_ app: XCUIApplication) {
        let now = app.buttons["detail-return-now"].firstMatch
        XCTAssert(now.appears(within: 5), "scrubbing away revealed no return-to-now")
        scrollTo(app.otherElements["timeline-strip"].firstMatch, in: app)
        settleScrub(app)
        var home = false
        for _ in 0..<3 {
            if now.exists { now.tap() }
            if now.disappears(within: 5) { home = true; break }
        }
        XCTAssert(home, "return-to-now did not bring the strip home")
    }

    /// `system.open` routes through SpringBoard, which asks before handing a
    /// custom scheme to an app. Tap through it so the test measures the app and
    /// not the confirmation. `if` rather than an assert: the prompt is a
    /// SpringBoard policy, not ours, and it is not shown on every runtime. It
    /// is in the simulator's language, whatever `-AppleLanguages` the app has.
    func openDeepLink(_ url: URL) {
        XCUIDevice.shared.system.open(url)
        let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .buttons["Open"].firstMatch
        if confirm.appears(within: 5) { confirm.tap() }
    }

    /// The standard preamble: launch with `args`, wait for the list. Tests
    /// whose first screen is not the list (the first-run tour, -openMap) and
    /// mid-test relaunches on an existing app stay inline.
    func launch(_ args: String...) -> XCUIApplication {
        launch(args)
    }

    func launch(_ args: [String], resetSettings: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        // -noCloudSync on every launch: favourites live in iCloud KVS (#134),
        // the simulator's copy outlives the run, and a test that stars a gate
        // would otherwise leak it into the next test's "clean" device.
        app.launchArguments = testArguments(args, resetSettings: resetSettings)
        app.launch()
        XCTAssert(stationList(app).appears(within: 10))
        return app
    }

    func launchLive(_ args: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = testArguments(args, live: true)
        app.launch()
        XCTAssert(stationList(app).appears(within: 10))
        return app
    }

    /// The small live-IWLS compatibility smoke class skips itself outside
    /// `./scripts/test.sh --live`, which sets
    /// TEST_RUNNER_SLACKWATER_LIVE=1 — xcodebuild strips the prefix and sets
    /// the rest on this UI-test runner process, the same route M1_SHOT_DIR
    /// rides above.
    func skipUnlessLive() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SLACKWATER_LIVE"] == nil,
                      "live IWLS smoke — run ./scripts/test.sh --live")
    }

    /// Units live in Settings only: toggle there.
    func setUnits(_ app: XCUIApplication, _ label: String) {
        openSettings(app)
        let segment = app.buttons[label]
        XCTAssert(segment.appears(within: 5))
        segment.tap()
        app.buttons["Done"].tap()
        XCTAssert(stationList(app).appears(within: 5))
    }

    /// Tap a detail tile until its sheet opens. A loaded machine can drop a tap made
    /// as the page settles; an inert tile still never opens one.
    func openSheet(_ app: XCUIApplication, _ title: String, from tile: XCUIElement) -> Bool {
        let bar = app.navigationBars[title]
        for _ in 0..<3 {
            if tile.isHittable { tile.tap() }
            if bar.appears(within: 5) { return true }
        }
        return false
    }

    /// Search "friday" via the FAB → tap the tide card → detail (the overlay
    /// closes itself on the pick).
    func openFridayHarbor(_ app: XCUIApplication) {
        openSearch(app, "friday")
        pickSearchResult(app, app.staticTexts["Friday Harbor"].firstMatch)
        XCTAssert(app.staticTexts["Today"].appears(within: 5))
    }

    /// Tap the line under the strip and wait for its sheet, for tests that use the sheet as setup.
    /// On CI the first tap can synthesize and leave the screen unchanged, and a second tap opens
    /// the sheet (main run 48321916408). Where the first tap is lost is not yet known, so the
    /// tests of the tap itself make one: `AlertLineUITests` Rest and reopen-after-Save.
    func openAlertSheet(_ app: XCUIApplication) {
        let line = app.descendants(matching: .any)["alert-line"].firstMatch
        let sheet = app.descendants(matching: .any)["alert-sheet"].firstMatch
        XCTAssert(line.appears(within: 5))
        line.tap()
        if sheet.appears(within: 5) { return }
        if line.isHittable {
            XCTContext.runActivity(named: "Retry the alert-line tap") { _ in line.tap() }
        }
        XCTAssert(sheet.appears(within: 5), "tapping the alert line did not open the sheet")
    }

    /// "Something is on this strip", for `inkFraction` of `timeline-strip`.
    /// Measured on iPhone 17:
    ///
    ///     blank (centerline, riding dot, ft axis)   0.008
    ///     Friday Harbor tide, today                 0.035   ← the lowest drawn strip
    ///     Malibu Rapids derived gate                0.042
    ///     Sechelt Rapids online gate                0.045
    ///
    /// The blank strip's ink is all SwiftUI overlay, drawn ON TOP of the canvas.
    /// A tide fills only below chart datum, so a tide day is mostly its line.
    /// 0.017 sits at the geometric middle of the 4.3× gap, ~2× either side.
    /// A strip paged to another week reads far higher (0.57 to 0.59) and never
    /// sets the low end.
    static let drawnStripInk = 0.017

    /// The share of an element's pixels that differ from its most common
    /// colour — "is anything drawn here". See `drawnStripInk` for the strip's
    /// measured values.
    func inkFraction(_ element: XCUIElement) -> Double {
        guard let cg = element.screenshot().image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var counts: [UInt32: Int] = [:]
        for i in stride(from: 0, to: px.count, by: 4) {
            counts[UInt32(px[i]) << 16 | UInt32(px[i + 1]) << 8 | UInt32(px[i + 2]), default: 0] += 1
        }
        guard let bg = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
        let r = Int(bg >> 16), g = Int((bg >> 8) & 0xFF), b = Int(bg & 0xFF)
        var ink = 0
        for i in stride(from: 0, to: px.count, by: 4)
        where max(abs(Int(px[i]) - r), abs(Int(px[i + 1]) - g), abs(Int(px[i + 2]) - b)) > 24 {
            ink += 1
        }
        return Double(ink) / Double(w * h)
    }

    /// The luminance band the app's dark basemap (`BASEMAP_STYLE_URL`) draws
    /// in, land and water alike. Every pin carries a plate darker than it and a
    /// face brighter than it; roads and labels fall outside it too, which only costs room.
    static let basemapLuminance = 56...94

    /// Points from the tap to the nearest pin ink that `pinFreePoint` needs:
    /// half the hit box in `MapScreen`'s `handleTap`, plus room for icon bounds beyond the ink.
    static let pinClearance = 32

    /// The luminance of the `station-selected` disc: white at
    /// `PIN_SELECTED_DISC_OPACITY` (MapStyleBuilder) over any ground in `basemapLuminance`.
    static let selectionDiscLuminance: ClosedRange<Int> = {
        func disc(_ ground: Int) -> Double { Double(ground) + 0.18 * Double(255 - ground) }
        return Int(disc(basemapLuminance.lowerBound).rounded(.down))...Int(disc(basemapLuminance.upperBound).rounded(.up))
    }()

    /// A point on `map` far enough from every pin that a tap there misses them
    /// all. Which pins a map draws depends on the catalog and on the map's
    /// size, so no fixed offset stays empty. `map` must be centred on its
    /// selected station, as the Nearby map is on its page's own: that pin's
    /// disc drawing is how the read knows the pins have landed. Nil when no
    /// point has the room.
    func pinFreePoint(on map: XCUIElement) -> XCUICoordinate? {
        // Before the pins land, an empty-looking map reads the same twice and offers its centre.
        XCTAssert(eventually(within: 10) { pinInk(map).centreDisc },
                  "the map never drew the selection disc of the station it is centred on")
        let read = settled { pinInk(map) }
        let ink = read.cells, cols = read.cols, rows = read.rows
        guard cols > 0, rows > 0 else { return nil }
        // Chebyshev distance to the nearest ink cell, in points, by a two-pass
        // chamfer with unit weights on all eight neighbours (exact for this metric).
        var dist = ink.map { $0 ? 0 : Int.max / 2 }
        func relax(_ x: Int, _ y: Int, _ neighbours: [(Int, Int)]) {
            for (dx, dy) in neighbours {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, nx < cols, ny >= 0, ny < rows else { continue }
                dist[y * cols + x] = min(dist[y * cols + x], dist[ny * cols + nx] + 1)
            }
        }
        for y in 0..<rows { for x in 0..<cols { relax(x, y, [(-1, 0), (-1, -1), (0, -1), (1, -1)]) } }
        for y in (0..<rows).reversed() {
            for x in (0..<cols).reversed() { relax(x, y, [(1, 0), (1, 1), (0, 1), (-1, 1)]) }
        }
        var best = (x: 0, y: 0, room: -1)
        for y in 0..<rows {
            for x in 0..<cols {
                let room = min(dist[y * cols + x], x, y, cols - 1 - x, rows - 1 - y)
                if room > best.room { best = (x, y, room) }
            }
        }
        guard best.room >= Self.pinClearance else { return nil }
        return map.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: Double(best.x) + 0.5, dy: Double(best.y) + 0.5))
    }

    private struct PinInk: Equatable {
        let cells: [Bool], cols: Int, rows: Int
        /// The selection disc ringing the centre: a run of disc-bright pixels
        /// on all four sides. A label or road there brightens one or two sides at most.
        let centreDisc: Bool
    }

    /// One flag per point of `map`: whether any pixel under it falls outside
    /// `basemapLuminance`.
    private func pinInk(_ map: XCUIElement) -> PinInk {
        let frame = map.frame
        guard let cg = map.screenshot().image.cgImage, frame.width > 0, frame.height > 0
        else { return PinInk(cells: [], cols: 0, rows: 0, centreDisc: false) }
        let w = cg.width, h = cg.height
        let scale = Double(w) / frame.width
        // In landscape an element's screenshot comes back in the portrait framebuffer's orientation.
        XCTAssertEqual(Double(h) / frame.height, scale, accuracy: 0.05,
                       "the map's screenshot is \(w)×\(h) for a \(frame.size) frame")
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return PinInk(cells: [], cols: 0, rows: 0, centreDisc: false) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let cols = Int(frame.width), rows = Int(frame.height)
        var ink = [Bool](repeating: false, count: cols * rows)
        func luminance(_ x: Int, _ y: Int) -> Int {
            let i = (y * w + x) * 4
            return (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
        }
        // Far enough to pass the tallest pin, a tide gauge, and reach its disc at any zoom the Nearby map frames.
        let reach = Int(32 * scale), run = Int(3 * scale)
        let centreDisc = [(1, 0), (-1, 0), (0, 1), (0, -1)].allSatisfy { dx, dy in
            var streak = 0
            for step in 0...reach {
                let x = w / 2 + dx * step, y = h / 2 + dy * step
                guard x >= 0, x < w, y >= 0, y < h else { return false }
                streak = Self.selectionDiscLuminance.contains(luminance(x, y)) ? streak + 1 : 0
                if streak >= run { return true }
            }
            return false
        }
        for y in 0..<h {
            let row = min(Int(Double(y) / scale), rows - 1)
            for x in 0..<w where !Self.basemapLuminance.contains(luminance(x, y)) {
                ink[row * cols + min(Int(Double(x) / scale), cols - 1)] = true
            }
        }
        return PinInk(cells: ink, cols: cols, rows: rows, centreDisc: centreDisc)
    }

    /// Tap the pin at (lat, lon) on the fixed Salish camera, by mercator math.
    func tapPin(_ map: XCUIElement, _ lat: Double, _ lon: Double) {
        let world = 512.0 * pow(2.0, 7.35)  // fixed map test zoom
        func mercator(_ lat: Double, _ lon: Double) -> (x: Double, y: Double) {
            let x = (lon + 180) / 360 * world
            let phi = lat * .pi / 180
            let y = (1 - log(tan(phi) + 1 / cos(phi)) / .pi) / 2 * world
            return (x, y)
        }
        let frame = map.frame
        let c = mercator(48.35, -123.05)  // fixed map test center
        let p = mercator(lat, lon)
        let nx = (frame.midX + (p.x - c.x) - frame.minX) / frame.width
        let ny = (frame.midY + (p.y - c.y) - frame.minY) / frame.height
        map.coordinate(withNormalizedOffset: CGVector(dx: nx, dy: ny)).tap()
    }

    /// A pin tap raises the preview card, not the detail — the card is the
    /// second tap. Waits for it and taps through to the detail.
    ///
    /// Settled first: the card slides in from the bottom edge and grows once
    /// its curve resolves (`previewPanel`'s `minHeight`), and XCUITest reads
    /// the tap point before it synthesizes the event. A point read mid-move
    /// can land beside the card, on the map, whose tap handler deselects
    /// (`MapScreen.handleTap` → `onDeselect`) — the card is gone and no
    /// detail opens, which is exactly the #448 artifact. From the test's
    /// side that is indistinguishable from a landed tap that lost its route,
    /// so a bounded retap cannot help here: there is nothing left to tap.
    func tapThroughPreview(_ app: XCUIApplication) {
        let card = app.descendants(matching: .any)
            .matching(identifier: "map-preview-card").firstMatch
        XCTAssert(card.appears(within: 5), "pin tap did not raise the preview card")
        settleLayout(card)
        card.tap()
    }

    /// Tap the detail's header title: the map comes up and the detail is gone.
    /// The camera move itself is not independently assertable — no accessibility
    /// surface exposes `MLNMapView`'s live center — so this is the navigation
    /// contract; the `.id(mapFocusToken)` remount is verified by reading
    /// MapScreen.swift (#32).
    func assertTitleTapFocusesMap(_ app: XCUIApplication) {
        // Top of the detail, under the status bar clearance — should be
        // hittable the moment the header renders, no scroll needed.
        let title = app.descendants(matching: .any)["detail-title"].firstMatch
        XCTAssert(title.appears(within: 10), "detail-title missing")
        // bounded retap (see pickSearchResult); a landed tap pops the title with the detail
        let canvas = app.otherElements["map-canvas"].firstMatch
        var shown = false
        for _ in 0..<3 {
            if title.exists, title.isHittable { title.tap() }
            if canvas.appears(within: 5) { shown = true; break }
        }
        XCTAssert(shown, "the title tap did not show the map")
        XCTAssertFalse(app.otherElements["detail-header"].exists,
                       "the title tap must pop the detail, not layer the map over it")
    }

    /// Time-to-first-usable, printed into the test log. These four numbers —
    /// nearest tide port, 60-day gate, 210-day gate provisional, same gate
    /// final — are what the fast answer exists to move, so they get measured,
    /// not guessed.
    func report(_ what: String, _ from: Date) {
        print("M51 TTFU · \(what): \(String(format: "%.1f", -from.timeIntervalSinceNow)) s")
    }

    /// Drag from the very left edge — the interactive pop, not a content swipe.
    /// Anchored to the detail header's own band (near its bottom, not its
    /// screen-midpoint fraction) when a header is on screen: the header is only
    /// a third of the screen tall, and a start point
    /// close to the top of the screen — under the status bar / Dynamic
    /// Island — silently loses the touch to the system rather than the app's
    /// edge-pop gesture (verified by sweeping dy: 0.05 never pops, 0.15
    /// always does, on a 141pt-tall header). Low in the header stays clear of
    /// that zone at any Dynamic Type size. On the root list (no header, e.g.
    /// the no-op check) fall back to the same safe screen fraction.
    func edgeSwipeBack(_ app: XCUIApplication) {
        let header = app.otherElements["detail-header"].firstMatch
        let edge: XCUICoordinate
        let across: XCUICoordinate
        if header.exists {
            edge = header.coordinate(withNormalizedOffset: CGVector(dx: 0.001, dy: 0.9))
            across = header.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9))
        } else {
            edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.001, dy: 0.15))
            across = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.15))
        }
        edge.press(forDuration: 0.02, thenDragTo: across,
                   withVelocity: .default, thenHoldForDuration: 0)
    }

    /// The lead reading under the centerline. Its label carries the state and
    /// reading; its value carries the complete localized clock.
    func leadReading(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["detail-reading"].firstMatch
    }

    /// The complete localized clock under the strip's centerline.
    func scrubClock(_ app: XCUIApplication) -> String {
        let when = leadReading(app).value as? String ?? ""
        return when.components(separatedBy: " · ").last ?? when
    }

    func localizedClock(_ hour24: String) -> String {
        let input = DateFormatter()
        input.locale = Locale(identifier: "en_US_POSIX")
        input.dateFormat = "HH:mm"
        let output = DateFormatter()
        output.locale = .autoupdatingCurrent
        output.setLocalizedDateFormatFromTemplate("jm")
        return input.date(from: hour24).map { output.string(from: $0) } ?? hour24
    }

    /// A current detail — harmonic station or gate — has rendered: the lead
    /// reading over the strip and the Next max tile beside the moon. The pair
    /// is what says "this page is a live current detail" rather than a pending
    /// or honesty card, and both are anatomy every current kind shares.
    func assertCurrentDetailRendered(_ app: XCUIApplication, timeout: TimeInterval = 10) {
        XCTAssert(leadReading(app).appears(within: timeout),
                  "no lead reading on the current detail")
        // Case-insensitive: the tile's eyebrow combines a MonoLabel that
        // uppercases with an accessibility label that does not.
        XCTAssert(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label ==[c] 'Next max'")).firstMatch
            .appears(within: timeout),
                  "no Next max tile on the current detail")
    }

    /// The glass pill on the strip's chrome row, naming the stop ahead. Every
    /// scrubable detail has one; a current's names a slack, a run or a max.
    func commentaryPill(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["commentary"].firstMatch
    }

    /// On iPad the glass button can report isHittable == false while a tap
    /// at its center works. Check that tap against the chart clock.
    func assertGateCommentary(_ app: XCUIApplication) {
        let pill = commentaryPill(app)
        guard pill.appears(within: 10) else { return XCTFail("Missing gate commentary") }
        settleLayout(pill)
        // Both gate fixtures open before sunrise. The Sun tile independently
        // names the time the chart should reach.
        XCTAssertTrue(pill.label.contains("Sunrise"), pill.label)
        let sun = app.buttons["sun-card-details"].firstMatch.label
        XCTAssertTrue(sun.contains("Sunrise"), sun)
        let before = scrubClock(app)
        XCTAssertFalse(before.isEmpty)
        pill.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        settleScrub(app)
        let after = scrubClock(app)
        XCTAssertFalse(after.isEmpty)
        XCTAssertNotEqual(after, before, "Tapping the commentary did not move the gate chart")
        XCTAssertTrue(sun.contains(after), "Gate chart landed on \(after), expected \(sun)")
        returnToNow(app)
    }

    /// The schedule rows' accessibility labels — NOT every "HH:mm" label on
    /// screen, which also picks up the chart annotations. Callers need the
    /// schedule scoped out of the whole hierarchy, see below.
    ///
    /// Scoping matters on iPad and only on iPad. The split-view sidebar renders
    /// live station cards with the reading on the card's right, so they emit
    /// `X.X ft` strings that match the same regexes the schedule rows do. A
    /// caller that scrapes twice and diffs then blames the detail
    /// pane for a sidebar label: between two scrapes the Recents list reorders
    /// (the station just visited moves in), so a reading present in the first
    /// read is simply gone from the second. That produced two consecutive CI
    /// failures on "missing" values of 4.6 ft and 4.8 ft — both sidebar
    /// readings, never in the pane at all — while the other values drifted
    /// between runs (6.7→6.6, 5.1→5.2) the way a live reading does and a tide
    /// row does not. It passes on iPhone, which has no sidebar, and passes in
    /// isolation on iPad, where the sidebar state differs.
    ///
    /// Each row is ONE element, not a container: `TimelineStrip` combines its
    /// children, so `row.staticTexts` finds nothing.
    func scheduleRows(_ app: XCUIApplication) -> [XCUIElement] {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'schedule-row-d'"))
            .allElementsBoundByIndex
            .filter(\.exists)
    }

    func scheduleRowLabels(_ app: XCUIApplication) -> [String] {
        scheduleRows(app).map(\.label)
    }

    func scheduleRowClocks(_ app: XCUIApplication) -> [String] {
        scheduleRows(app).compactMap { $0.value as? String }
    }

    /// Every substring of the schedule rows matching `pattern`. Unanchored by
    /// design: the row label is a combined string like "2.2 ft ↑ HIGH",
    /// so an anchored `^…$` — one value per element — matches nothing.
    func scheduleValues(_ app: XCUIApplication, _ pattern: String) -> Set<String> {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var found: Set<String> = []
        for label in scheduleRowLabels(app) {
            let ns = label as NSString
            for m in re.matches(in: label, range: NSRange(location: 0, length: ns.length)) {
                found.insert(ns.substring(with: m.range))
            }
        }
        return found
    }

    func save(_ app: XCUIApplication, _ name: String) {
        // The screen the app is on, not `XCUIScreen.main`: on an unfolded
        // iPhone Duo, main is the dark cover screen, and the simulator fails
        // the test when asked to capture it while inactive. The app's own
        // screenshot captures only the screen it is on.
        let window = app.windows.firstMatch.frame.size
        let shot = XCUIScreen.screens.count > 1 ? app.screenshot() : XCUIScreen.main.screenshot()
        let image = shot.image
        let pixels = { (s: CGSize) in CGSize(width: (s.width * image.scale).rounded(), height: (s.height * image.scale).rounded()) }
        guard pixels(image.size) != pixels(window) else {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: shotDir + "/" + name))
            return
        }
        // The Duo's inner screen comes back as its portrait framebuffer while the
        // app runs landscape, and a pixel short each way of the window's own size,
        // which is the size App Store Connect takes. Redraw it upright at that size.
        // ponytail: clockwise, which is what the walk's pinned `.portrait` produces;
        // a walk pinning a landscape orientation may need the other direction.
        let rotate = (image.size.width > image.size.height) != (window.width > window.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let png = UIGraphicsImageRenderer(size: window, format: format).pngData { context in
            let cg = context.cgContext
            if rotate {
                cg.translateBy(x: window.width, y: 0)
                cg.rotate(by: .pi / 2)
            }
            let drawn = rotate ? CGSize(width: window.height, height: window.width) : window
            image.draw(in: CGRect(origin: .zero, size: drawn))
        }
        try? png.write(to: URL(fileURLWithPath: shotDir + "/" + name))
    }

    /// `XCUIElement.frame` re-queries the live layout on EVERY access, so
    /// comparing two elements' `.frame` values across a reflow (a sidebar
    /// row resizing as async status text lands, a queue re-sorting mid-
    /// promotion) compares coordinates from two different layouts. That is
    /// how CI watched a Near Me reading 550pt away "share the name's line"
    /// (PR #22, a since-retired Recents-layout test).
    ///
    /// Settling ONE element and then reading its counterparts live is the same
    /// bug with an extra step — the reflow lands in the gap between the settle
    /// and the next read, which is how that same test failed again on a
    /// 3pt shift when the row's gap is only 2pt (PR #25). So read EVERY frame
    /// a comparison needs inside this closure: it re-reads them all together
    /// until two consecutive passes agree, and hands back that ONE layout.
    /// Never re-read `.frame` after this.
    func settled<T: Equatable>(_ read: () -> T) -> T {
        var snapshot = read()
        for _ in 0..<20 {
            usleep(250_000)
            let again = read()
            if again == snapshot { break }
            snapshot = again
        }
        return snapshot
    }

    /// A transition — a push, a pop, a rotation, a swipe's deceleration — ends
    /// with no accessibility signal of any kind, so settle a frame the
    /// transition actually moves and carry on from there. Two consecutive
    /// agreeing reads (`settled`) is the animation having stopped.
    func settleLayout(_ element: XCUIElement) { _ = settled { element.frame } }

    /// Step the graphical DatePicker one month and wait for it to arrive.
    ///
    /// The month header is a Button labelled "Month" whose VALUE is the month
    /// on screen ("September 2026") — the only thing in the picker that says
    /// where the calendar actually is. Both months are in the tree mid-slide,
    /// so a cell query taken before the header changes can match the OUTGOING
    /// month and tap a date sliding off screen. The picker then commits the
    /// date it already had, which reads downstream as "the tap was ignored"
    /// and fails an assertion several lines later about something else.
    ///
    /// That is the hosted lane's one stable failure (#331): the same test, the
    /// same line, on unrelated branches, passing on the Mac Studio every time.
    ///
    /// The chevron tap itself can land and do nothing on a hosted runner
    /// (#816): the event is synthesized at the chevron's centre on a sheet
    /// that has been still for seconds, and the header never moves. So retap,
    /// bounded like `openSearch`. Unlike the search FAB the chevron stays
    /// hittable after a step, so a retap after a tap that merely landed late
    /// steps twice. That is why the wait is for the adjacent month by name,
    /// not for any change, and the header is read again once it has stopped
    /// changing: an overshoot fails here, with both months in the message,
    /// instead of at a day cell several lines on.
    func stepMonth(_ app: XCUIApplication, _ direction: String) {
        let header = app.buttons["Month"].firstMatch
        XCTAssert(header.appears(within: 5), "the picker has no month header")
        let chevron = app.buttons[direction].firstMatch
        XCTAssert(waitFor(chevron, "isHittable == true"),
                  "the picker's \(direction) button never became hittable")
        let before = header.value as? String ?? ""
        let after = adjacentMonth(before, direction)
        let landed = after.map { "value == '\($0)'" } ?? "value != '\(before)'"
        for _ in 0..<3 {
            chevron.tap()
            // A tap that lands just after the wait gives up is still one step.
            let moved = waitFor(header, landed, timeout: 10)
            let now = settled { header.value as? String ?? "" }
            if now == after || (after == nil && moved) { return }
            guard now == before else {
                XCTFail("\(direction) moved the picker from \(before) to \(now), not \(after ?? "the adjacent month")")
                return
            }
        }
        XCTFail("\(direction) did not move the picker off \(before)")
    }

    /// The header one step from `before`, or nil when the header does not
    /// read as the runner locale's "month year", in which case `stepMonth`
    /// settles for any change.
    private func adjacentMonth(_ before: String, _ direction: String) -> String? {
        let step: Int
        switch direction {
        case "Previous Month": step = -1
        case "Next Month": step = 1
        default: return nil
        }
        let format = DateFormatter()
        format.setLocalizedDateFormatFromTemplate("yMMMM")
        guard let month = format.date(from: before),
              let moved = Calendar.current.date(byAdding: .month, value: step, to: month)
        else { return nil }
        return format.string(from: moved)
    }

    /// Tap a day cell once the calendar has stopped moving under it. Hittable,
    /// not merely existing: a cell mid-slide exists at a frame it is about to
    /// leave, and the tap lands where it used to be.
    func tapDay(_ cell: XCUIElement) {
        XCTAssert(waitFor(cell, "exists == true AND isHittable == true", timeout: 10),
                  "the day cell never came to rest")
        cell.tap()
    }

    /// The strip parked. A scrub's time lands in two steps — the scroll
    /// decelerates, then the magnet snaps to the nearest stop and writes
    /// `scrubTime` when ITS animation ends (TimelineStrip's scroll
    /// coordinator) — and neither step exposes an element to wait on. The
    /// centerline reading moves with every frame of both, so settling it
    /// settles them.
    func settleScrub(_ app: XCUIApplication) { _ = settled { scrubClock(app) } }

    /// ChsAmberCard's action renders as a `.plain` Button whose label is an
    /// HStack; whether XCUI surfaces it as a button or a static text has
    /// differed by card, so try both rather than guess.
    func tapAmberAction(_ app: XCUIApplication, _ label: String) {
        let button = app.buttons[label].firstMatch
        if button.exists { button.tap(); return }
        let text = app.staticTexts[label].firstMatch
        XCTAssert(text.appears(within: 5), "amber action \"\(label)\" is not on screen")
        text.tap()
    }
}

/// The pinned world both screenshot walks shoot in — one day, one location
/// fix, one set of favorites — so a re-run writes the same frames. Carries no
/// tests of its own; the walks below it are the generators, each gated on
/// SLACKWATER_SHOTS so a routine suite run skips them.
class ShotWalk: ScreenshotTestCase {
    /// The day every detail is scrubbed on: a full moon (2026-09-26), so the
    /// night sky has a moon in it and the spring range is at its widest.
    let day = DateComponents(year: 2026, month: 9, day: 26)
    /// The instant the app clock is pinned to: 09:41 Pacific on `day`, the
    /// time the status-bar override shows. An absolute `-nowEpoch`, never a
    /// `-nowOffsetDays` shift off the host clock — the shift is `N * 86_400`
    /// applied to whatever time the run happens to start, so the readings a
    /// frame takes at `now` (every card in the nearby list) come out
    /// different on every run, and a run across a DST boundary lands on a
    /// different wall clock as well. The schedule still says Today: `today`
    /// reads the app clock like everything else.
    let shotEpoch = "1790440860"
    /// Friday Harbor — the located list is shot from here: all-NOAA
    /// neighbours, so every Near Me reading lands without a fit.
    let fix = ["-fixLat", "48.545", "-fixLon", "-123.013"]
    /// Pacific Daylight Time, which every station these walks open keeps.
    let shotZone = "-07:00"
    /// Port Townsend and Deception Pass, starred so the list has a Favorites
    /// group between My Location and Near Me. A walk with less room on screen
    /// overrides it.
    var seededFavorites = "noaa/9444900,current:noaa/PUG1701"

    func skipUnlessShooting() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SLACKWATER_SHOTS"] == nil,
                      "generator — run scripts/screenshots.sh")
    }

    /// `epoch` and `instant` move one frame off the walk's day, for a
    /// moment the pinned day doesn't have; `instant` is a full ISO 8601
    /// time and takes the place of `time`.
    func launchShots(_ extra: [String] = [], scrubTo time: String? = nil,
                     epoch: String? = nil, instant: String? = nil) -> XCUIApplication {
        var args = ["-seedLocationAsk", "-seedTour", "-resetRecents", "-noCloudSync",
                    "-resetUnits", "-resetComfortCurrent", "-resetSkyBodies", "-resetSeriesFilter",
                    "-seedFavorites", seededFavorites,
                    "-nowEpoch", epoch ?? shotEpoch] + fix + extra
        if let instant {
            args += ["-scrubInstant", instant]
        } else if let time {
            args += ["-scrubInstant", String(format: "%04d-%02d-%02dT%@:00%@",
                                             day.year!, day.month!, day.day!, time, shotZone)]
        }
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        // -openMap replaces the list with the map.
        let first = extra.contains("-openMap")
            ? app.otherElements["map-canvas"].firstMatch : stationList(app)
        XCTAssert(first.appears(within: 20), "app did not reach its first screen")
        // The list existing is not the list being ready: every nearby reading
        // lands on its own and reflows the rows behind it, and on a 13-inch
        // iPad that goes on for tens of seconds after `station-list` appears.
        // A tap taken during it is silently dropped — three FAB taps in a row
        // opened nothing there — so wait for the readings to stop arriving
        // before handing the app back.
        if !extra.contains("-openMap") { _ = settled { app.staticTexts.count } }
        return app
    }

    /// The scrubbed detail has parked on `clock` and its lead has stopped
    /// rewriting itself.
    func settleScrub(_ app: XCUIApplication, at clock: String) {
        XCTAssert(leadReading(app).appears(within: 10), "no lead reading")
        XCTAssert(waitFor(leadReading(app), "value CONTAINS '\(clock)'"),
                  "detail did not scrub to \(clock): \(leadReading(app).label)")
        _ = settled { scrubClock(app) }
    }
}

/// How much slower this machine is than the one the waits were written on.
///
/// Every timeout in this target was picked on the Mac Studio. A hosted CI
/// runner measured 1.9–2.5× slower, and a five-second wait with seconds of
/// slack there has none here: three runs of identical code failed three
/// DIFFERENT tests, each on an early wait rather than at the end of a long one
/// (#331). Nothing was wrong with those four waits in particular — the whole
/// suite sits at the edge, so tuning the ones that lost would only move the
/// failure. CI passes TEST_RUNNER_SLACKWATER_PERF_SCALE (the same knob the
/// unit-test wall-clock budgets read); `scripts/test.sh` defaults it to 2,
/// because several worktrees' runs overlap on this Mac and the same tests
/// measured ~2× slower under overlap. A bare `xcodebuild` runs at 1×.
private let uiWaitScale = Double(ProcessInfo.processInfo.environment["SLACKWATER_PERF_SCALE"] ?? "1") ?? 1

/// Widening is free where it matters: a wait that is met returns when it is
/// met, so a passing run costs nothing whatever this returns. Only a genuine
/// failure pays, which is why the scale is capped as an ADDITION rather than
/// applied flat — the short race waits get their full multiple (5 s → 20 s at
/// 4×), while the five- and eight-minute CHS fit waits, already sized with
/// slack for real download-and-fit work, gain a minute instead of becoming a
/// twenty-minute hang.
private func scaled(_ timeout: TimeInterval) -> TimeInterval {
    min(timeout * uiWaitScale, timeout + 60)
}

@MainActor extension XCUIElement {
    /// `waitForExistence`, on this machine's clock. See `uiWaitScale`.
    @discardableResult
    func appears(within timeout: TimeInterval) -> Bool {
        waitForExistence(timeout: scaled(timeout))
    }

    /// `waitForNonExistence`, on this machine's clock. See `uiWaitScale`.
    @discardableResult
    func disappears(within timeout: TimeInterval) -> Bool {
        waitForNonExistence(timeout: scaled(timeout))
    }
}
