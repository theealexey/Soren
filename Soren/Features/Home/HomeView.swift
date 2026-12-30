import SwiftUI
import UIKit

// MARK: - Production Overview

struct HomeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.addSubscriptionAction) private var addSubscription
    @Environment(\.navigateToItem) private var navigateToItem

    @State private var viewModel: HomeViewModel?

    var body: some View {
        ZStack {
            SoftClubOverviewCanvas()
                .ignoresSafeArea()

            if let viewModel {
                content(viewModel)
            } else {
                LoadingStateView()
            }
        }
        .task(id: container.refreshIdentity(for: .overview)) {
            let viewModel: HomeViewModel
            if let existing = self.viewModel {
                viewModel = existing
            } else {
                let created = container.makeHomeViewModel()
                self.viewModel = created
                viewModel = created
            }
            await viewModel.load(forceReload: true)
        }
    }

    @ViewBuilder
    private func content(_ viewModel: HomeViewModel) -> some View {
        if viewModel.hasError {
            ErrorStateView(
                message: "Не удалось загрузить данные",
                retryAction: {
                    Task { await viewModel.load(forceReload: true) }
                }
            )
        } else if !viewModel.isLoaded {
            LoadingStateView()
        } else {
            overview(viewModel)
        }
    }

    private func overview(_ viewModel: HomeViewModel) -> some View {
        GeometryReader { geometry in
            let contentWidth = max(0, geometry.size.width - 40)
            ScrollView {
                if #available(iOS 26, *) {
                    GlassEffectContainer(spacing: 0) {
                        overviewZones(viewModel, contentWidth: contentWidth)
                    }
                } else {
                    overviewZones(viewModel, contentWidth: contentWidth)
                }
            }
            .defaultScrollAnchor(.top)
            .scrollIndicators(.hidden)
        }
    }

    private func overviewZones(_ viewModel: HomeViewModel, contentWidth: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            OverviewHeader(monthLabel: viewModel.monthLabel, addAction: addSubscription)
                .padding(.bottom, 20)

            MonthlyPlanHeroView(
                presentation: viewModel.monthlyPlan,
                status: viewModel.planStatus,
                monthSchedule: viewModel.monthSchedule,
                contentWidth: max(0, contentWidth - 40)
            )

            UpcomingChargesSectionView(
                presentation: viewModel.upcoming,
                contentWidth: max(0, contentWidth - 32),
                onSelectItem: { navigateToItem($0) }
            )
            .padding(.top, 24)

            OverviewStatusTiles(counts: viewModel.statusCounts)
                .padding(.top, 16)
        }
        .frame(width: contentWidth, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 24)
    }
}

// MARK: - Canvas and Header

private struct SoftClubOverviewCanvas: View {
    var body: some View {
        SoftClubColor.canvas
    }
}

private struct OverviewHeader: View {
    @ScaledMetric(relativeTo: .title) private var monthTitleSize: CGFloat = 28

    let monthLabel: String
    let addAction: AddSubscriptionAction

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Text(verbatim: monthLabel)
                .font(.system(size: monthTitleSize, weight: .semibold))
                .foregroundStyle(SoftClubColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 12)

            AddSubscriptionGlassControl(action: addAction)
        }
        .frame(minHeight: 48)
    }
}

private struct AddSubscriptionGlassControl: View {
    let action: AddSubscriptionAction

    var body: some View {
        Button {
            HapticEngine.selection()
            action()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(SoftClubColor.textPrimary)
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .softClubInteractiveGlass(in: Circle())
        .accessibilityLabel(String(localized: "Добавить подписку"))
    }
}

// MARK: - Monthly Plan Hero

private struct MonthlyPlanHeroView: View {
    @ScaledMetric(relativeTo: .largeTitle) private var plannedAmountSize: CGFloat = 46
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var countSize: CGFloat = 16

    let presentation: MonthlyPlanHeroPresentation
    let status: MetricStatus
    let monthSchedule: MonthSchedulePresentation?
    let contentWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch presentation.primaryStyle {
            case .financialValue:
                financialContent
            case .statement:
                statementContent
            }

            if presentation.primaryStyle == .financialValue {
                diagnostics.padding(.top, status.lines.isEmpty ? 0 : 8)
            }
            Spacer(minLength: 0)

