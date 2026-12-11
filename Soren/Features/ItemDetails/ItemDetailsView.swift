import SwiftUI
import UIKit

// MARK: - Item Details View

/// Full details screen for a recurring item.
/// Shows financial info, dates, classification, notes, and quick actions.
struct ItemDetailsView: View {
    // The factory supplies an initial model. Retain it for this sheet's lifetime,
    // including nested Edit presentation and asynchronous action completion.
    @State private var viewModel: ItemDetailsViewModel
    @State private var scrollWidth: CGFloat?

    init(viewModel: ItemDetailsViewModel) {
        _viewModel = State(initialValue: viewModel)
    }
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title2) private var heroTitleSize = 22.0
    @ScaledMetric(relativeTo: .caption) private var statusTextSize = 15.0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.lg) {
                heroSection

                if viewModel.item.status != .active {
                    statusBadge
                }

                infoCard

                costCard

                if !viewModel.item.note.isEmpty {
                    noteCard
                }

                if viewModel.isActiveTrial {
                    trialWarning
                }

                actionsSection
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { scrollWidth = $0 }
        .background(ColorTokens.componentCanvas)
        .navigationTitle(viewModel.item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    viewModel.startEditing()
                } label: {
                    Image(systemName: "pencil")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(ColorTokens.accent)
                }
                .disabled(viewModel.mutationsDisabled)
            }
        }
        .interactiveDismissDisabled(viewModel.preventsDismissal)
        .sheet(isPresented: $viewModel.isEditing, onDismiss: viewModel.editSheetDidDismiss) {
            NavigationStack {
                ItemEditFormView(viewModel: viewModel)
            }
        }
        .alert("Удалить подписку?", isPresented: $viewModel.showDeleteConfirmation) {
            Button("Удалить", role: .destructive) {
                deleteAndDismiss()
            }
            Button("Отменить", role: .cancel) { }
        } message: {
            Text("«\(viewModel.item.title)» будет удалена без возможности восстановления.")
        }
        .alert(
            viewModel.actionFailure?.intent.failureTitle ?? String(localized: "itemDetails.reminders.title"),
            isPresented: detailsAlertBinding
        ) {
            if let failure = viewModel.actionFailure {
                if failure.canRetry {
                    Button(String(localized: "Повторить")) { run(failure.intent) }
                }
                Button(failure.kind == .invalidInput
                    ? String(localized: "itemDetails.action.correct") : String(localized: "ОК"), role: .cancel) {
                    viewModel.dismissActionFailure()
                }
            } else {
                if viewModel.canRetryReminders {
                    Button(String(localized: "itemDetails.reminders.retry")) {
                        Task { await viewModel.retryReminders() }
                    }
                }
                Button(viewModel.hasPersistedDeletion
                    ? String(localized: "itemDetails.action.continue") : String(localized: "ОК")) {
                    viewModel.acknowledgeReminderIssue()
                }
            }
        } message: {
            Text(viewModel.actionFailure?.message ?? viewModel.reminderMessage)
        }
        .onChange(of: viewModel.isDeleted) { _, deleted in
            if deleted { dismiss() }
        }
        .onAppear { viewModel.refreshNextScheduledCharge() }
    }

    // MARK: - Display Helpers
    // These live in the View — they map domain state to presentation types
    // so that ItemDetailsViewModel stays SwiftUI-free.

    private var cycleLabel: AmountLabel.CycleLabel {
        RecurringItemFormatter.cycleLabel(for: viewModel.item.billingCycle)
    }

    private var renewalInfo: (icon: String, value: String) {
        switch viewModel.renewalDisplay {
        case .renewing:
            return ("arrow.clockwise", String(localized: "Автоматически"))
        case .endingSoon(let days):
            let text = days == 0
                ? String(localized: "Истекает сегодня")
                : String(localized: "Истекает через \(days) дн.")
            return ("calendar.badge.minus", text)
        case .expired:
            return ("xmark.circle", String(localized: "Завершена"))
        }
    }

    private var statusColors: (text: Color, tint: Color) {
        let tint: Color
        switch viewModel.item.status {
        case .active: tint = ColorTokens.successForeground
        case .dueSoon, .dueToday: tint = ColorTokens.warningForeground
        case .overdue, .failed: return (ColorTokens.componentSecondary, ColorTokens.error)
        case .trial: tint = ColorTokens.infoForeground
        case .paused, .cancelled, .archived: tint = ColorTokens.componentSecondary
        }
        return (tint, tint)
    }

    private var statusIcon: String {
        switch viewModel.item.status {
        case .active:    "checkmark.circle.fill"
        case .dueSoon:   "clock.fill"
        case .dueToday:  "exclamationmark.circle.fill"
        case .overdue:   "exclamationmark.triangle.fill"
        case .trial:     "clock.badge.checkmark.fill"
        case .failed:    "xmark.circle.fill"
        case .cancelled: "minus.circle.fill"
        case .paused:    "pause.circle.fill"
        case .archived:  "archivebox.fill"
        }
    }

    // MARK: - Hero Section

    private var heroSection: some View {
        VStack(spacing: Spacing.sm) {
            Group {
                if let provider = viewModel.item.providerTemplate {
                    ProviderIcon(provider: provider, size: .large)
                } else {
                    ProviderIcon(category: viewModel.item.category, size: .large)
                }
            }

            Text(viewModel.item.title)
                .font(.system(size: heroTitleSize))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(ColorTokens.componentPrimary)

            AmountLabel(
                viewModel.item.amount,
                currency: viewModel.item.currencyCode,
                size: .detailHero,
                cycle: cycleLabel,
                tint: ColorTokens.componentPrimary,
                cycleTint: ColorTokens.componentSupporting
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.md)
    }

    // MARK: - Status Badge

    static func statusTintOpacity(for status: ItemStatus) -> Double {
        switch status {
        case .overdue, .failed: 0.03
        default: 0.12
        }
    }

    private var statusBadge: some View {
        let colors = statusColors
        let tintOpacity = Self.statusTintOpacity(for: viewModel.item.status)
        let icon = Image(systemName: statusIcon)
            .font(Typography.captionMedium)
            .foregroundStyle(colors.tint)
            .accessibilityHidden(true)
        let title = Text(viewModel.item.status.displayName)
            .font(.system(size: statusTextSize, weight: .semibold))
            .foregroundStyle(colors.text)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.xxs) {
                icon
                title
            }
            .fixedSize()
            .padding(.horizontal, Spacing.sm)

            VStack(spacing: Spacing.xxs) {
                icon
                title
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Spacing.sm)
        }
        .padding(.vertical, Spacing.xxs)
        .background(colors.tint.opacity(tintOpacity), in: Capsule())
        .frame(maxWidth: .infinity)
    }

    // MARK: - Info Card

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(String(localized: "Информация"))

            PremiumCard {
                VStack(spacing: 0) {
                    infoRow(
                        icon: "repeat",
                        label: "Цикл",
                        value: viewModel.item.billingCycle.displayName
                    )

                    Divider().padding(.leading, infoRowInset)

                    infoRow(
                        icon: "calendar",
                        label: "itemDetails.nextScheduledCharge.label",
                        value: viewModel.formattedNextCharge
                    )

                    Divider().padding(.leading, infoRowInset)

                    infoRow(
                        icon: renewalInfo.icon,
                        label: "Продление",
                        value: renewalInfo.value
                    )

                    Divider().padding(.leading, infoRowInset)

                    infoRow(
                        icon: "calendar.badge.clock",
                        label: "Дата начала",
                        value: viewModel.formattedStartDate
                    )

                    Divider().padding(.leading, infoRowInset)

                    infoRow(
                        icon: viewModel.item.category.systemIconName,
                        label: "Категория",
                        value: viewModel.item.category.displayName
                    )

                    Divider().padding(.leading, infoRowInset)

                    infoRow(
                        icon: viewModel.item.itemType.systemIconName,
                        label: "Тип",
                        value: viewModel.item.itemType.displayName
                    )

                    Divider().padding(.leading, infoRowInset)

                    infoRow(
                        icon: "banknote",
                        label: "Валюта",
                        value: viewModel.item.currencyCode
                    )

                    Divider().padding(.leading, infoRowInset)

                    infoRow(
                        icon: "bell",
                        label: "Напоминание",
                        value: viewModel.item.chargeReminder.displayName
                    )

                    if viewModel.item.trialEndDate != nil {
                        Divider().padding(.leading, infoRowInset)

                        infoRow(
                            icon: "bell.badge",
                            label: "itemDetails.trialReminder.short",
                            value: viewModel.item.trialReminder.displayName
                        )
                    }
                    if viewModel.item.renewalDecisionDeadline != nil {
                        Divider().padding(.leading, infoRowInset)
                        infoRow(
                            icon: "calendar.badge.clock",
                            label: "renewalControl.details.deadline",
                            value: viewModel.formattedRenewalDecisionDeadline
                        )
                        Divider().padding(.leading, infoRowInset)
                        infoRow(
                            icon: "bell",
                            label: "renewalControl.details.reminder",
                            value: viewModel.item.renewalDecisionReminderEnabled
                                ? String(localized: "renewalControl.details.configured")
                                : String(localized: "renewalControl.details.off")
                        )
                    }
                }
            }
        }
    }

    // MARK: - Cost Card

    private var costCard: some View {
        let monthly = formattedCost(viewModel.normalizedMonthlyAmount)
        let annual = formattedCost(viewModel.normalizedAnnualAmount)
        let width = scrollWidth.map { $0 - 2 * Spacing.lg }
        let font = UIFont.monospacedSystemFont(ofSize: 24, weight: .regular)

        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(String(localized: "Стоимость"))

            if let width, Self.costsFitSideBySide(monthly: monthly, annual: annual, width: width) {
                let halfWidth = (width - Spacing.sm) / 2
                HStack(alignment: .top, spacing: Spacing.sm) {
                    costMetric("В месяц", value: monthly, font: font, fittingWidth: nil)
                        .frame(width: halfWidth)
                    costMetric("В год", value: annual, font: font, fittingWidth: nil)
                        .frame(width: halfWidth)
                }
            } else {
                let amountWidth = width.map { $0 - 2 * Spacing.md }
                costMetric("В месяц", value: monthly, font: font, fittingWidth: amountWidth)
                costMetric("В год", value: annual, font: font, fittingWidth: amountWidth)
            }
        }
    }

    static func costsFitSideBySide(monthly: String?, annual: String?, width: CGFloat) -> Bool {
        let amountWidth = (width - Spacing.sm) / 2 - 2 * Spacing.md
        let font = UIFont.monospacedSystemFont(ofSize: 24, weight: .regular)
        return amountWidth > 0 && [monthly, annual].compactMap { $0 }.allSatisfy {
            RecurringCostAmount.width(of: $0, font: font) <= amountWidth
        }
    }

    private func formattedCost(_ amount: Decimal?) -> String? {
        amount.map {
            NormalizedMoneyFormatter.string(amount: $0, currencyCode: viewModel.item.currencyCode)
                .replacingOccurrences(of: "\u{00A0}", with: "\u{202F}")
        }
    }

    private func costMetric(
        _ title: LocalizedStringKey, value: String?, font: UIFont, fittingWidth: CGFloat?
    ) -> some View {
        PremiumCard(.elevated) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(title)
                    .overlineStyle()
                if let value {
                    RecurringCostAmount(value: value, font: font, fittingWidth: fittingWidth)
                        .foregroundStyle(ColorTokens.textPrimary)
                } else {
                    Text("normalization.unavailable")
                        .font(Typography.footnote)
                        .foregroundStyle(ColorTokens.textSecondary)
                }
            }
        }
    }

    // MARK: - Note Card

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(String(localized: "Заметка"))

            PremiumCard {
                Text(viewModel.item.note)
                    .font(Typography.body)
                    .foregroundStyle(ColorTokens.textSecondary)
            }
        }
    }

    // MARK: - Trial Warning

    private var trialWarning: some View {
        InsightCard(
            icon: "clock.badge.exclamationmark",
            title: String(localized: "Пробный период"),
            subtitle: RecurringItemFormatter.trialSubtitle(for: viewModel.item, today: viewModel.today),
            severity: trialSeverity
        )
    }

    private var trialSeverity: InsightCard.Severity {
        guard let days = viewModel.daysUntilTrialEnd else { return .info }
        if days <= 1 { return .critical }
        if days <= 3 { return .warning }
        return .info
    }

    // MARK: - Actions Section

    private var actionsSection: some View {
        VStack(spacing: Spacing.xs) {
            actionButton(
                title: String(localized: "Редактировать"),
                icon: "pencil",
                color: ColorTokens.accent
            ) {
                viewModel.startEditing()
            }

            if let intent = viewModel.pauseResumeIntent {
                actionButton(
                    title: intent == .resume
                        ? String(localized: "Возобновить")
                        : String(localized: "Приостановить"),
                    icon: intent == .resume ? "play.fill" : "pause.fill",
                    color: ColorTokens.warningForeground
                ) {
                    run(intent)
                }
            }

            if viewModel.item.status != .archived {
                actionButton(
                    title: String(localized: "Архивировать"),
                    icon: "archivebox",
                    color: ColorTokens.componentSecondary
                ) {
                    run(.archive)
                }
            }

            actionButton(
                title: String(localized: "Удалить"),
                icon: "trash",
                color: ColorTokens.componentSecondary,
                isDestructive: true
            ) {
                viewModel.showDeleteConfirmation = true
            }
        }
        .padding(.top, Spacing.sm)
        .disabled(viewModel.mutationsDisabled)
    }

    // MARK: - Helpers

    private func infoRow(icon: String, label: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: icon)
                .font(Typography.body)
                .foregroundStyle(ColorTokens.accent)
                .frame(width: 24, alignment: .center)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.sm) {
                    Text(label)
                        .fixedSize()
                    Spacer(minLength: Spacing.sm)
                    Text(value)
                        .fixedSize()
                        .font(Typography.bodyMedium)
                        .foregroundStyle(ColorTokens.componentPrimary)
                }
                VStack(alignment: .leading, spacing: Spacing.xxxs) {
                    Text(label)
                    Text(value)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(ColorTokens.componentPrimary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .font(Typography.body)
            .foregroundStyle(ColorTokens.componentSecondary)
        }
        .padding(.vertical, Spacing.xs)
    }

    private let infoRowInset: CGFloat = 24 + Spacing.sm

    private func actionButton(
        title: String,
        icon: String,
        color: Color,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: icon)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(isDestructive ? ColorTokens.error : color)
                    .frame(width: 24)
                    .background(isDestructive ? ColorTokens.componentCanvas : .clear, in: Circle())

                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(color)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(Typography.caption)
                    .foregroundStyle(ColorTokens.textTertiary)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
            .background(ColorTokens.componentSurface, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        }
        .buttonStyle(.plain)
    }

    private var detailsAlertBinding: Binding<Bool> {
        Binding(
            get: {
                viewModel.canPresentDetailsAlert &&
                    (viewModel.actionFailure != nil || viewModel.isReminderAlertPresented)
            },
            set: { presented in
                if !presented {
                    viewModel.dismissActionFailure()
                    viewModel.dismissReminderAlert()
                }
            }
        )
    }

    private func deleteAndDismiss() { run(.delete) }

    private func run(_ intent: ItemDetailsViewModel.ActionIntent) {
        Task {
            do {
                if try await viewModel.perform(intent) {
                    if intent == .delete { HapticEngine.success() }
                    else { HapticEngine.selection() }
                }
            } catch {
                HapticEngine.error()
            }
        }
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        ItemDetailsView(
            viewModel: ItemDetailsViewModel(
                item: RecurringItem(
                    title: "YouTube Premium",
                    providerID: "youtube_premium",
                    providerName: "YouTube Premium",
                    category: .video,
                    amount: 299,
                    currencyCode: "RUB",
                    billingCycle: .monthly,
                    nextChargeDate: Calendar.current.date(byAdding: .day, value: 5, to: .now)!,
                    note: "Семейная подписка, 6 аккаунтов"
                ),
                repositories: RepositoryContainer(
                    context: try! SorenModelContainer.inMemory().mainContext
                ),
                exchangeRateProvider: StaticExchangeRateProvider()
            )
        )
    }
}
