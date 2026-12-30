import SwiftUI

// MARK: - Root View

/// App shell: tab content + context chrome for non-Overview destinations +
/// the native Liquid Glass navigation shared by all tabs.
struct RootView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppState.self) private var appState
    @State private var selectedTab: AppTab = Self.initialTab
    @State private var visitedTabs: Set<AppTab> = [Self.initialTab]
    @State private var activeSheet: ActiveSheet?

    private static var initialTab: AppTab {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--calendar-stress-scenario")
            || (arguments.contains("--calendar-layout-scenario") && arguments.contains("--calendar-start")) {
            return .calendar
        }
        if arguments.contains("--subscriptions-scenario") {
            return .subscriptions
        }
        #endif
        return .overview
    }

    /// Maximum width of the floating pill container (pill body + horizontal padding).
    /// Prevents the pill from spanning the full screen width on iPad and Mac.
    /// On any iPhone (max 430 pt wide) this cap is never reached.
    private let floatingPillMaxWidth: CGFloat = 440

    /// Binding that marks a tab as visited before switching to it, ensuring both
    /// state mutations land in the same render cycle (no blank-frame flicker).
    private var tabBinding: Binding<AppTab> {
        Binding(
            get: { selectedTab },
            set: { tab in
                if selectedTab != tab, visitedTabs.contains(tab) {
                    container.reactivate(tab)
                }
                visitedTabs.insert(tab)
                selectedTab = tab
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                ForEach(AppTab.allCases) { tab in
                    // Opacity wrapper always exists — preserves crossfade animation.
                    // Content is created only on first visit and kept alive thereafter.
                    Group {
                        if visitedTabs.contains(tab) {
                            tabDestination(tab)
                        }
                    }
                    .opacity(selectedTab == tab ? 1 : 0)
                    .animation(.easeInOut(duration: 0.16), value: selectedTab)
                    .allowsHitTesting(selectedTab == tab)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            SorenFloatingPill(selectedTab: tabBinding)
                .padding(.horizontal, Spacing.xs)
                .padding(.top, Spacing.xxs)
                .padding(.bottom, 7)
                .frame(maxWidth: floatingPillMaxWidth)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .background {
            if selectedTab == .overview || selectedTab == .subscriptions || selectedTab == .calendar || selectedTab == .insights {
                SoftClubColor.canvas.ignoresSafeArea()
            } else {
                ColorTokens.background.ignoresSafeArea()
            }
        }
        .environment(\.addSubscriptionAction, AddSubscriptionAction {
            activeSheet = .addSubscription(container.makeAddSubscriptionViewModel())
        })
        .environment(\.navigateToItem, NavigateToItemAction { activeSheet = .itemDetails($0) })
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { container.reactivate(selectedTab) }
        }
        .sheet(item: $activeSheet, onDismiss: { container.itemsVersion += 1 }, content: sheetContent)
    }

    // MARK: - Tab Router

    @ViewBuilder
    private func tabDestination(_ tab: AppTab) -> some View {
        switch tab {
        case .overview:      HomeView()
        case .subscriptions:
            TabView {
                NavigationStack {
                    LibraryView()
                        .toolbar(.hidden, for: .tabBar)
                }
            }
        case .calendar:      CalendarView()
        case .insights:      AnalyticsView()
        }
    }

    // MARK: - Sheet Router

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .itemDetails(let item):
            NavigationStack {
                ItemDetailsView(
                    viewModel: container.makeItemDetailsViewModel(item: item)
                )
            }
        case .addSubscription(let viewModel):
            NavigationStack {
                ProviderPickerView(
                    viewModel: viewModel
                )
            }
        }
    }

    // MARK: - Per-tab trailing actions

    @ViewBuilder
    private var contextBarTrailing: some View {
        switch selectedTab {
        case .overview:
            EmptyView()
        case .subscriptions, .calendar, .insights:
            EmptyView()
        }
    }
}

// Allocated once at file scope — static stored properties are not allowed in generic types.
// DateFormatter is expensive (~1ms) to create; keeping one instance eliminates per-render cost.
private let _sorenMonthYearFormatter: DateFormatter = {
    PresentationLocale.dateFormatter(template: "LLLL yyyy")
}()

