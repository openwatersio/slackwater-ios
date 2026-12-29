// Slackwater — GPL v3. The watch list and Add Place, driven on a watch
// simulator (#521).
import XCTest

@MainActor final class WatchUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // Isolate favorites, recents, and downloaded models; keep the location
        // prompt and real network traffic out of these fixture tests.
        app.launchArguments = ["-resetFavorites", "-resetRecents", "-locDenied", "-noCloudSync", "-networkKillSwitch", "-chsResetModels"]
    }

    func testNoLocationShowsTheLocationCardAndPlacesStill() {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["location-card"].appears(within: 15),
                      app.debugDescription)
        _ = firstVisiblePlace()
    }

    func testTypedQueryShowsResults() {
        app.launch()
        search("port angeles")
        XCTAssertTrue(app.buttons["search-result"].firstMatch.appears(within: 10),
                      app.debugDescription)
    }

    func testQueryWithNoMatchesSaysSo() {
        app.launch()
        search("zzqqxx")
        XCTAssertTrue(app.staticTexts["search-empty"].appears(within: 10),
                      app.debugDescription)
    }

    func testSwipesStarAndUnstarAPlace() {
        app.launch()
        _ = firstVisiblePlace()
        let name = "Annapolis (US Naval Academy)"
        let first = app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS %@", name)).firstMatch
        scrollIntoView(first)
        XCTAssertTrue(first.isHittable, app.debugDescription)
        if first.frame.midY > app.frame.height * 0.65 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)),
                       withVelocity: .slow, thenHoldForDuration: 0.5)
        }

        first.swipeRight()
        tapButton("Favorite")
        let starred = app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS %@ AND label CONTAINS 'Favorites'", name))
        XCTAssertTrue(starred.firstMatch.appears(within: 5), app.debugDescription)

        starred.firstMatch.swipeLeft()
        tapButton("Unfavorite")
        // It goes back to Near Me, which outranks Recents (the phone's ListGroups).
        let unstarred = NSPredicate(format: "count == 0")
        expectation(for: unstarred, evaluatedWith: starred)
        waitForExpectations(timeout: scaled(5))
    }

    private func firstVisiblePlace() -> XCUIElement {
        let row = app.buttons["place-row"].firstMatch
        scrollIntoView(row)
        // The list has no places until the catalog is ranked.
        if row.appears(within: 5) { scrollIntoView(row) }
        XCTAssertTrue(row.exists && row.isHittable, app.debugDescription)
        return row
    }

    private func openFirstPlace(scrubbed: Bool = false) {
        let row = firstVisiblePlace()
        let toolbarButton = scrubbed ? "return-to-now" : "back-to-list"
        tap(row, until: app.buttons[toolbarButton].firstMatch)
        XCTAssertTrue(app.buttons["reading-card"].appears(within: 10), app.debugDescription)
    }

    private func openScrubbedPlace(turns: CGFloat, fixtureHours: Int) -> XCUIElement {
        let useCrown = ProcessInfo.processInfo.environment["SLACKWATER_WATCH_REAL_CROWN"] == "1"
        if !useCrown {
            app.launchArguments += ["-watchInitialScrubHours", String(fixtureHours)]
        }
        app.launch()
        openFirstPlace(scrubbed: !useCrown)
        if useCrown {
            print("Watch scrub input: XCTest Digital Crown")
            XCUIDevice.shared.rotateDigitalCrown(delta: turns)
        } else {
            print("Watch scrub input: launch fixture")
        }

        // The toolbar repeats an item's identifier on its nested elements.
        let x = app.buttons["return-to-now"].firstMatch
        XCTAssertTrue(x.appears(within: 5), app.debugDescription)
        return x
    }

    func testScrubbedPlaceShowsTheX() {
        _ = openScrubbedPlace(turns: 2, fixtureHours: 1)
    }

    func testXReturnsToNowAndThenTheList() {
        let x = openScrubbedPlace(turns: 8, fixtureHours: 48)
        x.tap()
        let list = app.buttons["back-to-list"].firstMatch
        XCTAssertTrue(list.appears(within: 5), app.debugDescription)
        list.tap()
        XCTAssertTrue(app.buttons["add-place-row"].exists || app.buttons["place-row"].firstMatch.appears(within: 5))
    }

    func testDetailSaysNotForNavigation() {
        // Just after midnight in Annapolis with four tides still to come, so
        // the disclaimer starts well below the fold.
        app.launchArguments += ["-nowEpoch", "1798264680"]
        app.launch()
        openFirstPlace()
        app.buttons["reading-card"].tap()
        XCTAssertTrue(app.buttons["close-sheet"].firstMatch.appears(within: 5), app.debugDescription)
        // The list builds this row only once it scrolls into view.
        let line = app.staticTexts["not-for-navigation"]
        scrollIntoView(line)
        XCTAssertTrue(line.exists, app.debugDescription)
        XCTAssertTrue(line.isHittable, "the disclaimer is off screen: \(line.frame)")
        snapshot("watch-not-for-navigation")
    }

    func testCardOpensTheSheet() {
        app.launch()
        openFirstPlace()
        let card = app.buttons["reading-card"]
        XCTAssertTrue(card.appears(within: 10))
        card.tap()
        XCTAssertTrue(app.buttons["close-sheet"].firstMatch.appears(within: 5), app.debugDescription)
        let favorite = app.buttons["sheet-favorite"]
        scrollIntoView(favorite)
        XCTAssertTrue(favorite.isHittable, app.debugDescription)
    }

    func testDetailOffersHandoffToPhone() {
        app.launch()
        openFirstPlace()
        app.buttons["reading-card"].tap()
        let phone = openOnPhoneInSheet()
        snapshot("watch-phone-action")
        phone.tap()
        XCTAssertTrue(app.staticTexts["To continue, open the app switcher on your iPhone and tap Slackwater."].appears(within: 5))
    }

    private func launchDownloadFixture(_ station: String, arguments: [String] = []) {
        app.launchArguments.removeAll { $0 == "-networkKillSwitch" }
        app.launchArguments += ["-chsFitOnly", station, "-chsFixture", UUID().uuidString, "-seedFavorites", station] + arguments
        app.launch()
    }

    func testCanadianDownloadAppearsAfterFitAndSurvivesRelaunch() {
        launchDownloadFixture("chs-victoria")
        let victoria = app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS 'Victoria' AND label CONTAINS 'Favorites'"))
        XCTAssertTrue(victoria.firstMatch.appears(within: 30), app.debugDescription)
        app.terminate()
        app.launchArguments = ["-locDenied", "-networkKillSwitch", "-noCloudSync"]
        app.launch()
        XCTAssertTrue(victoria.firstMatch.appears(within: 15), app.debugDescription)
        tap(victoria.firstMatch, until: app.buttons["reading-card"])
    }

    func testCanadianDownloadIgnoresUnsatisfiedLowLevelPath() {
        launchDownloadFixture("chs-victoria", arguments: ["-connectivityUnsatisfied"])
        let victoria = app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS 'Victoria' AND label CONTAINS 'Favorites'"))
        XCTAssertTrue(victoria.firstMatch.appears(within: 30), app.debugDescription)
    }

    func testActivatingWatchRetriesDeferredDownloadImmediately() {
        launchDownloadFixture("chs-victoria", arguments: ["-chsDeferOnly", "chs-victoria"])
        let victoria = app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS 'Victoria' AND label CONTAINS 'Favorites'"))
        XCTAssertTrue(victoria.firstMatch.appears(within: 30), app.debugDescription)
    }

    func testInterruptedDownloadStaysHiddenAndReportsInlineStatus() {
        launchDownloadFixture("chs-victoria", arguments: ["-chsFixtureScenario", "hold-first"])
        XCTAssertTrue(app.descendants(matching: .any)["watch-download-status"].firstMatch.appears(within: 15),
                      app.debugDescription)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            .press(forDuration: 0.2, thenDragTo:
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)),
                   withVelocity: .slow, thenHoldForDuration: 0.5)
        snapshot("watch-download-progress")
        XCTAssertFalse(app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS 'Victoria' AND label CONTAINS 'Favorites'"))
            .firstMatch.exists)
        app.terminate()
        app.launchArguments = ["-locDenied", "-noCloudSync", "-chsFitOnly", "chs-victoria", "-chsFixture", UUID().uuidString]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS 'Victoria' AND label CONTAINS 'Favorites'"))
            .firstMatch.appears(within: 30), app.debugDescription)
    }

    func testInterruptedRefinementKeepsItsUsableModel() {
        launchDownloadFixture("chs-johnstone-strait-central", arguments: ["-chsFixtureScenario", "provisional-final"])
        let johnstone = app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS 'Johnstone Strait'"))
        for _ in 0..<6 where !johnstone.firstMatch.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
            _ = johnstone.firstMatch.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(johnstone.firstMatch.appears(within: 30), app.debugDescription)
        app.terminate()
        app.launchArguments = ["-locDenied", "-noCloudSync", "-networkKillSwitch"]
        app.launch()
        for _ in 0..<6 where !johnstone.firstMatch.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
        }
        XCTAssertTrue(johnstone.firstMatch.appears(within: 15), app.debugDescription)
        XCTAssertTrue(johnstone.firstMatch.label.contains("Offline"), johnstone.firstMatch.label)
        johnstone.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        XCTAssertTrue(app.buttons["reading-card"].appears(within: 10), app.debugDescription)
        app.buttons["reading-card"].tap()
        let bound = app.staticTexts["Slack at Johnstone Strait - Central can differ from CHS's prediction by up to 35 min."]
        scrollIntoView(bound)
        XCTAssertTrue(bound.isHittable, app.debugDescription)
        snapshot("watch-provisional-offline")
    }

    func testBoundedCurrentSheetShowsLimitWithoutDownloadWording() {
        launchDownloadFixture("chs-blackney-passage")
        let blackney = app.buttons.matching(NSPredicate(
            format: "identifier == 'place-row' AND label CONTAINS 'Blackney Passage'"))
        XCTAssertTrue(blackney.firstMatch.appears(within: 60), app.debugDescription)
        scrollIntoView(blackney.firstMatch)
        tap(blackney.firstMatch, until: app.buttons["reading-card"])
        app.buttons["reading-card"].tap()
        let bound = app.staticTexts["Slack at Blackney Passage can differ from CHS's prediction by up to 45 min."]
        XCTAssertTrue(bound.appears(within: 5), app.debugDescription)
        scrollIntoView(bound)
        XCTAssertTrue(bound.isHittable, "the bound is off screen: \(bound.frame)")
        XCTAssertFalse(app.staticTexts["Additional data is required to improve accuracy"].exists,
                       app.debugDescription)
        XCTAssertFalse(app.progressIndicators.firstMatch.exists, app.debugDescription)
        snapshot("watch-bounded-limit")
    }

    func testPhoneActionInFrench() {
        checkPhoneAction(language: "fr-CA", label: "Ouvrir sur l’iPhone")
    }

    func testPhoneActionInSpanish() {
        checkPhoneAction(language: "es-ES", label: "Abrir en el iPhone")
    }

    private func checkPhoneAction(language: String, label: String) {
        app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launch()
        openFirstPlace()
        app.buttons["reading-card"].tap()
        let phone = openOnPhoneInSheet()
        XCTAssertTrue(phone.label.contains(label), phone.label)
        snapshot("watch-phone-action-\(language)")
    }

    /// The sheet's list builds a row only once it scrolls into view, and on a
    /// 40mm watch Open on iPhone starts below the fold.
    private func openOnPhoneInSheet() -> XCUIElement {
        XCTAssertTrue(app.buttons["close-sheet"].firstMatch.appears(within: 5), app.debugDescription)
        let phone = app.buttons["open-on-phone"]
        scrollIntoView(phone)
        XCTAssertTrue(phone.appears(within: 5), app.debugDescription)
        return phone
    }

    private func scrollIntoView(_ element: XCUIElement) {
        for _ in 0..<6 {
            if element.exists && element.isHittable { return }
            let above = element.exists && element.frame.midY < app.frame.midY
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.35 : 0.75))
                .press(forDuration: 0.05, thenDragTo:
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.65 : 0.35)),
                       withVelocity: .slow, thenHoldForDuration: 0.5)
        }
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func search(_ query: String) {
        let field = app.textFields["place-search-field"]
        let addPlace = app.buttons["add-place-row"]
        _ = firstVisiblePlace()
        // Add Place is the last row, below every card, and the list only
        // builds a row once it scrolls into view.
        for _ in 0..<10 where !(addPlace.exists && addPlace.isHittable) { app.swipeUp() }
        tap(addPlace, until: field)
        let done = app.buttons["Done"]
        tap(field, until: done)
        app.typeText(query)
        // The watch's text input is a sheet; nothing reaches the field until Done.
        done.tap()
    }

    private func tapButton(_ label: String) {
        let button = app.buttons[label]
        XCTAssertTrue(button.appears(within: 5), app.debugDescription)
        button.tap()
    }

    /// Taps until `destination` appears. On the watch simulator a tap on a
    /// list row right after launch is sometimes dropped: the second tap
    /// navigates where the first did not, seen in about half of fresh runs.
    /// Whether a device drops it too is a device check (#549).
    private func tap(_ element: XCUIElement, until destination: XCUIElement) {
        for _ in 0..<3 where !destination.exists {
            // A slow push can take the element away after a tap that landed.
            if element.exists { element.tap() }
            _ = destination.appears(within: 3)
        }
        XCTAssertTrue(destination.exists, app.debugDescription)
    }
}

/// The phone suite's scaling (`uiWaitScale` in ScreenshotTestCase.swift): a wait
/// grows with SLACKWATER_PERF_SCALE, by at most a minute. A wait that is met
/// returns when it is met, so only a failing test takes longer.
private func scaled(_ timeout: TimeInterval) -> TimeInterval {
    let scale = Double(ProcessInfo.processInfo.environment["SLACKWATER_PERF_SCALE"] ?? "1") ?? 1
    return min(timeout * scale, timeout + 60)
}

@MainActor private extension XCUIElement {
    func appears(within timeout: TimeInterval) -> Bool {
        waitForExistence(timeout: scaled(timeout))
    }
}
