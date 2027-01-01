import Charts
import SwiftUI
import UIKit

// MARK: - Analytics View

/// Insights & Analytics tab.
///
/// Presentation of normalized current obligations and the independent canonical forecast.
struct AnalyticsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.navigateToItem) private var navigateToItem
    @State private var viewModel: AnalyticsViewModel?
    @State private var categoryNavigation = AnalyticsCategoryNavigation()
    @State private var scrollWidth: CGFloat?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var titleSize = 28
    @ScaledMetric(relativeTo: .largeTitle) private var monthlySize = 40
    @ScaledMetric(relativeTo: .title2) private var annualSize = 22
    @ScaledMetric(relativeTo: .subheadline) private var heroCaptionSize = 14
    @ScaledMetric(relativeTo: .caption) private var metricCaptionSize = 13
    @ScaledMetric(relativeTo: .footnote) private var metadataSize = 13

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                Text("Аналитика")
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(SoftClubColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Spacing.lg)

                if let vm = viewModel {
                    analyticsContent(vm)
                } else {
                    LoadingStateView()
                }
            }
            .padding(.top, Spacing.sm)
            .padding(.bottom, Spacing.md)
        }
        .scrollIndicators(.hidden)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { scrollWidth = $0 }
        .background(SoftClubColor.canvas)
        .task(id: container.refreshIdentity(for: .insights)) {
            await refresh()
        }
        .refreshable {
            await refresh()
        }
        .sheet(item: $categoryNavigation.selection, onDismiss: {
            categoryNavigation.finishVisit(in: container)
        }) { selection in
            if let viewModel {
                AnalyticsCategorySheet(model: viewModel, navigation: categoryNavigation, category: selection.id)
            }
        }
    }

    private func refresh() async {
        guard !Task.isCancelled else { return }
        if viewModel == nil { viewModel = container.makeAnalyticsViewModel() }
        let identity = container.refreshIdentity
        await viewModel?.refresh(sourceIdentity: .init(
            itemsVersion: identity.itemsVersion,
            temporalRevision: identity.temporalRevision
        ))
        guard !Task.isCancelled, identity == container.refreshIdentity else { return }
        categoryNavigation.publishedSource = identity
    }

    // MARK: - Content

    @ViewBuilder
    private func analyticsContent(_ vm: AnalyticsViewModel) -> some View {
        Group {
            if vm.error != nil {
                ErrorStateView(message: "Не удалось загрузить данные") {
                    Task { await refresh() }
                }
            } else if !vm.isLoaded {
                LoadingStateView()
            } else if vm.screenState.isEmpty {
                emptyState
            } else {
                scrollContent(vm)
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView(
            String(localized: "Нет данных"),
            systemImage: "chart.bar",
            description: Text(String(localized: "Добавьте подписки, чтобы увидеть аналитику"))
        )
    }

    // MARK: - Scroll Content

    private func scrollContent(_ vm: AnalyticsViewModel) -> some View {
        let state = vm.screenState
        return LazyVStack(alignment: .leading, spacing: Spacing.xl) {
            overviewSection(state)

            if state.normalizationError != nil {
                normalizedSectionUnavailable("Топ подписки")
            }

            if !state.topItems.isEmpty {
                topItemsSection(state)
            }

            if state.normalizationError != nil {
                normalizedSectionUnavailable("По категориям")
            } else if !state.categoryBreakdown.isEmpty {
                categorySection(state)
            }

            if state.forecastMonths.count == 6 {
                forecastSection(state)
            }

            if !state.annualItems.isEmpty {
                annualSection(state)
            }

            if !state.unusedItems.isEmpty {
                unusedSection(state)
            }
        }
    }

    // MARK: - 1. Overview

    private func overviewSection(_ state: AnalyticsScreenState) -> some View {
        AnalyticsSurface(inset: Spacing.lg, isHero: true) {
            VStack(alignment: .leading, spacing: 0) {
                Text("analytics.recurringCost")
                    .font(.system(size: heroCaptionSize, weight: .medium))
                    .foregroundStyle(SoftClubColor.textSecondary)

                overviewCards(state)
                    .padding(.top, Spacing.sm)

                heroDiagnostics(state)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Spacing.sm) {
                        heroMetadata(state)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        heroMetadata(state)
                    }
                }
                .font(.system(size: metadataSize))
                .foregroundStyle(SoftClubColor.textSecondary)
                .padding(.top, Spacing.md)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Spacing.lg)
    }

    @ViewBuilder
    private func heroMetadata(_ state: AnalyticsScreenState) -> some View {
        Text(verbatim: state.includedCountLabel())
        if state.summary.activeTrialCount > 0 {
            Text(verbatim: RecurringItemFormatter.trialCountLabel(count: state.summary.activeTrialCount))
        }
        if !state.unusedItems.isEmpty {
            HStack(spacing: Spacing.xxs) {
                Text(verbatim: "\(state.unusedItems.count)")
                    .fontWeight(.medium)
                Text(String(localized: "неиспользуемых"))
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func overviewCards(_ state: AnalyticsScreenState) -> some View {
        let failed = state.normalizationError != nil
        let amountWidth = scrollWidth.map { $0 - 4 * Spacing.lg }
        return ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: Spacing.xs) {
                    GridRow(alignment: .firstTextBaseline) {
                        heroCaption("В месяц")
                            .gridColumnAlignment(.leading)
                        Spacer(minLength: Spacing.lg)
                            .gridCellUnsizedAxes(.vertical)
                        heroCaption("В год")
                            .gridColumnAlignment(.trailing)
                    }
                    GridRow(alignment: .firstTextBaseline) {
                        heroAmount(state.monthlyAggregation, size: monthlySize, failed: failed)
                        Spacer(minLength: Spacing.lg)
                            .gridCellUnsizedAxes(.vertical)
                        heroAmount(state.annualAggregation, size: annualSize, failed: failed)
                    }
                }
                .accessibilityRepresentation {
                    VStack {
                        heroMetric(state.monthlyAggregation, title: "В месяц", size: monthlySize, failed: failed)
                        heroMetric(state.annualAggregation, title: "В год", size: annualSize, failed: failed)
                    }
                }
            }
            VStack(alignment: .leading, spacing: Spacing.md) {
                heroMetric(state.monthlyAggregation, title: "В месяц", size: monthlySize,
                           failed: failed, fittingWidth: amountWidth)
                heroMetric(state.annualAggregation, title: "В год", size: annualSize,
                           failed: failed, fittingWidth: amountWidth)
            }
        }
    }

    private func heroCaption(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: metricCaptionSize))
            .foregroundStyle(SoftClubColor.textSecondary)
    }

    private func heroMetric(
        _ aggregation: RecurringSpendAggregationResult?, title: LocalizedStringKey,
        size: CGFloat, failed: Bool, fittingWidth: CGFloat? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            heroCaption(title)
            heroAmount(aggregation, size: size, failed: failed, fittingWidth: fittingWidth)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func heroAmount(
        _ aggregation: RecurringSpendAggregationResult?, size: CGFloat,
        failed: Bool, fittingWidth: CGFloat? = nil
    ) -> some View {
        let visible = MetricStatus(aggregation, active: viewModel?.isRecalculating == true,
                                   preview: viewModel?.screenState.isFXPreview == true, failed: failed)
        if visible.showsAmount, let total = aggregation?.total {
            let formatted = NormalizedMoneyFormatter.string(amount: total.amount, currencyCode: total.currencyCode)
            RecurringCostAmount(
                value: formatted,
                font: .monospacedDigitSystemFont(ofSize: size, weight: .regular),
                fittingWidth: fittingWidth
            )
            .foregroundStyle(SoftClubColor.textPrimary)
            .accessibilityLabel(Text(verbatim: visible.isPartial
                ? String(localized: "Частичная сумма") + ". " + formatted : formatted))
        } else {
            Text(verbatim: failed ? String(localized: "normalization.unavailable") : "—")
                .font(.body)
                .foregroundStyle(SoftClubColor.textSecondary)
        }
    }

    private func status(_ value: RecurringSpendAggregationResult?, in state: AnalyticsScreenState) -> MetricStatus {
        state.status(for: value, active: viewModel?.isRecalculating == true)
    }

    @ViewBuilder
    private func heroDiagnostics(_ state: AnalyticsScreenState) -> some View {
        let monthly = status(state.monthlyAggregation, in: state)
        let annual = status(state.annualAggregation, in: state)
        let shared = monthly == annual && state.monthlyAggregation?.rateMetadata == state.annualAggregation?.rateMetadata
        if !monthly.lines.isEmpty || !annual.lines.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if !monthly.lines.isEmpty {
                    if !shared { heroCaption("В месяц") }
                    diagnostics(monthly.lines)
                }
                if !shared && !annual.lines.isEmpty {
                    heroCaption("В год")
                    diagnostics(annual.lines)
                }
            }
            .padding(.top, Spacing.sm)
        }
    }

    @ViewBuilder
    private func diagnostics(_ lines: [String], spacing: CGFloat = Spacing.xxxs) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(lines, id: \.self) { line in
                    Text(verbatim: line)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.footnote)
            .foregroundStyle(SoftClubColor.textSecondary)
            .accessibilityElement(children: .combine)
        }
    }

    private func normalizedSectionUnavailable(_ title: String) -> some View {
        AnalyticsSurface(title: title) {
            Text(String(localized: "normalization.unavailable"))
                .font(.footnote)
                .foregroundStyle(SoftClubColor.textSecondary)
        }
        .padding(.horizontal, Spacing.lg)
    }

    // MARK: - 2. Spending Forecast

    @ViewBuilder
    private func forecastSection(_ state: AnalyticsScreenState) -> some View {
        if state.monthlyProjections.isEmpty {
            AnalyticsSurface(title: String(localized: "Прогноз на 6 месяцев")) {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text("overview.monthlyPlan.scheduled")
                        .font(.caption).foregroundStyle(SoftClubColor.textSecondary)
                    diagnostics(state.forecastStatus(active: viewModel?.isRecalculating == true).lines,
                                spacing: Spacing.xxs)
                }
            }
            .padding(.horizontal, Spacing.lg)
        } else {
            AnalyticsForecastCard(projections: state.monthlyProjections, currency: state.defaultCurrency,
                                  diagnostics: state.forecastStatus(active: viewModel?.isRecalculating == true).lines)
        }
    }

    // MARK: - 3. Category Breakdown

    private func groupStatus(_ metadata: SpendAggregationRateMetadata?) -> MetricStatus {
        MetricStatus(metadata: metadata, active: viewModel?.isRecalculating == true)
    }

    private func categorySection(_ state: AnalyticsScreenState) -> some View {
        AnalyticsCategoryBreakdown(categories: state.categoryBreakdown, currency: state.defaultCurrency,
                                   status: groupStatus(state.categoryRate)) { category in
            categoryNavigation.selection = .init(id: category)
        }
    }

    // MARK: - 4. Top Subscriptions

    private func topItemsSection(_ state: AnalyticsScreenState) -> some View {
        AnalyticsSurface(title: String(localized: "Топ подписки")) {
            VStack(spacing: 0) {
                let top = groupStatus(state.topRate)
                if !top.lines.isEmpty {
                    diagnostics(top.lines).padding(.bottom, Spacing.sm)
                }
                ForEach(Array(state.topItems.enumerated()), id: \.element.id) { idx, row in
                    Button {
                        navigateToItem(row.navigationItem)
                    } label: {
                        AnalyticsItemRow(monthly: row)
                    }
                    .buttonStyle(.plain)

                    if idx < state.topItems.count - 1 {
                        Divider().padding(.leading, SorenListRow.dividerInset)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - 5. Annual Payments

    private func annualSection(_ state: AnalyticsScreenState) -> some View {
        AnalyticsSurface(title: String(localized: "Годовые платежи")) {
            VStack(spacing: 0) {
                ForEach(Array(state.annualItems.enumerated()), id: \.element.id) { idx, row in
                    let item = row.item
                    Button {
                        navigateToItem(item)
                    } label: {
                        AnalyticsItemRow(
                            title: item.title,
                            subtitle: row.subtitle,
                            amount: item.amount,
                            currency: item.currencyCode,
                            cycle: .yearly,
                            providerTemplate: item.providerTemplate,
                            category: item.category
                        )
                    }
                    .buttonStyle(.plain)

                    if idx < state.annualItems.count - 1 {
                        Divider().padding(.leading, SorenListRow.dividerInset)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - 6. Unused / Waste

    private func unusedSection(_ state: AnalyticsScreenState) -> some View {
        AnalyticsSurface(title: String(localized: "Не используются")) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack {
                    if state.normalizationError != nil {
                        Text(String(localized: "normalization.unavailable"))
                            .font(Typography.caption)
                            .foregroundStyle(ColorTokens.textSecondary)
                    } else if status(state.unusedAggregation, in: state).showsAmount,
                              let unusedMonthlyCost = state.unusedAggregation?.total?.amount, unusedMonthlyCost > 0 {
                        Text(
                            String(
                                localized:
                                    "−\(wasteString(unusedMonthlyCost, currency: state.defaultCurrency)) \(state.defaultCurrency)/мес"
                            )
                        )
                        .font(Typography.captionMedium)
                        .foregroundStyle(ColorTokens.warningForeground)
                        .padding(.horizontal, Spacing.sm)
                        .padding(.vertical, Spacing.xxxs)
                        .background(ColorTokens.warningForeground.opacity(0.1), in: Capsule())
                    }
                }
                if state.normalizationError == nil, let unused = state.unusedAggregation {
                    diagnostics(status(unused, in: state).lines)
                }
                VStack(spacing: 0) {
                    ForEach(Array(state.unusedItems.enumerated()), id: \.element.id) { idx, item in
                        Button {
                            navigateToItem(item)
                        } label: {
                            AnalyticsItemRow(
                                title: item.title,
                                subtitle: String(localized: "Не используется"),
                                amount: item.amount,
                                currency: item.currencyCode,
                                cycle: RecurringItemFormatter.cycleLabel(for: item.billingCycle),
                                providerTemplate: item.providerTemplate,
                                category: item.category
                            )
                        }
                        .buttonStyle(.plain)

                        if idx < state.unusedItems.count - 1 {
                            Divider().padding(.leading, SorenListRow.dividerInset)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func wasteString(_ amount: Decimal, currency: String) -> String {
        NormalizedMoneyFormatter.string(amount: amount, currencyCode: currency, style: .decimal)
    }
}

// MARK: - Analytics-local surfaces and rows

// MARK: - Category drill-down

/// A visit owns one details model. Category contents always come from the live screen snapshot.
@MainActor @Observable
final class AnalyticsCategoryNavigation {
    struct Selection: Identifiable {
        let id: ItemCategory
    }

    var selection: Selection?
    var publishedSource: AppContainer.RefreshIdentity?
    private(set) var details: ItemDetailsViewModel?

    func detail(in model: AnalyticsViewModel, container: AppContainer) -> CategorySpend? {
        guard let selection, publishedSource == container.refreshIdentity, model.error == nil else { return nil }
        return model.screenState.categoryDetail(for: selection.id)
    }

    func shouldDismiss(in model: AnalyticsViewModel, container: AppContainer) -> Bool {
        guard let selection, details == nil, publishedSource == container.refreshIdentity else { return false }
        if model.error != nil { return true }
        let state = model.screenState
        guard model.isLoaded, !state.isFXPreview else { return false }
        return state.categoryDetail(for: selection.id) == nil
    }

    func open(_ id: UUID, in model: AnalyticsViewModel, container: AppContainer) {
        guard details == nil,
              let member = detail(in: model, container: container)?.members.first(where: { $0.id == id })
        else { return }
        details = container.makeItemDetailsViewModel(item: member.navigationItem)
    }

    /// The stack pop and the sheet dismissal can both report the end of one visit.
    func finishVisit(in container: AppContainer) {
        guard details != nil else { return }
        details = nil
        container.itemsVersion += 1
    }
}

private struct AnalyticsCategorySheet: View {
    @Environment(AppContainer.self) private var container
    let model: AnalyticsViewModel
    let navigation: AnalyticsCategoryNavigation
    let category: ItemCategory

    private var path: Binding<[UUID]> {
        Binding(
            get: { navigation.details.map { [$0.item.id] } ?? [] },
            set: { if $0.isEmpty { navigation.finishVisit(in: container) } }
        )
    }

    var body: some View {
        NavigationStack(path: path) {
            Group {
                if let spend = navigation.detail(in: model, container: container) {
                    subscriptions(spend, currency: model.screenState.defaultCurrency)
                } else {
                    LoadingStateView()
                }
            }
            .background(SoftClubColor.canvas)
            .navigationTitle(category.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { navigation.selection = nil }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let details = navigation.details, details.item.id == id {
                    ItemDetailsView(viewModel: details)
                }
            }
        }
        .presentationDetents([.large])
        .onChange(of: navigation.shouldDismiss(in: model, container: container), initial: true) { _, close in
            if close { navigation.selection = nil }
        }
    }

    private func subscriptions(_ spend: CategorySpend, currency: String) -> some View {
        let status = MetricStatus(metadata: spend.conversionRate, active: model.isRecalculating)
        let amount = NormalizedMoneyFormatter.string(amount: spend.monthlyTotal, currencyCode: currency)
        return ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(verbatim: String(localized: "\(spend.itemCount) подписок"))
                        .font(.subheadline)
                        .foregroundStyle(SoftClubColor.textSecondary)
                    Text(verbatim: amount)
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityLabel(Text("В месяц"))
                        .accessibilityValue(Text(verbatim: amount))
                    ForEach(status.lines, id: \.self) { line in
                        Text(verbatim: line).font(.footnote).foregroundStyle(SoftClubColor.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 0) {
                    ForEach(spend.members) { row in
                        Button {
                            navigation.open(row.id, in: model, container: container)
                        } label: {
                            AnalyticsItemRow(monthly: row)
                        }
                        .buttonStyle(.plain)
                        if row.id != spend.members.last?.id {
                            Divider().padding(.leading, SorenListRow.dividerInset)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
            .foregroundStyle(SoftClubColor.textPrimary)
        }
    }
}

private extension AnalyticsItemRow {
    init(monthly row: TopSpendRowModel) {
        self.init(title: row.title, subtitle: row.subtitle, amount: row.monthlyAmount, currency: row.currency,
                  cycle: .monthly, providerTemplate: row.providerTemplate, category: row.category, normalized: true)
    }
}

struct AnalyticsCategoryBreakdown: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let categories: [CategorySpend]
    let currency: String
    var status = MetricStatus(nil)
    var select: (ItemCategory) -> Void = { _ in }

    var body: some View {
        AnalyticsSurface(title: String(localized: "По категориям")) {
            VStack(spacing: Spacing.sm) {
                ForEach(status.lines, id: \.self) { line in
                    Text(verbatim: line).font(.footnote).foregroundStyle(SoftClubColor.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(categories) { spend in
                    Button {
                        select(spend.category)
                    } label: {
                        categoryRow(spend)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(SoftClubColor.textPrimary)
        }
        .padding(.horizontal, Spacing.lg)
    }

    private func categoryRow(_ spend: CategorySpend) -> some View {
        let name = Text(verbatim: spend.category.displayName).font(.body)
        let amount = Text(verbatim: NormalizedMoneyFormatter.string(amount: spend.monthlyTotal, currencyCode: currency))
            .font(.subheadline).monospacedDigit().multilineTextAlignment(.trailing)
        let disclosure = Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(SoftClubColor.textSecondary)
            .accessibilityHidden(true)
        return VStack(spacing: Spacing.xs) {
            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 0) {
                        HStack(spacing: Spacing.sm) {
                            categoryIcon(spend.category)
                            name.fixedSize()
                        }
                        Spacer(minLength: Spacing.sm)
                        amount.fixedSize()
                        disclosure.padding(.leading, Spacing.xs)
                    }
                }
                VStack(spacing: Spacing.xxs) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                        categoryIcon(spend.category)
                        name.fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Spacing.xs) {
                        amount.fixedSize(horizontal: false, vertical: true)
                        disclosure
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            categoryTrack(spend)
        }
        .frame(maxWidth: .infinity)
    }

    private func categoryIcon(_ category: ItemCategory) -> some View {
        Image(systemName: category.systemIconName)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(SoftClubColor.textSecondary)
            .frame(width: 20)
            .accessibilityHidden(true)
    }

    private func categoryTrack(_ spend: CategorySpend) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(SoftClubColor.icyPrimary.opacity(0.12))
                RoundedRectangle(cornerRadius: 3)
                    .fill(ColorTokens.accent.gradient)
                    .frame(width: proxy.size.width * spend.proportion)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

struct AnalyticsForecastCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let projections: [MonthlyProjection]
    let currency: String

    var diagnostics: [String] = []

    var body: some View {
        AnalyticsSurface(title: String(localized: "Прогноз на 6 месяцев")) {
            if !diagnostics.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("overview.monthlyPlan.scheduled").font(.caption)
                    ForEach(diagnostics, id: \.self) { line in
                        Text(verbatim: line).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(SoftClubColor.textSecondary)
            }
            if dynamicTypeSize.isAccessibilitySize {
                if diagnostics.isEmpty {
                    Text("overview.monthlyPlan.scheduled")
                        .font(.caption).foregroundStyle(SoftClubColor.textSecondary)
                }
                AnalyticsForecastMonths(projections: projections, currency: currency)
            } else {
                AnalyticsForecastChart(projections: projections, currency: currency, showsCaption: diagnostics.isEmpty)
            }
        }
        .padding(.horizontal, Spacing.lg)
    }
}

private struct AnalyticsForecastMonths: View {
    let projections: [MonthlyProjection]
    let currency: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            ForEach(projections) { projection in
                let month = Text(verbatim: projection.shortLabel).font(.headline)
                let amount = Text(verbatim: AnalyticsPresentation.forecastAmount(projection.total, currency: currency))
                    .font(.body).monospacedDigit().multilineTextAlignment(.trailing)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        month.fixedSize()
                        Spacer(minLength: Spacing.sm)
                        amount.fixedSize()
                    }
                    VStack(spacing: Spacing.xxs) {
                        month.fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        amount.fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct AnalyticsForecastChart: View {
    let projections: [MonthlyProjection]
    let currency: String
    var showsCaption = true
    @State private var mode: AnalyticsPresentation.ForecastLabelMode = .list
    @State private var showsMonths = false

    private let chartHeight: CGFloat = 168
    private let valueFont = UIFont.systemFont(ofSize: 10, weight: .medium)
    private let monthFont = UIFont.systemFont(ofSize: 12)

    private struct Label: Identifiable {
        let projection: MonthlyProjection
        let month: String
        let full: String
        let compact: String?
        var id: Date { projection.id }
    }

    var body: some View {
        let locale = PresentationLocale.current
        let labels = projections.map { projection in
            Label(projection: projection, month: projection.shortLabel,
                  full: AnalyticsPresentation.forecastAmount(projection.total, currency: currency, locale: locale),
                  compact: AnalyticsPresentation.compactForecastAmount(projection.total, locale: locale))
        }

        VStack(alignment: .leading, spacing: Spacing.sm) {
            if showsCaption || mode == .compact {
                HStack(spacing: Spacing.xs) {
                    if showsCaption { Text("overview.monthlyPlan.scheduled") }
                    if mode == .compact { Text(verbatim: currency) }
                }
                .font(.caption).foregroundStyle(SoftClubColor.textSecondary)
            }

            Group {
                if mode == .list {
                    AnalyticsForecastMonths(projections: projections, currency: currency)
                } else {
                    Color.clear.frame(height: chartHeight + Spacing.xs)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Прогноз на 6 месяцев"))
                        .accessibilityValue(Text(verbatim: labels.map { "\($0.month): \($0.full)" }.joined(separator: "; ")))
                        .accessibilityHidden(mode == .compact && showsMonths)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A stable chart proposal keeps measurement independent of the chosen presentation.
            .background(alignment: .top) {
                chart(labels)
                    .padding(.top, Spacing.xs)
                    .opacity(mode == .full || mode == .compact ? 1 : 0)
                    .accessibilityHidden(true)
            }

            if mode == .compact {
                DisclosureGroup(isExpanded: $showsMonths) {
                    AnalyticsForecastMonths(projections: projections, currency: currency)
                        .padding(.top, Spacing.xxs)
                } label: {
                    Text("analytics.forecast.byMonth")
                        .foregroundStyle(SoftClubColor.textPrimary)
                }
            }
        }
    }

    private func chart(_ labels: [Label]) -> some View {
        Chart(labels) { label in
            BarMark(
                x: .value(String(localized: "Месяц"), label.month),
                y: .value(String(localized: "Сумма"), label.projection.doubleTotal)
            )
            .foregroundStyle(ColorTokens.accent.gradient)
            .cornerRadius(6)
        }
        .chartYScale(range: .plotDimension(endPadding: valueLabelHeight + Spacing.sm))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: labels.map(\.month)) { _ in
                AxisValueLabel(collisionResolution: .disabled)
                    .font(Font(monthFont))
                    .foregroundStyle(ColorTokens.textSecondary)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    annotations(labels, proxy: proxy, plot: geometry[anchor])
                } else {
                    Color.clear.onAppear { mode = .list }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(height: chartHeight)
    }

    private var valueLabelHeight: CGFloat { ceil(valueFont.lineHeight) }

    private func annotations(_ labels: [Label], proxy: ChartProxy, plot: CGRect) -> some View {
        let positioned = labels.compactMap { label -> (label: Label, metrics: AnalyticsPresentation.ForecastLabelMetrics)? in
            guard let x = proxy.position(forX: label.month), let y = proxy.position(forY: label.projection.doubleTotal)
            else { return nil }
            let metrics = AnalyticsPresentation.ForecastLabelMetrics(
                barTop: CGPoint(x: plot.minX + x, y: plot.minY + y),
                monthWidth: width(of: label.month, font: monthFont),
                fullWidth: width(of: label.full, font: valueFont),
                compactWidth: label.compact.map { width(of: $0, font: valueFont) }
            )
            return (label, metrics)
        }
        let selection = AnalyticsPresentation.forecastLabelMode(in: plot, labels: positioned.map(\.metrics),
                                                               valueHeight: valueLabelHeight, clearance: Spacing.xxs)
        return ZStack {
            Color.clear
            if selection != .list {
                ForEach(positioned, id: \.label.id) { item in
                    if let text = selection == .compact ? item.label.compact : item.label.full {
                        Text(verbatim: text)
                            .font(Font(valueFont))
                            .foregroundStyle(SoftClubColor.textSecondary)
                            .fixedSize()
                            .position(x: item.metrics.barTop.x,
                                      y: item.metrics.barTop.y - Spacing.xxs - valueLabelHeight / 2)
                    }
                }
            }
        }
        .onChange(of: selection, initial: true) { _, selection in mode = selection }
    }

    private func width(of text: String, font: UIFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

private struct AnalyticsSurface<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .title3) private var headingSize = 20
    var title: String? = nil
    var inset: CGFloat = Spacing.md
    var isHero = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isHero ? 24 : 20, style: .continuous)
        let opaque = reduceTransparency || contrast == .increased
        let isDark = colorScheme == .dark
        let highlightOpacity = isDark ? 0.06 : 0.04
        let shadowColor = isDark ? ShadowTokens.md.color : ShadowTokens.sm.color

        VStack(alignment: .leading, spacing: Spacing.sm) {
            if let title {
                Text(title).font(.system(size: headingSize, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .foregroundStyle(SoftClubColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(inset)
        .background {
            shape.fill(isHero ? SoftClubColor.elevatedSurface : SoftClubColor.surface)
                .overlay {
                    if isHero && !opaque {
                        shape.fill(LinearGradient(
                            colors: [SoftClubColor.textPrimary.opacity(highlightOpacity), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                    }
                }
                .shadow(color: isHero && !opaque ? shadowColor : .clear,
                        radius: isDark ? 10 : 12, x: 0, y: isDark ? 4 : 5)
        }
        .overlay {
            if isHero || opaque {
                shape.strokeBorder(SoftClubColor.subtleBorder, lineWidth: contrast == .increased ? 1 : 0.5)
            }
        }
    }
}

private struct AnalyticsItemRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var textSize = 16
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    let title: String
    let subtitle: String?
    let amount: Decimal
    let currency: String
    let cycle: AmountLabel.CycleLabel?
    let providerTemplate: ProviderTemplate?
    let category: ItemCategory
    var normalized = false

    var body: some View {
        AnalyticsItemRowLayout(
            minimumIdentityWidth: minimumIdentityWidth,
            prefersVertical: dynamicTypeSize.isAccessibilitySize
        ) {
            icon.accessibilityHidden(true)
            identity
            money
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, Spacing.xxs)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var minimumIdentityWidth: CGFloat {
        let titleWidth = widestWord(in: title, font: .systemFont(ofSize: textSize, weight: .semibold))
        let subtitleWidth = widestWord(in: subtitle ?? "", font: .systemFont(ofSize: captionSize))
        return max(titleWidth, subtitleWidth)
    }

    private func widestWord(in text: String, font: UIFont) -> CGFloat {
        var width: CGFloat = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .localized]) { word, _, _, _ in
            guard let word else { return }
            width = max(width, ceil((word as NSString).size(withAttributes: [.font: font]).width))
        }
        return width
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(title).font(.system(size: textSize, weight: .semibold))
                .foregroundStyle(SoftClubColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle).font(.caption)
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var money: some View {
        VStack(alignment: .trailing, spacing: Spacing.xxxs) {
            Text(formattedAmount).font(.system(size: textSize, weight: .medium))
                .monospacedDigit().foregroundStyle(SoftClubColor.textPrimary)
            if let cycle {
                Text(cycle.label).font(.caption).foregroundStyle(SoftClubColor.textSecondary)
                    .accessibilityLabel(cycle.accessibilityText)
            }
        }
        .multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var formattedAmount: String {
        if normalized {
            return NormalizedMoneyFormatter.string(amount: amount, currencyCode: currency)
        }
        // Match existing original-amount formatting without changing shared components.
        let formatter = NumberFormatter()
        formatter.locale = PresentationLocale.current
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter.string(from: amount as NSDecimalNumber) ?? "\(amount) \(currency)"
    }

    @ViewBuilder private var icon: some View {
        if let providerTemplate {
            ProviderIcon(provider: providerTemplate, size: .medium)
        } else {
            Image(systemName: category.systemIconName)
                .font(.body).foregroundStyle(SoftClubColor.textSecondary)
                .frame(width: 40, height: 40)
                .background(SoftClubColor.elevatedSurface, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

private struct AnalyticsItemRowLayout: Layout {
    let minimumIdentityWidth: CGFloat
    let prefersVertical: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = arrangement(width: proposal.width, subviews: subviews)
        return CGSize(width: row.width, height: row.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = arrangement(width: bounds.width, subviews: subviews)
        for (subview, placement) in zip(subviews, row.placements) {
            subview.place(at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                          anchor: .topLeading, proposal: placement.proposal)
        }
    }

    private struct Placement {
        let origin: CGPoint
        let proposal: ProposedViewSize
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (width: CGFloat, height: CGFloat, placements: [Placement]) {
        let icon = subviews[0].sizeThatFits(.unspecified)
        let identityIdeal = subviews[1].sizeThatFits(.unspecified)
        let moneyIdeal = subviews[2].sizeThatFits(.unspecified)
        let identityX = icon.width + Spacing.sm
        let width = width ?? identityX + identityIdeal.width + Spacing.sm + moneyIdeal.width
        let contentWidth = max(0, width - identityX)
        let horizontalIdentityWidth = contentWidth - Spacing.sm - moneyIdeal.width

        if !prefersVertical, horizontalIdentityWidth >= minimumIdentityWidth, horizontalIdentityWidth > 0 {
            let identityProposal = ProposedViewSize(width: horizontalIdentityWidth, height: nil)
            let identity = subviews[1].dimensions(in: identityProposal)
            // A narrow column should not turn a compact row into a tall stack of words.
            if identity.width <= horizontalIdentityWidth,
               identity.height <= identityIdeal.height + Spacing.xs + moneyIdeal.height {
                let money = subviews[2].dimensions(in: .unspecified)
                let baseline = max(identity[.firstTextBaseline], money[.firstTextBaseline])
                let identityY = baseline - identity[.firstTextBaseline]
                let moneyY = baseline - money[.firstTextBaseline]
                let pairHeight = max(identityY + identity.height, moneyY + money.height)
                let height = max(icon.height, pairHeight)
                let pairY = (height - pairHeight) / 2
                return (width, height, [
                    Placement(origin: CGPoint(x: 0, y: (height - icon.height) / 2), proposal: .unspecified),
                    Placement(origin: CGPoint(x: identityX, y: pairY + identityY), proposal: identityProposal),
                    Placement(origin: CGPoint(x: width - money.width, y: pairY + moneyY), proposal: .unspecified),
                ])
            }
        }

        let column = ProposedViewSize(width: contentWidth, height: nil)
        let identity = subviews[1].sizeThatFits(column)
        let money = subviews[2].sizeThatFits(column)
        let moneyY = identity.height + Spacing.xs
        return (width, max(icon.height, moneyY + money.height), [
            Placement(origin: .zero, proposal: .unspecified),
            Placement(origin: CGPoint(x: identityX, y: 0), proposal: column),
            Placement(origin: CGPoint(x: identityX, y: moneyY), proposal: column),
        ])
    }
}

// MARK: - Preview

#Preview {
    AnalyticsView()
        .environment(
            AppContainer(modelContext: try! SorenModelContainer.inMemory().mainContext)
        )
}