// MARK: - Active Sheet

private enum ActiveSheet: Identifiable {
    case itemDetails(RecurringItem)
    case addSubscription(AddSubscriptionViewModel)

    var id: String {
        switch self {
        case .itemDetails(let item): "item-\(item.id.uuidString)"
        case .addSubscription:       "add"
        }
    }
}

// MARK: - Context Bar

/// Minimal top header: contextual title + per-tab trailing actions.
private struct SorenContextBar<Trailing: View>: View {
    let tab: AppTab
    @ViewBuilder let trailing: () -> Trailing

    private var contextTitle: String {
        switch tab {
        case .calendar:
            return _sorenMonthYearFormatter
                .string(from: .now)
                .capitalized(with: PresentationLocale.current)
        default:
            return tab.title
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                ForEach(AppTab.allCases) { t in
                    let title = t == .calendar ? contextTitle : t.title
                    Text(verbatim: title)
                        .font(Typography.headline)
                        .foregroundStyle(ColorTokens.textPrimary)
                        .opacity(tab == t ? 1 : 0)
                        .scaleEffect(tab == t ? 1 : 0.94, anchor: .leading)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: tab)

            Spacer()

            trailing()
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                .animation(.easeInOut(duration: 0.18), value: tab)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.sm)
        .background {
            ColorTokens.surface
                .overlay(alignment: .bottom) {
                    ColorTokens.separator.frame(height: 0.5)
                }
                .ignoresSafeArea(edges: .top)
        }
    }
}

// MARK: - Floating Pill (pure navigator)

/// Four real destinations inside one native Liquid Glass navigation body.
private struct SorenFloatingPill: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    @Binding var selectedTab: AppTab

    private var forceOpaque: Bool { reduceTransparency || colorSchemeContrast == .increased }
    private let shape = RoundedRectangle(cornerRadius: 33)

    var body: some View {
        if forceOpaque {
            tabItems.background(SoftClubColor.glassControlSurface, in: shape)
        } else if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 6) {
                tabItems.glassEffect(.regular, in: shape)
            }
        } else {
            tabItems.background(.thinMaterial, in: shape)
        }
    }

    private var tabItems: some View {
        FloatingPillLayout {
            ForEach(AppTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(6)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let isActive = selectedTab == tab

        return Button {
            withAnimation(MotionTokens.snappy) { selectedTab = tab }
            HapticEngine.selection()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: isActive ? tab.activeIcon : tab.icon)
                    .font(.system(size: 17, weight: isActive ? .semibold : .regular))
                    .frame(height: 19)
                    .accessibilityHidden(true)
                Text(verbatim: tab.title)
                    .font(.system(size: 11, weight: .medium))
                    .fixedSize()
            }
            .foregroundStyle(isActive ? SoftClubColor.textPrimary : ColorTokens.componentSecondary)
            .padding(.horizontal, Spacing.xxxs)
            .padding(.vertical, Spacing.xxs)
            .frame(maxWidth: .infinity, minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(SelectedNavigationGlass(isSelected: isActive, forceOpaque: forceOpaque, colorScheme: colorScheme))
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityShowsLargeContentViewer {
            Label { Text(verbatim: tab.title) } icon: {
                Image(systemName: isActive ? tab.activeIcon : tab.icon)
            }
        }
    }
}

/// Keeps four stable targets and gives long labels their intrinsic width when needed.
struct FloatingPillLayout: Layout {
    static func widths(for minimums: [CGFloat], available: CGFloat) -> [CGFloat]? {
        guard let largest = minimums.max() else { return [] }
        let minimumWidth = minimums.reduce(0, +)
        guard available >= minimumWidth else { return nil }
        let equal = available / CGFloat(minimums.count)
        if equal >= largest { return minimums.map { _ in equal } }
        let extra = (available - minimumWidth) / CGFloat(minimums.count)
        return minimums.map { $0 + extra }
    }

    static func contentWidth(available: CGFloat, minimumWidth: CGFloat) -> CGFloat {
        // The parent has already reserved the fixed outer margins and pill padding.
        // Spend only the surplus on the remaining portion of the preferred margins.
        let additionalInsets = min(2 * (Spacing.lg - Spacing.xs), max(0, available - max(300, minimumWidth)))
        return available - additionalInsets
    }

    private func minimumWidths(_ subviews: Subviews) -> [CGFloat] {
        subviews.map {
            max(44, ceil($0.sizeThatFits(.unspecified).width))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let gaps = Spacing.xxxs * CGFloat(max(0, subviews.count - 1))
        let natural = minimumWidths(subviews).reduce(0, +) + gaps
        let available = max(natural, proposal.width ?? natural)
        return CGSize(width: Self.contentWidth(available: available, minimumWidth: natural), height: 54)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let gaps = Spacing.xxxs * CGFloat(max(0, subviews.count - 1))
        let available = bounds.width - gaps
        // The layout reports at least its intrinsic width before SwiftUI places it.
        // Allow subpixel rounding of the proposal without exceeding the bounds.
        let widths = Self.widths(for: minimumWidths(subviews), available: available)
            ?? subviews.map { _ in max(0, available) / CGFloat(subviews.count) }
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + Spacing.xxxs
        }
    }
}

private struct SelectedNavigationGlass: ViewModifier {
    let isSelected: Bool
    let forceOpaque: Bool
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if !isSelected {
            content
        } else if forceOpaque {
            content.background {
                Capsule().fill(SoftClubColor.elevatedSurface)
                    .overlay { Capsule().fill(ColorTokens.filledControl.opacity(colorScheme == .dark ? 0.18 : 0.08)) }
            }
        } else if #available(iOS 26, *) {
            let glass = Glass.regular.interactive()
            if colorScheme == .dark {
                content.glassEffect(glass.tint(ColorTokens.filledControl.opacity(0.24)), in: .capsule)
            } else {
                content.glassEffect(glass, in: .capsule)
            }
        } else {
            content.background(SoftClubColor.elevatedSurface.opacity(0.85), in: Capsule())
        }
    }
}

