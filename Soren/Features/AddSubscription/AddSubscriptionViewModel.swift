import Foundation

// MARK: - Add Subscription View Model

enum AddSubscriptionPricingState: Equatable {
    case noTierSelected
    case loadingUnavailable
    case verified(RegionalPlanPrice)
    case requiresReview(RegionalPlanPrice)
    case unavailable(RegionalPriceUnavailableReason)
    case userModified
}

enum AddSubscriptionPricingMarketPresentation: Equatable {
    case unitedStates
    case russia
    case other(countryCode: String)

    init(market: PricingMarket) {
        switch market.countryCode {
        case "US":
            self = .unitedStates
        case "RU":
            self = .russia
        default:
            self = .other(countryCode: market.countryCode)
        }
    }

    var displayName: LocalizedStringResource {
        switch self {
        case .unitedStates:
            "США"
        case .russia:
            "Россия"
        case .other(let countryCode):
            "Другой рынок (\(countryCode))"
        }
    }
}

struct AddSubscriptionRegionalQuotePresentation: Equatable {
    let money: Money
    let billingCycle: BillingCycle
    let verifiedAt: Date
    let sourceURL: URL

    init(price: RegionalPlanPrice) {
        self.money = price.money
        self.billingCycle = price.billingCycle
        self.verifiedAt = price.verifiedAt
        self.sourceURL = price.sourceURL
    }
}

enum AddSubscriptionPricingPresentation: Equatable {
    case noTierSelected
    case verified(AddSubscriptionRegionalQuotePresentation)
    case requiresReview(AddSubscriptionRegionalQuotePresentation)
    case unavailable(RegionalPriceUnavailableReason)
    case loaderFailure
    case userModified
}

/// Drives the full Add Subscription flow: provider picker → form → save.
/// Shared across both steps so state carries over seamlessly.
@MainActor @Observable
final class AddSubscriptionViewModel {

    // MARK: - Provider Picker State

    var searchText = ""

    private(set) var allProviders: [ProviderTemplate] = []
    private(set) var isProvidersLoaded = false

    // MARK: - Form State

    var selectedProvider: ProviderTemplate?
    var selectedTier: PlanTier?
    var title = ""
    var amountText = "" {
        didSet {
            guard oldValue != amountText else { return }
            markPricingInputAsUserModifiedIfNeeded()
            scheduleCurrencyEstimate()
        }
    }
    var currencyCode: String {
        didSet {
            guard oldValue != currencyCode else { return }
            markPricingInputAsUserModifiedIfNeeded()
            scheduleCurrencyEstimate()
        }
    }
    private(set) var reportingCurrencyCode: String
    private(set) var currencyEstimateState: CurrencyEstimateState = .hidden
    var billingCycle: BillingCycle = .monthly {
        didSet {
            if oldValue != billingCycle {
                markPricingInputAsUserModifiedIfNeeded()
            }
            if !isNextChargeDateManuallySet {
                recomputeNextChargeDay()
            }
            recomputeEndDateIfNeeded()
        }
    }
    var category: ItemCategory = .other
    var itemType: ItemType = .subscription
    private(set) var pricingMarket: PricingMarket
    private(set) var pricingState: AddSubscriptionPricingState = .noTierSelected
    private(set) var isPricingInputUserModified = false

    var startDate: CivilDate? {
        didSet {
            guard !isNextChargeDateManuallySet else { return }
            recomputeNextChargeDay()
        }
    }
    var nextChargeDate: CivilDate? {
        didSet { recomputeEndDateIfNeeded() }
    }
    private(set) var isNextChargeDateManuallySet = false

    // MARK: - Lifecycle State

    /// When true (default) the subscription renews indefinitely.
    /// When switched to false, endDate is auto-filled if the user has not yet set one manually.
    var autoRenew: Bool = true {
        didSet { recomputeEndDateIfNeeded() }
    }

    /// Proposed end date for finite subscriptions. Ignored when autoRenew is true.
    /// Auto-filled to nextChargeDate + 1 cycle when autoRenew is first set to false.
    var endDate: CivilDate?
    private(set) var dateInputError: Error?

    /// True once the user explicitly picks an end date from the sheet.
    /// Prevents billingCycle / nextChargeDate changes from silently overwriting it.
    private(set) var isEndDateManuallySet = false

