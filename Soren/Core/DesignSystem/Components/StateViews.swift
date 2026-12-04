import SwiftUI

// MARK: - Empty State

/// Shown when a list or screen has no content.
///
/// Usage:
/// ```swift
/// EmptyStateView(
///     icon: "tray",
///     title: "No subscriptions yet",
///     subtitle: "Add your first recurring payment to get started.",
///     actionTitle: "Add Item"
/// ) { /* action */ }
/// ```
struct EmptyStateView: View {
    let icon: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let actionTitle: LocalizedStringKey?
    let action: (() -> Void)?

    init(
        icon: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        actionTitle: LocalizedStringKey? = nil,
        action: (() -> Void)? = nil
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .font(Typography.emptyStateIcon)
                .foregroundStyle(ColorTokens.textTertiary)

            VStack(spacing: Spacing.xxs) {
                Text(title)
                    .font(Typography.headline)
                    .foregroundStyle(ColorTokens.componentPrimary)

                Text(subtitle)
                    .font(Typography.body)
                    .foregroundStyle(ColorTokens.componentSecondary)
                    .multilineTextAlignment(.center)
            }

            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(ColorTokens.onFilledControl)
                        .padding(.horizontal, Spacing.xl)
                        .padding(.vertical, Spacing.sm)
                        .background(ColorTokens.filledControl, in: Capsule())
                }
            }
        }
        .padding(Spacing.xxl)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Loading State

/// Centered loading indicator with optional message.
struct LoadingStateView: View {
    let message: LocalizedStringKey

    init(_ message: LocalizedStringKey = "Загрузка...") {
        self.message = message
    }

    var body: some View {
        VStack(spacing: Spacing.sm) {
            ProgressView()
                .controlSize(.large)

            Text(message)
                .font(Typography.caption)
                .foregroundStyle(ColorTokens.componentSupporting)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Error State

/// Shown when an operation fails.
struct ErrorStateView: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let retryAction: (() -> Void)?

    init(
        title: LocalizedStringKey = "Что-то пошло не так",
        message: LocalizedStringKey,
        retryAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.retryAction = retryAction
    }

    var body: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "exclamationmark.triangle")
                .font(Typography.emptyStateIcon)
                .foregroundStyle(ColorTokens.error)

            VStack(spacing: Spacing.xxs) {
                Text(title)
                    .font(Typography.headline)
                    .foregroundStyle(ColorTokens.componentPrimary)

                Text(message)
                    .font(Typography.body)
                    .foregroundStyle(ColorTokens.componentSecondary)
                    .multilineTextAlignment(.center)
            }

            if let retryAction {
                Button(action: retryAction) {
                    Text("Повторить")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(ColorTokens.onFilledControl)
                        .padding(.horizontal, Spacing.xl)
                        .padding(.vertical, Spacing.sm)
                        .background(ColorTokens.filledControl, in: Capsule())
                }
            }
        }
        .padding(Spacing.xxl)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Previews

#Preview("Empty State") {
    EmptyStateView(
        icon: "tray",
        title: "Пока нет подписок",
        subtitle: "Добавьте первый рекуррентный платёж, чтобы начать.",
        actionTitle: "Добавить"
    ) {}
    .background(ColorTokens.background)
}

#Preview("Loading State") {
    LoadingStateView("Загрузка подписок...")
        .background(ColorTokens.background)
}

#Preview("Error State") {
    ErrorStateView(
        message: "Не удалось загрузить данные. Попробуйте снова."
    ) {}
    .background(ColorTokens.background)
}