// MARK: - AddSubscription Environment Action

@MainActor
struct AddSubscriptionAction: Sendable {
    let trigger: @MainActor () -> Void
    func callAsFunction() { trigger() }
}

private struct AddSubscriptionActionKey: EnvironmentKey {
    static let defaultValue = AddSubscriptionAction(trigger: {})
}

extension EnvironmentValues {
    var addSubscriptionAction: AddSubscriptionAction {
        get { self[AddSubscriptionActionKey.self] }
        set { self[AddSubscriptionActionKey.self] = newValue }
    }
}

// MARK: - NavigateToItem Environment Action

@MainActor
struct NavigateToItemAction: Sendable {
    let trigger: @MainActor (RecurringItem) -> Void
    func callAsFunction(_ item: RecurringItem) { trigger(item) }
}

private struct NavigateToItemActionKey: EnvironmentKey {
    static let defaultValue = NavigateToItemAction(trigger: { _ in })
}

extension EnvironmentValues {
    var navigateToItem: NavigateToItemAction {
        get { self[NavigateToItemActionKey.self] }
        set { self[NavigateToItemActionKey.self] = newValue }
    }
}

// MARK: - Tab Definition

enum AppTab: String, CaseIterable, Identifiable {
    case overview
    case subscriptions
    case calendar
    case insights

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview:      String(localized: "Обзор")
        case .subscriptions: String(localized: "Подписки")
        case .calendar:      String(localized: "Календарь")
        case .insights:      String(localized: "Аналитика")
        }
    }

    var icon: String {
        switch self {
        case .overview:      "house"
        case .subscriptions: "list.bullet"
        case .calendar:      "calendar"
        case .insights:      "chart.bar"
        }
    }

    var activeIcon: String {
        switch self {
        case .overview:      "house.fill"
        case .subscriptions: "list.bullet"
        case .calendar:      "calendar"
        case .insights:      "chart.bar.fill"
        }
    }
}

// MARK: - Preview

#Preview {
    RootView()
        .environment(
            AppContainer(modelContext: try! SorenModelContainer.inMemory().mainContext)
        )
}
