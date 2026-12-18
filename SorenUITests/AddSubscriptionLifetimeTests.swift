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

final class CustomServiceTemplateTests: XCTestCase {
    private struct Entry {
        let id: String
        let russian: String
        let english: String
        let russianAlias: String
        let englishAlias: String
        let russianCategory: String
        let englishCategory: String
    }

    private let entries = [
        Entry(id: "vpn", russian: "Свой VPN", english: "Custom VPN", russianAlias: "впн",
              englishAlias: "vpn", russianCategory: "VPN и безопасность", englishCategory: "VPN & Security"),
        Entry(id: "video", russian: "Свой стриминг", english: "Custom Streaming", russianAlias: "стриминг",
              englishAlias: "streaming", russianCategory: "Видео", englishCategory: "Video"),
        Entry(id: "aiTools", russian: "Свой AI-сервис", english: "Custom AI Service", russianAlias: "ии",
              englishAlias: "ai", russianCategory: "AI-инструменты", englishCategory: "AI Tools"),
        Entry(id: "creators", russian: "Свой донат-сервис", english: "Custom Donation Service", russianAlias: "донат",
              englishAlias: "donation", russianCategory: "Креаторы и донаты", englishCategory: "Creators & Donations")
    ]

    @MainActor
    func testRussianTemplateSearchAndInitialCategories() {
        verifyPicker(russian: true)
    }

    @MainActor
    func testEnglishTemplateSearchAndInitialCategories() {
        verifyPicker(russian: false)
    }

