import XCTest

final class AddSubscriptionLifetimeTests: XCTestCase {
    @MainActor
    func testBillingDayChangePreservesDraftAndNextPresentationStartsFresh() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let add = app.buttons["Добавить подписку"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let manual = app.buttons["Добавить вручную"]
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        manual.tap()

        let title = app.textFields["Название"]
        let amount = app.textFields["Сумма"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Lifetime QA")
        amount.tap()
        amount.typeText("123")

        let nextChargeControls = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Дата списания, ")
        )
        XCTAssertEqual(nextChargeControls.count, 1)
        let nextCharge = nextChargeControls.element
        XCTAssertTrue(nextCharge.waitForExistence(timeout: 5))

        // Derive a different, known civil day in the displayed month, rather
        // than assuming a device clock or hard-coding the default billing day.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        let initialLabel = nextCharge.label
        let initialText = String(initialLabel.dropFirst("Дата списания, ".count))
        let initialDate = try XCTUnwrap(formatter.date(from: initialText))
        var chosenComponents = calendar.dateComponents([.year, .month, .day], from: initialDate)
        let chosenDay = chosenComponents.day == 15 ? 16 : 15
        chosenComponents.day = chosenDay
        let chosenDate = try XCTUnwrap(calendar.date(from: chosenComponents))
        let expectedLabel = "Дата списания, " + formatter.string(from: chosenDate)

        nextCharge.tap()
        let done = app.buttons["Готово"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        // Only the active native picker can supply a selectable day. Persisted
        // subscription rows behind the sheets may contain the same date text.
        XCTAssertEqual(app.datePickers.count, 1)
        let dayControls = app.datePickers.element.buttons.matching(
            NSPredicate(format: "label MATCHES %@", ".*, \(chosenDay) .*" )
        )
        XCTAssertEqual(dayControls.count, 1)
        let day = dayControls.element
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap() // The normal picker flow dismisses after selection.
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))

        XCTAssertEqual(title.value as? String, "Lifetime QA")
        XCTAssertEqual(amount.value as? String, "123")
        XCTAssertEqual(nextCharge.label, expectedLabel)
        XCTAssertNotEqual(nextCharge.label, initialLabel)
        XCTAssertTrue(app.buttons["Сохранить"].isEnabled)

        // Dismiss the unsaved presentation through the native sheet gesture.
        let navigationBar = app.navigationBars["Добавить вручную"]
        navigationBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)
            ))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        manual.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Название")
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        XCTAssertEqual(amount.placeholderValue, "0,00")
        XCTAssertEqual(amount.value as? String, amount.placeholderValue)
        XCTAssertFalse(app.buttons["Сохранить"].isEnabled)
        amount.tap()
        amount.typeText("456")
        XCTAssertEqual(amount.value as? String, "456")

        // Leave no saved subscription or unsaved presentation behind.
        navigationBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)
            ))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }
}

final class TierCarouselGeometryTests: XCTestCase {
    @MainActor
    func testRussianMubiCarouselMatchesTallestCardAndKeepsSelectionStable() throws {
        let app = openForm(provider: "MUBI", language: "ru", region: "RU")
        let monthly = tier("Ежемесячно", in: app)
        let annual = tier("Ежегодно", in: app)
        XCTAssertTrue(monthly.waitForExistence(timeout: 5))
        XCTAssertTrue(annual.waitForExistence(timeout: 5))
        assertAligned(monthly, annual, name: "MUBI RU default")
        let initialHeight = annual.frame.height
        capture("mubi-ru-default")

        annual.tap()
        XCTAssertTrue(annual.isSelected)
        XCTAssertFalse(monthly.isSelected)
        assertAligned(monthly, annual, name: "MUBI RU annual selected")
        XCTAssertEqual(annual.frame.height, initialHeight, accuracy: 0.5)
        capture("mubi-ru-annual-selected")
    }

    @MainActor
    func testEnglishCopilotCarouselScrollsWithAlignedCards() {
        let app = openForm(provider: "GitHub Copilot", language: "en", region: "US")
        let monthly = tier("Pro", in: app)
        let annual = tier("Pro (annual)", in: app)
        let plus = tier("Pro+", in: app)
        XCTAssertTrue(monthly.waitForExistence(timeout: 5))
        XCTAssertTrue(annual.waitForExistence(timeout: 5))
        assertAligned(monthly, annual, name: "Copilot EN default")
        capture("copilot-en-default")

        let start = annual.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        let end = monthly.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        XCTAssertTrue(plus.isHittable)
        let business = tier("Business", in: app)
        XCTAssertTrue(business.isHittable)
        assertAligned(plus, business, name: "Copilot EN after scrolling")
        capture("copilot-en-scrolled")
    }

    @MainActor
    func testAccessibilityMubiUsesIndependentCardHeights() {
        let app = openForm(provider: "MUBI", language: "ru", region: "RU", accessibility: true)
        let monthly = tier("Ежемесячно", in: app)
        let annual = tier("Ежегодно", in: app)
        XCTAssertTrue(monthly.waitForExistence(timeout: 5))
        XCTAssertTrue(annual.waitForExistence(timeout: 5))
        let monthlyFrame = monthly.frame
        let annualFrame = annual.frame
        print("MUBI RU AX2 frames: monthly \(monthlyFrame), annual \(annualFrame)")
        XCTAssertEqual(monthlyFrame.minX, annualFrame.minX, accuracy: 0.5)
        XCTAssertEqual(monthlyFrame.width, annualFrame.width, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(annualFrame.minY, monthlyFrame.maxY)
        XCTAssertGreaterThan(annualFrame.height, monthlyFrame.height + 0.5)
        capture("mubi-ru-ax2")
    }

    @MainActor
    private func openForm(
        provider: String,
        language: String,
        region: String,
        accessibility: Bool = false
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--subscriptions-scenario", "--subscriptions-light",
            "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language)_\(region)",
            "-UIPreferredContentSizeCategoryName",
            accessibility ? "UICTContentSizeCategoryAccessibilityL" : "UICTContentSizeCategoryL"
        ]
        app.launch()

        let add = app.buttons[language == "ru" ? "Добавить подписку" : "Add Subscription"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let prompt = language == "ru" ? "Поиск сервисов" : "Search services"
        let search = app.searchFields[prompt]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(provider)
        let result = app.buttons.containing(.staticText, identifier: provider).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        return app
    }

    @MainActor
    private func tier(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")
        ).firstMatch
    }

    @MainActor
    private func assertAligned(_ leading: XCUIElement, _ trailing: XCUIElement, name: String) {
        let first = leading.frame
        let second = trailing.frame
        print("\(name) frames: \(first), \(second)")
        XCTAssertGreaterThan(first.height, 0)
        XCTAssertEqual(first.height, second.height, accuracy: 0.5)
        XCTAssertEqual(first.minY, second.minY, accuracy: 0.5)
        XCTAssertLessThanOrEqual(first.maxX, second.minX)
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