    var note = ""
    var usageStatus: UsageStatus = .unknown
    /// Seeded from `UserPreferences.defaultChargeReminder` at init time.
    /// The user can override it per-subscription in the form before saving.
    var chargeReminder: ChargeReminderOption
    /// Always `.never` in the Add flow — no trialEndDate field exists here yet,
    /// so the trial reminder picker is permanently hidden (showsTrialReminder: false).
    var trialReminder: TrialReminderOption = .never
    var renewalDecisionDeadline: CivilDate? = nil {
        didSet {
            if renewalDecisionDeadline == nil { renewalDecisionReminderEnabled = false }
        }
    }
    var renewalDecisionReminderEnabled = false

    var today: CivilDate? {
        try? BillingCivilDay.civilDate(containing: currentDate(), in: timeZone())
    }

    var renewalDecisionExplanation: String? {
        guard let deadline = renewalDecisionDeadline else { return nil }
        if !autoRenew, let endDate, deadline > endDate {
            return String(localized: "renewalControl.explanation.beyondEndDate")
        }
        do {
            let zone = timeZone()
            var calendar = BillingCivilDay.calendar
            calendar.timeZone = zone
            let carrier = try BillingDatePresentation.pickerCarrier(for: deadline, in: zone)
            guard let fireDate = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: carrier) else {
                return String(localized: "renewalControl.dateConversionError")
            }
            return fireDate <= currentDate()
                ? String(localized: "renewalControl.explanation.passed")
                : String(localized: "renewalControl.explanation.personal")
        } catch {
            return String(localized: "renewalControl.dateConversionError")
        }
    }

    // MARK: - Save State

    private(set) var saveError: Error?
    private(set) var isSaving = false
    private(set) var isSaved = false
    private(set) var hasNotificationWarning = false

    var shouldDismissAfterSave: Bool { isSaved && !hasNotificationWarning }

    func acknowledgeNotificationWarning() {
        hasNotificationWarning = false
    }

    /// Localized message for the most recent save failure, mapped through
    /// ValidationErrorFormatter.  Returns nil for non-validation errors —
    /// the alert title already communicates that something went wrong.
    var saveErrorMessage: String? {
        guard let error = saveError else { return nil }
        if let ve = error as? SaveRecurringItem.ValidationError {
            return ValidationErrorFormatter.localizedMessage(for: ve)
        }
        if let validation = error as? RecurringItem.RenewalDecisionValidationError {
            return ValidationErrorFormatter.localizedMessage(for: validation)
        }
        return nil
    }

    // MARK: - Dependencies

    private let catalog: any ProviderCatalogRepository
    private let saveRecurringItem: SaveRecurringItem
    private let currencyEstimateService: CurrencyEstimateService
    private let preferences: UserPreferencesRepository
    private let regionalPricingSnapshotResult: Result<RegionalPricingSnapshot, BundledRegionalPricingLoaderError>
    private let currentDate: () -> Date
    private let timeZone: () -> TimeZone
    private var estimateTask: Task<Void, Never>?
    private var currentEstimateRequest: CurrencyEstimateRequest?
    private var isApplyingPricingInput = false

    // MARK: - Init

    init(
        catalog: any ProviderCatalogRepository,
        saveRecurringItem: SaveRecurringItem,
        currencyEstimateService: CurrencyEstimateService = .preview,
        preferences: UserPreferencesRepository = UserPreferencesRepository(),
        regionalPricingSnapshotResult: Result<RegionalPricingSnapshot, BundledRegionalPricingLoaderError> = .failure(.resourceNotFound("RegionalPricing")),
        currentDate: @escaping () -> Date = { .now },
        timeZone: @escaping () -> TimeZone = { .current }
    ) {
        self.catalog = catalog
        self.saveRecurringItem = saveRecurringItem
        self.currencyEstimateService = currencyEstimateService
        self.preferences = preferences
        self.regionalPricingSnapshotResult = regionalPricingSnapshotResult
        self.currentDate = currentDate
        self.timeZone = timeZone
        let prefs = preferences.load()
        self.currencyCode   = prefs.defaultCurrencyCode
        self.reportingCurrencyCode = prefs.defaultCurrencyCode
        self.pricingMarket = prefs.pricingMarket
        self.chargeReminder = prefs.defaultChargeReminder
        // didSet observers don't fire during init — seed the suggestion explicitly.
        do {
            let today = try BillingCivilDay.civilDate(containing: currentDate(), in: timeZone())
            self.startDate = today
            self.nextChargeDate = try Self.suggestNextChargeDay(from: today, cycle: .monthly, today: today)
            self.endDate = self.nextChargeDate
        } catch { dateInputError = error }
    }

    // MARK: - End Date

    /// Called by the end-date binding in the form view to record a user-chosen date.
    /// Once called, auto-fill stops updating endDate for changes to cycle or charge date.
    func setEndDateManually(_ date: CivilDate?) {
        endDate = date
        isEndDateManuallySet = true
    }

    /// Recomputes endDate from the current nextChargeDate and billingCycle.
    /// Only runs when autoRenew is off and the user has not manually chosen a date.
    private func recomputeEndDateIfNeeded() {
        guard !autoRenew, !isEndDateManuallySet else { return }
        guard let nextChargeDate else { return }
        do { endDate = try Self.nextDay(after: nextChargeDate, cycle: billingCycle) }
        catch { dateInputError = error }
    }

    private func recomputeNextChargeDay() {
        guard let startDate else { return }
        do {
            let today = try BillingCivilDay.civilDate(containing: currentDate(), in: timeZone())
            nextChargeDate = try Self.suggestNextChargeDay(from: startDate, cycle: billingCycle, today: today)
        } catch { dateInputError = error }
    }

    static func nextDay(after day: CivilDate, cycle: BillingCycle) throws -> CivilDate {
        let date = try BillingCivilDay.canonicalDate(for: day)
        return try BillingCivilDay.civilDate(fromCanonicalDate: cycle.nextDate(after: date, calendar: BillingCivilDay.calendar))
    }

    static func suggestNextChargeDay(from start: CivilDate, cycle: BillingCycle, today: CivilDate) throws -> CivilDate {
        guard start <= today else { return start }
        var candidate = start
        repeat {
            let next = try nextDay(after: candidate, cycle: cycle)
            guard next > candidate else { throw BillingCivilDayError.arithmeticFailed }
            candidate = next
        } while candidate < today
        return candidate
    }

    // MARK: - Load Providers

    func loadProviders() async {
        guard !isProvidersLoaded else { return }
        allProviders = await catalog.fetchAll()
        isProvidersLoaded = true
    }

    // MARK: - Provider Selection

    var availableTiers: [PlanTier] {
        selectedProvider?.plans ?? []
    }

    func selectProvider(_ provider: ProviderTemplate) {
        renewalDecisionDeadline = nil
        selectedProvider = provider
        selectedTier = nil
        pricingState = .noTierSelected
        isPricingInputUserModified = false
        applyPricingInput {
            title = provider.displayName
            currencyCode = provider.suggestedCurrencyCode
            isNextChargeDateManuallySet = false   // let billingCycle.didSet re-suggest below
            billingCycle = provider.suggestedCycle
        }
        category = provider.category
        itemType = provider.itemType

        if provider.plans.count == 1 {
            selectTier(provider.plans[0])
        } else if provider.hasPlanTiers {
            amountText = ""
        }
    }

    func selectTier(_ tier: PlanTier) {
        selectedTier = tier
        isPricingInputUserModified = false
        resolveSelectedTier(resetForManualEntry: true)
    }

    func clearTier() {
        selectedTier = nil
        pricingState = .noTierSelected
        isPricingInputUserModified = false
        if let provider = selectedProvider {
            applyPricingInput {
                amountText = ""
                billingCycle = provider.suggestedCycle
                currencyCode = provider.suggestedCurrencyCode
            }
        }
    }

    func startManualEntry(category: ItemCategory = .other) {
        renewalDecisionDeadline = nil
        selectedProvider = nil
        selectedTier = nil
        pricingState = .noTierSelected
        isPricingInputUserModified = false
        applyPricingInput {
            title = ""
            amountText = ""
            currencyCode = preferences.load().defaultCurrencyCode
            billingCycle = .monthly
        }
        self.category = category
        itemType = .subscription
        isNextChargeDateManuallySet = false
        do { startDate = try BillingCivilDay.civilDate(containing: currentDate(), in: timeZone()) }
        catch { dateInputError = error; startDate = nil }
        isEndDateManuallySet = false
        autoRenew = true
        endDate = startDate
        note = ""
        usageStatus = .unknown
        chargeReminder = preferences.load().defaultChargeReminder
    }

    // MARK: - Next Charge Date

    func setNextChargeDateManually(_ date: CivilDate?) {
        nextChargeDate = date
        isNextChargeDateManuallySet = true
    }

    func resetNextChargeToAutomatic() {
        isNextChargeDateManuallySet = false
        recomputeNextChargeDay()
    }

    // MARK: - Derived Currency Estimate

    /// Reloads the user's reporting currency without changing the subscription currency.
    /// Called when the form appears so a Settings change made before presentation is reflected.
    func refreshReportingCurrency() {
        let latestCode = preferences.load().defaultCurrencyCode
        if latestCode != reportingCurrencyCode {
            reportingCurrencyCode = latestCode
            currentEstimateRequest = nil
        }
        scheduleCurrencyEstimate()
    }

    /// Reloads the user-selected market while preserving a manually edited form.
    /// Called when the Add form becomes visible again after Settings changes.
    func refreshPricingMarket() {
        let latestMarket = preferences.load().pricingMarket
        guard latestMarket != pricingMarket else { return }

        pricingMarket = latestMarket
        guard selectedTier != nil, !isPricingInputUserModified else { return }
        resolveSelectedTier(resetForManualEntry: false)
    }

    func refreshPreferences() {
        refreshReportingCurrency()
        refreshPricingMarket()
    }

    var pricingMarketPresentation: AddSubscriptionPricingMarketPresentation {
        AddSubscriptionPricingMarketPresentation(market: pricingMarket)
    }

    var pricingPresentation: AddSubscriptionPricingPresentation {
        switch pricingState {
        case .noTierSelected:
            .noTierSelected
        case .verified(let price):
            .verified(AddSubscriptionRegionalQuotePresentation(price: price))
        case .requiresReview(let price):
            .requiresReview(AddSubscriptionRegionalQuotePresentation(price: price))
        case .unavailable(let reason):
            .unavailable(reason)
        case .loadingUnavailable:
            .loaderFailure
        case .userModified:
            .userModified
        }
    }

    func tierPricingPresentation(for tier: PlanTier) -> TierChipPricingPresentation {
        if selectedTier?.id == tier.id, isPricingInputUserModified {
            return .userModified
        }

        guard let provider = selectedProvider else { return .manualEntry }
        guard case .success(let snapshot) = regionalPricingSnapshotResult else {
            return .manualEntry
        }

        do {
            let key = RegionalPriceKey(
                providerPlan: try provider.providerPlanKey(for: tier),
                market: pricingMarket,
                channel: .providerDirect
            )
            switch ResolveRegionalPlanPriceUseCase().execute(
                key: key,
                snapshot: snapshot,
                asOf: currentDate()
            ) {
            case .available(let price):
                return .verified(money: price.money, billingCycle: price.billingCycle)
            case .requiresReview:
                return .requiresReview
            case .unavailable:
                return .manualEntry
            }
        } catch {
            return .manualEntry
        }
    }

    private func resolveSelectedTier(resetForManualEntry: Bool) {
        guard let provider = selectedProvider, let tier = selectedTier else {
            pricingState = .noTierSelected
            return
        }

        guard case .success(let snapshot) = regionalPricingSnapshotResult else {
            pricingState = .loadingUnavailable
            if resetForManualEntry || !isPricingInputUserModified {
                resetPricingInputsForManualEntry()
            }
            return
        }

        do {
            let key = RegionalPriceKey(
                providerPlan: try provider.providerPlanKey(for: tier),
                market: pricingMarket,
                channel: .providerDirect
            )
            switch ResolveRegionalPlanPriceUseCase().execute(
                key: key,
                snapshot: snapshot,
                asOf: currentDate()
            ) {
            case .available(let price):
                pricingState = .verified(price)
                applyVerifiedPrice(price)
            case .requiresReview(let price):
                pricingState = .requiresReview(price)
                if resetForManualEntry || !isPricingInputUserModified {
                    resetPricingInputsForManualEntry()
                }
            case .unavailable(let reason):
                pricingState = .unavailable(reason)
                if resetForManualEntry || !isPricingInputUserModified {
                    resetPricingInputsForManualEntry()
                }
            }
        } catch {
            pricingState = .loadingUnavailable
            if resetForManualEntry || !isPricingInputUserModified {
                resetPricingInputsForManualEntry()
            }
        }
    }

    private func applyVerifiedPrice(_ price: RegionalPlanPrice) {
        applyPricingInput {
            amountText = price.money.amount.description
            currencyCode = price.money.currencyCode
            isNextChargeDateManuallySet = false
            billingCycle = price.billingCycle
        }
    }

    private func resetPricingInputsForManualEntry() {
        guard let provider = selectedProvider else { return }
        applyPricingInput {
            amountText = ""
            currencyCode = provider.suggestedCurrencyCode
            isNextChargeDateManuallySet = false
            billingCycle = provider.suggestedCycle
        }
    }

    private func applyPricingInput(_ changes: () -> Void) {
        isApplyingPricingInput = true
        changes()
        isApplyingPricingInput = false
    }

    private func markPricingInputAsUserModifiedIfNeeded() {
        guard !isApplyingPricingInput, selectedTier != nil else { return }
        isPricingInputUserModified = true
        pricingState = .userModified
    }

    func cancelCurrencyEstimate() {
        estimateTask?.cancel()
        estimateTask = nil
        currentEstimateRequest = nil
        currencyEstimateState = .hidden
    }

    private func scheduleCurrencyEstimate() {
        guard
            let amount = parsedAmount,
            amount > 0,
            let request = try? CurrencyEstimateRequest(
                amount: amount,
                originalCurrencyCode: currencyCode,
                targetCurrencyCode: reportingCurrencyCode
            ),
            request.requiresConversion
        else {
            cancelCurrencyEstimate()
            return
        }

        guard request != currentEstimateRequest else { return }

        estimateTask?.cancel()
        currentEstimateRequest = request
        currencyEstimateState = .loading

        let service = currencyEstimateService
        estimateTask = Task { [weak self] in
            let state: CurrencyEstimateState
            do {
                state = .available(try await service.estimate(request))
            } catch {
                state = .unavailable
            }

            guard !Task.isCancelled else { return }
            guard let self, self.currentEstimateRequest == request else { return }
            self.currencyEstimateState = state
            self.estimateTask = nil
        }
    }

    private var parsedAmount: Decimal? {
        Decimal(string: amountText.replacingOccurrences(of: ",", with: "."))
    }

    // MARK: - Filtered Providers

    var filteredProviders: [ProviderTemplate] {
        guard !searchText.isEmpty else { return allProviders }
        return allProviders.filter { $0.matches(searchText) }
    }

    var popularProviders: [ProviderTemplate] {
        allProviders.filter { $0.tags.contains("popular") }
    }

    var providersByCategory: [(category: ItemCategory, providers: [ProviderTemplate])] {
        let source = searchText.isEmpty ? allProviders : filteredProviders
        let grouped = Dictionary(grouping: source, by: \.category)
        return ItemCategory.allCases.compactMap { cat in
            guard let providers = grouped[cat], !providers.isEmpty else { return nil }
            return (category: cat, providers: providers)
        }
    }

    // MARK: - Validation

    var canSave: Bool {
        guard !isSaving, !isSaved else { return false }
        guard !renewalDecisionReminderEnabled || renewalDecisionDeadline != nil else { return false }
        guard dateInputError == nil, let nextChargeDate, startDate != nil else { return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 255 else { return false }
        guard let amount = Decimal(string: amountText.replacingOccurrences(of: ",", with: ".")),
              amount > 0, amount < 1_000_000_000 else { return false }
        // Mirror R2: end date must not precede the next charge date.
        // The use-case will also enforce this, but disabling Save early gives immediate feedback.
        if !autoRenew {
            guard let endDate else { return false }
            guard endDate >= nextChargeDate else { return false }
        }
        return true
    }

    // MARK: - Save

    /// False means this invocation was rejected as duplicate control flow.
    @discardableResult
    func save() async throws -> Bool {
        guard !isSaving, !isSaved else { return false }
        isSaving = true
        defer { isSaving = false }
        saveError = nil

        do {
            if let dateInputError { throw dateInputError }
            guard let startDate, let nextChargeDate else { throw BillingCivilDayError.arithmeticFailed }

            guard let amount = Decimal(string: amountText.replacingOccurrences(of: ",", with: ".")) else {
                throw SaveRecurringItem.ValidationError.invalidAmount
            }

            let item = RecurringItem(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                providerID: selectedProvider?.id,
                providerName: selectedProvider?.displayName ?? title,
                itemType: itemType,
                category: category,
                amount: amount,
                currencyCode: currencyCode,
                billingCycle: billingCycle,
                startDate: try BillingCivilDay.canonicalDate(for: startDate),
                nextChargeDate: try BillingCivilDay.canonicalDate(for: nextChargeDate),
                autoRenew: autoRenew,
                endDate: try autoRenew ? nil : endDate.map { try BillingCivilDay.canonicalDate(for: $0) },
                renewalDecisionDeadline: renewalDecisionDeadline,
                renewalDecisionReminderEnabled: renewalDecisionReminderEnabled,
                chargeReminder: chargeReminder,
                trialReminder: trialReminder,
                status: .active,
                usageStatus: usageStatus,
                note: note
            )

            let result = try await saveRecurringItem.execute(item)
            switch result.notificationOutcome {
            case .reconciled(let report):
                hasNotificationWarning = report.hasSchedulingIssues
            case .repositoryFetchFailed:
                hasNotificationWarning = true
            case .superseded, nil:
                break
            }
            isSaved = true
            return true
        } catch {
            saveError = error
            throw error
        }
    }
}
