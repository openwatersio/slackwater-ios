// Slackwater — GPL v3. The Print Table and Add to Calendar row at the end of the schedule card, and the sheets it opens (docs/detail.md §8.6).
import XCTest

final class PrintableTablesUITests: ScreenshotTestCase {
    private func row(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["printable-tables-row"].firstMatch
    }

    private func openSheet(_ app: XCUIApplication) {
        let row = row(app)
        XCTAssert(row.appears(within: 10), "no Print Table action on the detail")
        scrollTo(row, in: app)
        row.tap()
    }

    /// The share button is enabled once the page for the switch's position is built.
    private func waitForPage(_ app: XCUIApplication) -> XCUIElement {
        let share = app.buttons["printable-share"].firstMatch
        XCTAssert(share.appears(within: 10), "the printable sheet has no share button")
        XCTAssert(waitFor(share, "isEnabled == true", timeout: 30), "the page was never built")
        return share
    }

    /// A share-sheet action, wherever iOS puts it (a cell in the action list or a button).
    private func shareAction(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)",
                        label, XCUIElement.ElementType.cell.rawValue,
                        XCUIElement.ElementType.button.rawValue)).firstMatch
    }

    private func calendarAction(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["add-to-calendar-row"].firstMatch
    }

    /// One line, Print Table at the leading edge and Add to Calendar at the trailing.
    func testPrintTableAndAddToCalendarShareTheLastLine() {
        let app = launch("-locDenied")
        openFridayHarbor(app)
        let print = row(app), calendar = calendarAction(app)
        XCTAssert(print.appears(within: 10), "no Print Table action on the detail")
        scrollTo(calendar, in: app)
        XCTAssert(calendar.exists, "no Add to Calendar action on the detail")
        XCTAssertEqual(print.label, "Print Table")
        XCTAssertEqual(print.value as? String, "Premium", "the sparkle must be spoken as Premium after the action")
        XCTAssertEqual(print.frame.midY, calendar.frame.midY, accuracy: 1, "the two actions are not on one line")
        XCTAssertLessThan(print.frame.maxX, calendar.frame.minX)
        save(app, "schedule-actions.png")
    }

    /// German labels at the largest text size cannot share a line on a phone;
    /// the row stacks them rather than truncating either.
    func testTheActionsStackWhenTheyDoNotFit() {
        let app = launch("-locDenied", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                         "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL")
        // The link, not search: `openSearch` finds the button by its English label.
        openDeepLink(URL(string: "slackwater://station/noaa%2F9449880")!)
        XCTAssert(app.buttons["detail-back"].firstMatch.appears(within: 20), "the link did not open Friday Harbor")
        let print = row(app), calendar = calendarAction(app)
        XCTAssert(print.appears(within: 10), "no Print Table action on the detail")
        scrollTo(calendar, in: app)
        XCTAssert(calendar.exists, "no Add to Calendar action on the detail")
        XCTAssertGreaterThanOrEqual(calendar.frame.minY, print.frame.maxY - 1, "the actions overlap or share a cramped line")
        XCTAssertEqual(calendar.label, "Zum Kalender hinzufügen")
        save(app, "schedule-actions-de-ax5.png")
    }

    /// The viewed place is listed first even when it is not a favourite.
    func testAddToCalendarListsThePlaceBeingViewed() {
        let seattle = "noaa/9447130"
        let app = launch("-locDenied", "-resetCalendars", "-seedFavorites", seattle)
        openFridayHarbor(app)
        let calendar = calendarAction(app)
        XCTAssert(calendar.appears(within: 10), "no Add to Calendar action on the detail")
        scrollTo(calendar, in: app)
        calendar.tap()
        XCTAssert(app.navigationBars["Add to Calendar"].appears(within: 5), "the calendars sheet did not open")
        let switches = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-station-'"))
        XCTAssert(switches.firstMatch.appears(within: 5), "the calendars list is empty")
        XCTAssertEqual(switches.firstMatch.identifier, "calendar-station-noaa/9449880",
                       "Friday Harbor, the place being viewed, is not first")
        XCTAssertEqual(switches.count, 2, "the list should hold Friday Harbor and the Seattle favourite, once each")
        XCTAssert(app.switches["calendar-station-\(seattle)"].exists, "the favourite left the list")
        XCTAssertFalse(app.staticTexts["calendar-empty"].exists, "the no-favourites hint shows beside the place")
        save(app, "add-to-calendar.png")
        app.navigationBars["Add to Calendar"].buttons["Done"].tap()
        XCTAssert(calendar.appears(within: 5), "Done did not return to the detail")
    }

    func testAFreeUserGetsThePremiumSheet() {
        let app = launch("-locDenied")
        openFridayHarbor(app)
        openSheet(app)
        XCTAssert(app.navigationBars["Slackwater Premium"].appears(within: 5))
        XCTAssertFalse(app.buttons["printable-share"].exists)
    }

    func testPremiumOpensTheWeekAndMonthAndOffersPrintAndSave() {
        let app = launch("-locDenied", "-seedPremium")
        openFridayHarbor(app)
        openSheet(app)
        _ = waitForPage(app)
        XCTAssert(app.descendants(matching: .any)["printable-preview"].appears(within: 5),
                  "the week has no preview")
        save(app, "printable-week.png")

        app.segmentedControls["printable-span"].buttons["Month"].tap()
        let share = waitForPage(app)
        XCTAssert(app.descendants(matching: .any)["printable-preview"].appears(within: 5),
                  "the month has no preview")
        // A bundled tide predicts any month, so there is nothing to say about coverage.
        XCTAssertFalse(app.staticTexts["printable-coverage"].exists)
        save(app, "printable-month.png")

        share.tap()
        XCTAssert(shareAction(app, "Print").appears(within: 10), "the share sheet offers no Print")
        XCTAssert(shareAction(app, "Save to Files").appears(within: 5),
                  "the share sheet offers no Save to Files")
        save(app, "printable-share.png")
    }

    /// The Mac's share menu has no Print, so the sheet carries its own button there.
    func testOnAMacThePrintButtonOpensThePrintPanel() {
        let app = launch("-locDenied", "-seedPremium", "-settingsPlatform", "mac")
        openFridayHarbor(app)
        openSheet(app)
        _ = waitForPage(app)
        save(app, "printable-week-mac.png")
        app.buttons["printable-print"].firstMatch.tap()
        XCTAssert(app.staticTexts["Printer"].firstMatch.appears(within: 10), "the print panel did not open")
        save(app, "printable-print-mac.png")
    }

    /// ⌘P reaches the sheet, though the chart under it holds first responder.
    func testOnAMacCommandPOpensThePrintPanel() {
        let app = launch("-locDenied", "-seedPremium", "-settingsPlatform", "mac")
        openFridayHarbor(app)
        openSheet(app)
        _ = waitForPage(app)
        app.typeKey("p", modifierFlags: .command)
        XCTAssert(app.staticTexts["Printer"].firstMatch.appears(within: 10), "⌘P did not open the print panel")
    }

    /// The header's share button is unchanged: it still sends the link, which
    /// iOS offers to copy and has nothing to print.
    func testTheDetailShareButtonStillSendsTheLink() {
        let app = launch("-locDenied", "-seedPremium")
        openFridayHarbor(app)
        let share = app.buttons["detail-share"].firstMatch
        XCTAssert(share.appears(within: 5), "no share button on the tide detail")
        share.tap()
        XCTAssert(shareAction(app, "Copy").appears(within: 10), "the header share sheet did not open")
        XCTAssertFalse(shareAction(app, "Print").exists, "the header share sheet offers Print")
        XCTAssertFalse(app.buttons["printable-share"].exists)
    }

    /// Every constituent-backed detail kind closes its schedule card on the row.
    func testTheRowClosesTheCurrentAndDerivedGateSchedules() {
        let app = launch("-locDenied", "-networkKillSwitch", "-seedTideModel", "chs-point-atkinson")
        openSearch(app, "deception")
        pickSearchResult(app, app.staticTexts["Deception Pass (Narrows)"].firstMatch)
        XCTAssert(app.staticTexts["Today"].appears(within: 5))
        XCTAssert(row(app).appears(within: 10), "no Printable tables row on the current detail")
        goBack(app)

        openSearch(app, "malibu")
        pickSearchResult(app, app.staticTexts["Malibu Rapids"].firstMatch)
        XCTAssert(app.staticTexts["Today"].appears(within: 10))
        XCTAssert(row(app).appears(within: 10), "no Printable tables row on the derived-gate detail")
    }

    /// An online gate prints only what is stored, and a month longer than the
    /// stored block says how far it goes and where to get more.
    func testAnOnlineGateMonthSaysWhatIsCovered() {
        let app = launch("-locDenied", "-seedPremium", "-networkKillSwitch", "-chsResetModels",
                         "-seedOnlineWindow", "chs-sechelt-rapids")
        openSearch(app, "skookumchuck")
        pickSearchResult(app, app.staticTexts["Sechelt Rapids"].firstMatch)
        XCTAssert(app.otherElements["timeline-strip"].appears(within: 5))
        XCTAssert(row(app).appears(within: 10), "no Print Table action on the online gate")
        scrollTo(row(app), in: app)
        XCTAssertFalse(app.buttons["add-to-calendar-row"].exists, "an online gate cannot publish a calendar")
        openSheet(app)
        _ = waitForPage(app)
        XCTAssertFalse(app.staticTexts["printable-coverage"].exists,
                       "the stored block covers the week, so the week needs no note")

        app.segmentedControls["printable-span"].buttons["Month"].tap()
        _ = waitForPage(app)
        let note = app.staticTexts["printable-coverage"].firstMatch
        XCTAssert(note.appears(within: 5), "a month past the stored block has no coverage note")
        XCTAssert(note.label.hasPrefix("Predictions available"), "note read: \(note.label)")
        XCTAssert(app.staticTexts["To print more days, close this and download more below the schedule."]
            .appears(within: 5), "the online gate's note does not say where to download more")
        save(app, "printable-online-month.png")
    }

    /// No stored block, no schedule card, and so no row.
    func testAnOnlineGateWithNothingStoredHasNoRow() {
        let app = launch("-locDenied", "-seedPremium", "-networkKillSwitch", "-chsResetModels")
        openSearch(app, "skookumchuck")
        pickSearchResult(app, app.staticTexts["Sechelt Rapids"].firstMatch)
        XCTAssert(app.descendants(matching: .any)["online-honesty-card"].firstMatch.appears(within: 10))
        XCTAssertFalse(row(app).exists, "a gate with nothing stored shows the Printable tables row")
    }
}