    @MainActor
    func testNativeTemplateAppearanceMatrix() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let screenWidth = XCUIScreen.main.screenshot().image.cgImage?.width ?? 0
        let isNarrow = screenWidth == 750
        for russian in [true, false] {
            let language = russian ? "ru" : "en"
            let light = russian == isNarrow
            for ax2 in [false, true] {
                app.launchArguments = [
                    "--subscriptions-scenario", light ? "--subscriptions-light" : "--subscriptions-dark",
                    "-AppleLanguages", "(\(language))", "-AppleLocale", russian ? "ru_RU" : "en_US",
                    "-UIPreferredContentSizeCategoryName",
                    ax2 ? "UICTContentSizeCategoryAccessibilityL" : "UICTContentSizeCategoryL"
                ]
                app.launch()
                openPicker(app, russian: russian)
                let search = searchField(app, russian: russian)
                for entry in entries {
                    replaceQuery(search, with: entry.english)
                    let row = app.buttons["add.customService.\(entry.id)"]
                    XCTAssertTrue(row.waitForExistence(timeout: 5))
                    XCTAssertEqual(row.label, russian ? entry.russian : entry.english)
                    XCTAssertGreaterThanOrEqual(row.frame.height, 56)
                    if !row.isHittable { app.swipeUp() }
                    XCTAssertTrue(row.isHittable)
                    let device = isNarrow ? "375" : "402"
                    let appearance = light ? "light" : "dark"
                    let size = ax2 ? "ax2" : "standard"
                    capture("native-\(device)-\(language)-\(appearance)-\(size)-\(entry.id)")
                }
                app.terminate()
            }
        }
    }

    @MainActor
    private func verifyPicker(russian: Bool) {
        continueAfterFailure = false
        let app = launch(russian: russian, scenario: true)
        openPicker(app, russian: russian)
        let search = searchField(app, russian: russian)
        let manual = russian ? "Добавить вручную" : "Add Manually"
        let title = russian ? "Название" : "Name"
        let save = russian ? "Сохранить" : "Save"

        for entry in entries {
            let category = russian ? entry.russianCategory : entry.englishCategory
            let row = app.buttons["add.customService.\(entry.id)"]
            replaceQuery(search, with: entry.russianAlias)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            replaceQuery(search, with: entry.englishAlias)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            replaceQuery(search, with: russian ? entry.english : entry.russian)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            replaceQuery(search, with: russian ? entry.russian : entry.english)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.label, russian ? entry.russian : entry.english)
            XCTAssertTrue(app.staticTexts[category].exists)
            capture("template-\(entry.id)-\(russian ? "ru" : "en")")
            row.tap()

            XCTAssertTrue(app.navigationBars[manual].waitForExistence(timeout: 5))
            let titleField = app.textFields[title]
            XCTAssertTrue(titleField.waitForExistence(timeout: 5))
            XCTAssertEqual(titleField.placeholderValue, title)
            let titleValue = titleField.value as? String
            XCTAssertTrue(titleValue == nil || titleValue == "" || titleValue == title)
            // Stable accessibility identifier, independent of the localized label.
            let amount = app.textFields["Сумма"]
            XCTAssertTrue(amount.waitForExistence(timeout: 5))
            let amountPlaceholder = russian ? "0,00" : "0.00"
            XCTAssertEqual(amount.placeholderValue, amountPlaceholder)
            let amountValue = amount.value as? String
            XCTAssertTrue(amountValue == nil || amountValue == "" || amountValue == amountPlaceholder)
            XCTAssertFalse(app.buttons[save].isEnabled)
            let categoryPicker = control(named: russian ? "Категория" : "Category", value: category, in: app)
            if !categoryPicker.isHittable { app.swipeUp() }
            XCTAssertTrue(categoryPicker.exists)
            if entry.id == "video" {
                categoryPicker.tap()
                XCTAssertTrue(app.buttons[russian ? "Музыка" : "Music"].waitForExistence(timeout: 5))
                capture("streaming-category-picker")
                app.buttons[russian ? "Музыка" : "Music"].tap()
            }
            capture("manual-form-\(entry.id)")
            app.navigationBars[manual].buttons.firstMatch.tap()
            XCTAssertTrue(search.waitForExistence(timeout: 5))
        }

        replaceQuery(search, with: "zzq-no-provider")
        XCTAssertTrue(app.buttons[manual].exists)
        for entry in entries {
            XCTAssertFalse(app.buttons["add.customService.\(entry.id)"].exists)
        }
        replaceQuery(search, with: "GitHub Copilot")
        let provider = app.buttons.containing(.staticText, identifier: "GitHub Copilot").firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        capture("commercial-provider-search")
        provider.tap()
        let annual = russian ? "Pro (год)" : "Pro (annual)"
        let tier = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", annual)).firstMatch
        XCTAssertTrue(tier.waitForExistence(timeout: 5))
        tier.tap()
        XCTAssertTrue(tier.isSelected)
    }

    @MainActor
    func testCustomSubscriptionsPersistIndependentlyAndCanBeEdited() {
        continueAfterFailure = false
        // Launch without a DEBUG scenario so relaunch reads the normal Simulator store.
        let app = launch(russian: false, scenario: false)
        let suffix = UUID().uuidString.prefix(6)
        let first = "Custom home \(suffix)"
        let second = "Custom travel \(suffix)"
        let cancelled = "Custom cancelled \(suffix)"
        fillVPN(app, title: cancelled, amount: "789")
        app.navigationBars["Add Manually"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)
            ))
        XCTAssertTrue(app.navigationBars["Add Manually"].waitForNonExistence(timeout: 5))
        createVPN(app, title: first, amount: "123")
        createVPN(app, title: second, amount: "456")

        app.terminate()
        app.launch()
        app.buttons["Subscriptions"].firstMatch.tap()
        let librarySearch = app.searchFields["Search subscriptions"]
        XCTAssertTrue(librarySearch.waitForExistence(timeout: 5))
        replaceQuery(librarySearch, with: String(suffix))
        let firstRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", first)).firstMatch
        let secondRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", second)).firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5))
        XCTAssertTrue(secondRow.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", cancelled)).firstMatch.exists)
        XCTAssertTrue(firstRow.label.contains("123"))
        XCTAssertTrue(secondRow.label.contains("456"))
        capture("saved-custom-library")
        firstRow.tap()
        XCTAssertTrue(app.navigationBars[first].waitForExistence(timeout: 5))
        capture("saved-custom-details")
        let edit = app.buttons["Edit"].firstMatch
        if !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let category = control(named: "Category", value: "VPN & Security", in: app)
        if !category.isHittable { app.swipeUp() }
        XCTAssertTrue(category.exists)
        capture("saved-custom-edit")
        category.tap()
        app.buttons["Music"].tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Music"].waitForExistence(timeout: 5))
        let detailsBar = app.navigationBars[first]
        detailsBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)
            ))
        XCTAssertTrue(secondRow.waitForExistence(timeout: 5))
        secondRow.tap()
        XCTAssertTrue(app.staticTexts["VPN & Security"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func createVPN(_ app: XCUIApplication, title: String, amount: String) {
        fillVPN(app, title: title, amount: amount)
        let save = app.buttons["Save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let warningAcknowledgment = app.alerts.buttons["OK"]
        if warningAcknowledgment.waitForExistence(timeout: 2) { warningAcknowledgment.tap() }
        // The root action becomes hittable when the saved form has dismissed.
        let add = app.buttons["Add Subscription"].firstMatch
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 8))
    }

    @MainActor
    private func fillVPN(_ app: XCUIApplication, title: String, amount: String) {
        openPicker(app, russian: false)
        replaceQuery(searchField(app, russian: false), with: "Custom VPN")
        let row = app.buttons["add.customService.vpn"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let titleField = app.textFields["Name"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        titleField.typeText(title)
        let amountField = app.textFields["Сумма"]
        amountField.tap()
        amountField.typeText(amount)
        XCTAssertTrue(app.buttons["Save"].isEnabled)
    }

    @MainActor
    private func launch(russian: Bool, scenario: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        let language = russian ? "ru" : "en"
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", russian ? "ru_RU" : "en_US"]
        if scenario {
            app.launchArguments += ["--subscriptions-scenario", "--subscriptions-light"]
        }
        app.launch()
        return app
    }

    @MainActor
    private func openPicker(_ app: XCUIApplication, russian: Bool) {
        let add = app.buttons[russian ? "Добавить подписку" : "Add Subscription"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
    }

    @MainActor
    private func searchField(_ app: XCUIApplication, russian: Bool) -> XCUIElement {
        let search = app.searchFields[russian ? "Поиск сервисов" : "Search services"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        return search
    }

    @MainActor
    private func replaceQuery(_ field: XCUIElement, with query: String) {
        field.tap()
        if let value = field.value as? String, value != field.placeholderValue, !value.isEmpty {
            let clear = field.buttons.matching(NSPredicate(
                format: "label == %@ OR label == %@", "Clear text", "Очистить текст"
            )).firstMatch
            XCTAssertTrue(clear.waitForExistence(timeout: 5))
            clear.tap()
            let clearedValue = field.value as? String
            XCTAssertTrue(clearedValue == nil || clearedValue == "" || clearedValue == field.placeholderValue)
        }
        field.typeText(query)
        XCTAssertEqual(field.value as? String, query)
    }

    @MainActor
    private func control(named name: String, value: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "(label == %@ AND value == %@) OR (label BEGINSWITH %@ AND label CONTAINS %@)",
            name, value, name + ",", value
        )).firstMatch
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
