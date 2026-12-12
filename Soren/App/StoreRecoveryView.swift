import SwiftUI

// MARK: - Store Recovery View

/// Shown when no store is available at startup.
struct StoreRecoveryView: View {
    let onRetry: (() -> Void)?

    var body: some View {
        VStack(spacing: Spacing.xl) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(ColorTokens.warning)

            VStack(spacing: Spacing.sm) {
                Text(onRetry == nil
                    ? LocalizedStringKey("storeRecovery.debugScenarioFailed.title")
                    : LocalizedStringKey("storeRecovery.openFailed.title"))
                    .font(Typography.title)
                    .foregroundStyle(ColorTokens.textPrimary)

                Text(onRetry == nil
                    ? LocalizedStringKey("storeRecovery.debugScenarioFailed.message")
                    : LocalizedStringKey("storeRecovery.openFailed.message"))
                    .font(Typography.body)
                    .foregroundStyle(ColorTokens.textSecondary)
                    .multilineTextAlignment(.center)
            }

            if let onRetry {
                Button(action: onRetry) {
                    Label(String(localized: "Повторить"), systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ColorTokens.background)
    }
}