            if let monthSchedule {
                MonthScheduleRailView(presentation: monthSchedule, width: contentWidth)
            }
        }
        .frame(minHeight: 144, alignment: .topLeading)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(OverviewSurface(role: .hero))
    }

    private var financialContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: presentation.title)
                .font(.system(size: labelSize, weight: .semibold))
                .foregroundStyle(SoftClubColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            RecurringCostAmount(
                value: presentation.primary,
                font: .monospacedDigitSystemFont(ofSize: plannedAmountSize, weight: .regular),
                fittingWidth: contentWidth
            )
                .foregroundStyle(SoftClubColor.textPrimary)
                .padding(.top, 8)

            Text(verbatim: presentation.leadingSupport)
                .font(.system(size: countSize))
                .monospacedDigit()
                .foregroundStyle(SoftClubColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
        .accessibilityElement(children: .combine)
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(status.lines, id: \.self) { line in
                Text(verbatim: line)
                    .font(.subheadline)
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statementContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: status.isPending ? presentation.title : presentation.primary)
                .font(.title3.weight(.medium))
                .foregroundStyle(SoftClubColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if !status.lines.isEmpty {
                diagnostics
            } else if !presentation.leadingSupport.isEmpty {
                Text(verbatim: presentation.leadingSupport)
                    .font(.subheadline)
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Passive Overview Surfaces

struct OverviewSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    enum Role: Equatable {
        case hero, upcoming, statusTile

        var cornerRadius: CGFloat {
            switch self {
            case .hero: 24
            case .upcoming: 20
            case .statusTile: 16
            }
        }
    }

    let role: Role

    private var usesOpaquePresentation: Bool {
        reduceTransparency || colorSchemeContrast == .increased
    }

    private var highlightOpacity: Double {
        guard !usesOpaquePresentation else { return 0 }
        let heroOpacity = colorScheme == .dark ? 0.06 : 0.04
        switch role {
        case .hero: return heroOpacity
        case .upcoming: return 0
        case .statusTile: return heroOpacity / 2
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: role.cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        let hasShadow = role == .hero && !usesOpaquePresentation
        let shadowColor = isDark ? ShadowTokens.md.color : ShadowTokens.sm.color
        let borderWidth: CGFloat = colorSchemeContrast == .increased ? 1 : 0.5

        content
            .background {
                shape.fill(role == .hero ? SoftClubColor.elevatedSurface : SoftClubColor.surface)
                    .overlay {
                        if highlightOpacity > 0 {
                            shape.fill(LinearGradient(
                                colors: [SoftClubColor.textPrimary.opacity(highlightOpacity), .clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                        }
                    }
                    .shadow(color: hasShadow ? shadowColor : .clear,
                            radius: isDark ? 10 : 12, x: 0, y: isDark ? 4 : 5)
            }
            .overlay {
                if role != .upcoming || usesOpaquePresentation {
                    shape.strokeBorder(SoftClubColor.subtleBorder, lineWidth: borderWidth)
                }
            }
    }
}

// MARK: - Subscription State

private struct OverviewStatusTiles: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let counts: SubscriptionStatusCounts?

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 12) { tiles }
            } else {
                HStack(spacing: 12) { tiles }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var tiles: some View {
        OverviewStatusTile(label: String(localized: "Активные"), count: counts?.active)
        OverviewStatusTile(label: String(localized: "Пробные"), count: counts?.trial)
        OverviewStatusTile(label: String(localized: "На паузе"), count: counts?.paused)
    }
}

private struct OverviewStatusTile: View {
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 14
    @ScaledMetric(relativeTo: .title) private var countSize: CGFloat = 30

    let label: String
    let count: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: label)
                .font(.system(size: labelSize))
                .foregroundStyle(SoftClubColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)

            Text(verbatim: count.map { $0.formatted() } ?? "—")
                .font(.system(size: countSize, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(SoftClubColor.textPrimary)
        }
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .padding(16)
        .modifier(OverviewSurface(role: .statusTile))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            count.map { "\(label), \($0.formatted())" }
                ?? "\(label), \(String(localized: "Нет данных"))"
        )
    }
}

#Preview {
    HomeView()
        .environment(
            AppContainer(modelContext: try! SorenModelContainer.inMemory().mainContext)
        )
        .environment(AppState())
}
