import SwiftUI
import UIKit

// MARK: - Library View

/// Production Subscriptions collection backed by LibraryViewModel.
struct LibraryView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.addSubscriptionAction) private var addSubscription
    @Environment(\.navigateToItem) private var navigateToItem
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 28
    @ScaledMetric(relativeTo: .subheadline) private var sectionTitleSize: CGFloat = 15
    @State private var viewModel: LibraryViewModel?
    @State private var pendingDeleteItem: RecurringItem?

    var body: some View {
        Group {
            if let viewModel {
                libraryContent(viewModel)
            } else {
                libraryStateContent { LoadingStateView() }
            }
        }
        .background(SoftClubColor.canvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .toolbar { libraryToolbar }
        .tint(SoftClubColor.textPrimary)
        .task(id: container.refreshIdentity(for: .subscriptions)) {
            if viewModel == nil { viewModel = container.makeLibraryViewModel() }
            viewModel?.load()
        }
        .alert(
            "Удалить подписку?",
            isPresented: Binding(
                get: { pendingDeleteItem != nil },
                set: { if !$0 { pendingDeleteItem = nil } }
            )
        ) {
            Button("Удалить", role: .destructive) {
                if let item = pendingDeleteItem, let viewModel {
                    Task {
                        if await viewModel.deleteItem(item) {
                            container.itemsVersion += 1
                        }
                    }
                }
                pendingDeleteItem = nil
            }
            Button("Отмена", role: .cancel) {
                pendingDeleteItem = nil
            }
        } message: {
            if let item = pendingDeleteItem {
                Text("«\(item.title)» будет удалена без возможности восстановления.")
            }
        }
        .alert(
            "Ошибка",
            isPresented: deleteErrorBinding
        ) {
            if let viewModel, let item = failedDeleteItem(in: viewModel) {
                Button("Повторить") {
                    retryDelete(item, using: viewModel)
                }
            }
            Button("ОК", role: .cancel) {
                viewModel?.dismissError()
            }
        } message: {
            Text("Не удалось удалить подписку")
        }
    }

    // MARK: - Root Header

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        if !dynamicTypeSize.isAccessibilitySize {
            if #available(iOS 26, *) {
                ToolbarItem(placement: .topBarLeading) { rootTitle }
                    .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) { addButton }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { rootTitle }
                ToolbarItem(placement: .topBarTrailing) { addButton }
            }
        }
    }

    private var rootTitle: some View {
        Text("Подписки")
            .font(.system(size: titleSize, weight: .semibold))
            .foregroundStyle(SoftClubColor.textPrimary)
            .fixedSize(
                horizontal: !dynamicTypeSize.isAccessibilitySize,
                vertical: dynamicTypeSize.isAccessibilitySize
            )
            .accessibilityAddTraits(.isHeader)
    }

    private var accessibilityHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.sm) {
                rootTitle.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                addButton
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                rootTitle
                addButton.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var addButton: some View {
        Button {
            HapticEngine.selection()
            addSubscription()
        } label: {
            Label("Добавить подписку", systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(SoftClubColor.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .softClubInteractiveGlass(in: Circle())
    }

    // MARK: - Content

    @ViewBuilder
    private func libraryContent(_ vm: LibraryViewModel) -> some View {
        Group {
            if vm.failedAction == .load {
                libraryStateContent {
                    ErrorStateView(message: "Не удалось загрузить подписки") {
                        vm.load()
                    }
                }
            } else if !vm.isLoaded {
                libraryStateContent { LoadingStateView() }
            } else {
                loadedLibrary(vm)
            }
        }
        .task(id: vm.aggregationRevision) { [revision = vm.aggregationRevision] in
            await vm.refreshCurrencyAggregation(revision: revision)
        }
    }

    @ViewBuilder
    private func libraryStateContent<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    accessibilityHeader
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                    content()
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        } else {
            content()
        }
    }

    @ViewBuilder
    private func loadedLibrary(_ vm: LibraryViewModel) -> some View {
        @Bindable var vm = vm

        let content = Group {
            if vm.allItems.isEmpty {
                libraryStateContent { emptyLibrary }
            } else {
                populatedLibrary(vm)
            }
        }
        .searchable(
            text: $vm.searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text("Поиск подписок")
        )

        if #available(iOS 26, *) {
            content.searchToolbarBehavior(.minimize)
        } else {
            content
        }
    }

    private func populatedLibrary(_ vm: LibraryViewModel) -> some View {
        List {
            collectionHeader(vm)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(
                    top: 0,
                    leading: 20,
                    bottom: 0,
                    trailing: 20
                ))

            if vm.sections.allSatisfy({ $0.items.isEmpty }) {
                noResults(vm)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(
                        top: 0,
                        leading: 20,
                        bottom: 0,
                        trailing: 20
                    ))
            } else {
                subscriptionSections(vm)
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .scrollDismissesKeyboard(.immediately)
        .scrollContentBackground(.hidden)
        .background(SoftClubColor.canvas)
        .refreshable {
            await vm.refresh()
        }
    }

    private func collectionHeader(_ vm: LibraryViewModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityHeader
            }
            collectionControls(vm)
            if vm.activeFilter != .archived {
                summary(vm)
            }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            SoftClubColor.subtleSeparator
                .frame(height: colorSchemeContrast == .increased ? 1 : 0.5)
        }
    }

    @ViewBuilder
    private func subscriptionSections(_ vm: LibraryViewModel) -> some View {
        ForEach(vm.sections) { section in
            if let title = section.title {
                sectionLabel(title)
            }

            ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                subscriptionButton(
                    item,
                    showsSeparator: index < section.items.count - 1,
                    showsPausedStatus: section.id != LibraryViewModel.StatusFilter.paused.rawValue
                )
            }
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: sectionTitleSize, weight: .semibold))
            .foregroundStyle(SoftClubColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(
                top: Spacing.md,
                leading: 20,
                bottom: Spacing.xs,
                trailing: 20
            ))
    }

    private func subscriptionButton(
        _ item: RecurringItem,
        showsSeparator: Bool,
        showsPausedStatus: Bool
    ) -> some View {
        Button {
            navigateToItem(item)
        } label: {
            LibrarySubscriptionRow(
                item: item,
                chargeDateLabel: viewModel?.nextChargeLabel(for: item)
                    ?? String(localized: "library.nextCharge.unavailable"),
                showsPausedStatus: showsPausedStatus
            )
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(
            top: 0,
            leading: 20,
            bottom: 0,
            trailing: 20
        ))
        .overlay(alignment: .bottom) {
            if showsSeparator {
                SoftClubColor.subtleSeparator
                    .frame(height: colorSchemeContrast == .increased ? 1 : 0.5)
                    .padding(.leading, LibrarySubscriptionRow.textInset)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDeleteItem = item
            } label: {
                Label("Удалить", systemImage: "trash.fill")
            }
            .tint(nil)
        }
    }

    // MARK: - Collection Controls

    @ViewBuilder
    private func collectionControls(_ vm: LibraryViewModel) -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 8) {
                collectionControlLayout(vm)
            }
        } else {
            collectionControlLayout(vm)
        }
    }

    private func collectionControlLayout(_ vm: LibraryViewModel) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                filterMenu(vm).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: Spacing.xs)
                sortMenu(vm).fixedSize(horizontal: true, vertical: false)
            }
            VStack(spacing: Spacing.xs) {
                filterMenu(vm).frame(maxWidth: .infinity, alignment: .leading)
                sortMenu(vm).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func filterMenu(_ vm: LibraryViewModel) -> some View {
        Menu {
            ForEach(LibraryViewModel.StatusFilter.allCases) { filter in
                Button {
                    withAnimation(reduceMotion ? nil : MotionTokens.snappy) {
                        vm.activeFilter = filter
                    }
                    HapticEngine.selection()
                } label: {
                    HStack {
                        Text(filter.title)
                        if filter == vm.activeFilter {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .accessibilityAddTraits(filter == vm.activeFilter ? .isSelected : [])
            }
        } label: {
            menuLabel(vm, isFilter: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Фильтр"))
        .accessibilityValue(vm.activeFilter.title)
    }

    private func sortMenu(_ vm: LibraryViewModel) -> some View {
        Menu {
            ForEach(LibraryViewModel.SortOrder.allCases) { order in
                Button {
                    withAnimation(reduceMotion ? nil : MotionTokens.smooth) {
                        vm.sortOrder = order
                    }
                    HapticEngine.selection()
                } label: {
                    HStack {
                        Text(order.title)
                        if order == vm.sortOrder {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .accessibilityAddTraits(order == vm.sortOrder ? .isSelected : [])
            }
        } label: {
            menuLabel(vm, isFilter: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Сортировка"))
        .accessibilityValue(vm.sortOrder.title)
    }

    private func menuLabel(_ vm: LibraryViewModel, isFilter: Bool) -> some View {
        // Both menus measure the same two localized labels, allowing the wider
        // selection to determine their shared intrinsic dimensions.
        ZStack {
            menuContent(vm.activeFilter.title, icon: "line.3.horizontal.decrease")
                .hidden()
                .accessibilityHidden(true)
            menuContent(vm.sortOrder.shortTitle, icon: "arrow.up.arrow.down")
                .hidden()
                .accessibilityHidden(true)
            if isFilter {
                menuContent(vm.activeFilter.title, icon: "line.3.horizontal.decrease")
            } else {
                menuContent(vm.sortOrder.shortTitle, icon: "arrow.up.arrow.down")
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(SoftClubColor.textSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minWidth: 44, minHeight: 38)
        .softClubInteractiveGlass(in: RoundedRectangle(cornerRadius: CornerRadius.large))
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func menuContent(_ title: String, icon: String) -> some View {
        HStack(spacing: Spacing.xxs) {
            Image(systemName: icon)
            Text(verbatim: title)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Summary

    private func summary(_ vm: LibraryViewModel) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize || !vm.subtotalStatus.lines.isEmpty {
                VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? 4 : 3) {
                    if dynamicTypeSize.isAccessibilitySize {
                        summaryCount(vm)
                        summaryAmount(vm, alignment: .leading)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                summaryCount(vm).fixedSize()
                                Spacer(minLength: 12)
                                summaryAmount(vm, alignment: .trailing).fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                summaryCount(vm)
                                summaryAmount(vm, alignment: .leading)
                            }
                        }
                    }
                    ForEach(vm.subtotalStatus.lines, id: \.self) { line in
                        Text(verbatim: line)
                            .accessibilitySortPriority(vm.subtotalStatus.isPartial ? 1 : 0)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    summaryCount(vm)
                    Spacer(minLength: 12)
                    summaryAmount(vm, alignment: .trailing)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(SoftClubColor.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func summaryCount(_ vm: LibraryViewModel) -> some View {
        Text(verbatim: String(localized: "\(vm.summaryCount) подписок"))
    }

    @ViewBuilder
    private func summaryAmount(
        _ vm: LibraryViewModel,
        alignment: HorizontalAlignment
    ) -> some View {
        let status = vm.subtotalStatus
        if status.showsAmount, let aggregation = vm.filteredMonthlyAggregation {
            VStack(alignment: alignment, spacing: 3) {
                if let total = aggregation.total, total.amount > .zero || status.isPartial {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(verbatim: NormalizedMoneyFormatter.string(
                            amount: total.amount,
                            currencyCode: total.currencyCode
                        ))
                        .monospacedDigit()

                        Text(verbatim: "/")
                        Text(String(localized: "мес"))
                    }
                }
            }
        } else if !status.lines.isEmpty || vm.filteredMonthlyAggregation != nil {
            Text("—")
        }
    }

    // MARK: - States

    private func noResults(_ vm: LibraryViewModel) -> some View {
        Group {
            if !vm.searchText.isEmpty {
                Text("Ничего не найдено по запросу «\(vm.searchText)»")
            } else {
                Text("Нет подписок в категории «\(vm.activeFilter.title)»")
            }
        }
        .font(.body)
        .foregroundStyle(SoftClubColor.textSecondary)
        .frame(maxWidth: .infinity, minHeight: 120)
        .multilineTextAlignment(.center)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 12) {
            Text("Нет подписок")
                .font(.headline)
                .foregroundStyle(SoftClubColor.textPrimary)

            Text("Добавьте подписки и сервисы, чтобы отслеживать расходы и не пропускать списания.")
                .font(.body)
                .foregroundStyle(SoftClubColor.textSecondary)
                .multilineTextAlignment(.center)

            Button("Добавить") {
                addSubscription()
            }
            .buttonStyle(.bordered)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Delete Error

    private var deleteErrorBinding: Binding<Bool> {
        Binding(
            get: {
                guard let failedAction = viewModel?.failedAction else { return false }
                if case .delete = failedAction { return true }
                return false
            },
            set: { isPresented in
                if !isPresented {
                    viewModel?.dismissError()
                }
            }
        )
    }

    private func failedDeleteItem(in vm: LibraryViewModel) -> RecurringItem? {
        guard case let .delete(itemID) = vm.failedAction else { return nil }
        return vm.allItems.first { $0.id == itemID }
    }

    private func retryDelete(_ item: RecurringItem, using vm: LibraryViewModel) {
        vm.dismissError()
        Task {
            if await vm.deleteItem(item) {
                container.itemsVersion += 1
            }
        }
    }
}

// MARK: - Subscription Row

struct LibrarySubscriptionRow: View {
    static let artworkSpacing: CGFloat = Spacing.sm
    static let textInset = ProviderIcon.Size.medium.frame + artworkSpacing
    private static let minimumIdentityWidth: CGFloat = 120

    let item: RecurringItem
    let chargeDateLabel: String
    let showsPausedStatus: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var titleFontSize: CGFloat = 17

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityLayout
            } else {
                compactLayout
            }
        }
        .foregroundStyle(SoftClubColor.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Spacing.xs)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.status == .paused && !showsPausedStatus ? String(localized: "На паузе") : "", isEnabled: item.status == .paused && !showsPausedStatus)
        .accessibilityHint(String(localized: "Открыть управление подпиской"))
    }

    private var compactLayout: some View {
        let minimumWidth = Self.identityWidth(for: item.title, fontSize: titleFontSize)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Self.artworkSpacing) {
                providerArtwork
                    .accessibilityHidden(true)
                compactIdentity
                    .frame(
                        minWidth: minimumWidth,
                        idealWidth: minimumWidth,
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                amount
                    .fixedSize(horizontal: true, vertical: true)
            }

            VStack(alignment: .trailing, spacing: 6) {
                HStack(alignment: .top, spacing: Self.artworkSpacing) {
                    providerArtwork
                        .accessibilityHidden(true)
                    compactIdentity
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                amount
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    static func identityWidth(for title: String, fontSize: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        var minimum = minimumIdentityWidth
        title.enumerateSubstrings(in: title.startIndex..<title.endIndex, options: [.byWords, .localized]) {
            word, _, _, _ in
            guard let word else { return }
            minimum = max(minimum, ceil((word as NSString).size(withAttributes: [.font: font]).width))
        }
        return minimum
    }

    private var accessibilityLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: Self.artworkSpacing) {
                providerArtwork
                    .accessibilityHidden(true)
                Text(verbatim: item.title)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }

            secondaryIdentity
            amount
        }
    }

    private var providerArtwork: some View {
        Group {
            if let provider = item.providerTemplate {
                ProviderIcon(provider: provider, size: .medium)
            } else {
                ProviderIcon(category: item.category, size: .medium)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if item.status == .paused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(SoftClubColor.textSecondary)
                    .frame(width: 16, height: 16)
                    .background(SoftClubColor.surface, in: Circle())
                    .padding(2)
                    .accessibilityHidden(true)
            }
        }
    }

    private var compactIdentity: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.title)
                .font(.system(size: titleFontSize, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)

            secondaryIdentity
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var secondaryIdentity: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: chargeDateLabel)
            .font(.subheadline)
            .foregroundStyle(SoftClubColor.textSecondary)

            if let statusMetadata {
                Label {
                    Text(statusMetadata.title)
                } icon: {
                    Image(systemName: statusMetadata.systemImage)
                }
                .font(.caption)
                .foregroundStyle(SoftClubColor.textSecondary)
            }
        }
    }

    private var amount: some View {
        VStack(
            alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing,
            spacing: 3
        ) {
            Text(verbatim: OverviewMoneyFormatter.string(
                amount: item.amount,
                currencyCode: item.currencyCode
            ))
            .font(.body)
            .monospacedDigit()

            Text(RecurringItemFormatter.cycleLabel(for: item.billingCycle).label)
                .font(.footnote)
                .foregroundStyle(SoftClubColor.textSecondary)
                .accessibilityLabel(
                    RecurringItemFormatter.cycleLabel(for: item.billingCycle).accessibilityText
                )
        }
    }

    private var statusMetadata: (title: String, systemImage: String)? {
        switch item.status {
        case .trial:
            (String(localized: "Пробный период"), "hourglass")
        case .paused:
            showsPausedStatus ? (String(localized: "На паузе"), "pause.circle") : nil
        case .cancelled:
            (String(localized: "Отменена"), "xmark.circle")
        case .archived:
            (String(localized: "В архиве"), "archivebox")
        case .overdue:
            (item.status.displayName, "exclamationmark.circle")
        case .failed:
            (item.status.displayName, "creditcard.trianglebadge.exclamationmark")
        case .active, .dueSoon, .dueToday:
            nil
        }
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        LibraryView()
            .environment(
                AppContainer(
                    repositories: RepositoryContainer(
                        context: try! SorenModelContainer.inMemory().mainContext
                    )
                )
            )
    }
}
