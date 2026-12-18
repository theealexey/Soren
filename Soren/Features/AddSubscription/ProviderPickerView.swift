import SwiftUI

// MARK: - Provider Picker View

/// Step 1 of Add Subscription: pick a provider from catalog or start manual entry.
/// Shows popular services grid, searchable full catalog grouped by category.
struct ProviderPickerView: View {
    @Bindable var viewModel: AddSubscriptionViewModel
    @Environment(\.dismiss) private var dismiss

    /// Drives programmatic navigation to SubscriptionFormView.
    /// Set to true after viewModel state is fully prepared — eliminates the
    /// simultaneousGesture + NavigationLink ordering race.
    @State private var isShowingForm = false
    /// Incremented each time the form is opened so SwiftUI treats each
    /// presentation as a distinct view, discarding any cached state from
    /// the previous provider selection.
    @State private var formPresentationID = 0

    private let columns = [
        GridItem(.flexible(), spacing: Spacing.sm),
        GridItem(.flexible(), spacing: Spacing.sm),
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.lg) {
                manualEntryButton

                if viewModel.searchText.isEmpty {
                    popularSection
                }

                catalogSections
            }
            .padding(.vertical, Spacing.md)
        }
        .navigationTitle(String(localized: "Добавить"))
        .searchable(
            text: $viewModel.searchText,
            prompt: String(localized: "Поиск сервисов")
        )
        .navigationDestination(isPresented: $isShowingForm) {
            SubscriptionFormView(viewModel: viewModel)
                .id(formPresentationID)
        }
        .task {
            await viewModel.loadProviders()
        }
        .interactiveDismissDisabled(viewModel.isSaving || viewModel.isSaved)
        .onChange(of: viewModel.shouldDismissAfterSave) { _, shouldDismiss in
            if shouldDismiss { dismiss() }
        }
    }

    // MARK: - Manual Entry

    private var manualEntryButton: some View {
        Button {
            viewModel.startManualEntry()
            formPresentationID += 1
            isShowingForm = true
        } label: {
            HStack(spacing: Spacing.sm) {
                Image(systemName: "plus.circle.fill")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(ColorTokens.accent)
                    .frame(width: 40, height: 40)
                    .background(ColorTokens.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: CornerRadius.medium))

                Text(String(localized: "Добавить вручную"))
                    .font(Typography.headline)
                    .foregroundStyle(ColorTokens.textPrimary)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(Typography.caption)
                    .foregroundStyle(ColorTokens.textTertiary)
            }
            .padding(.vertical, Spacing.xs)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.lg)
    }

    // MARK: - Popular Services

    private var popularSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(String(localized: "Популярные"))
                .padding(.horizontal, Spacing.lg)

            LazyVGrid(columns: columns, spacing: Spacing.sm) {
                ForEach(viewModel.popularProviders, id: \.id) { provider in
                    popularProviderCard(provider)
                }
            }
            .padding(.horizontal, Spacing.lg)
        }
    }

    private func popularProviderCard(_ provider: ProviderTemplate) -> some View {
        Button {
            viewModel.selectProvider(provider)
            formPresentationID += 1
            isShowingForm = true
        } label: {
            VStack(spacing: Spacing.xs) {
                ProviderIcon(provider: provider, size: .large)

                Text(provider.displayName)
                    .font(Typography.captionMedium)
                    .foregroundStyle(ColorTokens.textPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spacing.sm)
            .background(ColorTokens.surfaceElevated, in: RoundedRectangle(cornerRadius: CornerRadius.large))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Catalog by Category

    private var catalogSections: some View {
        let providers = Dictionary(uniqueKeysWithValues:
            viewModel.providersByCategory.map { ($0.category, $0.providers) }
        )
        let templates = Dictionary(uniqueKeysWithValues:
            CustomServiceTemplate.allCases
                .filter { $0.matches(viewModel.searchText) }
                .map { ($0.category, $0) }
        )

        return ForEach(ItemCategory.allCases, id: \.self) { category in
            let categoryProviders = providers[category, default: []]
            let template = templates[category]
            if !categoryProviders.isEmpty || template != nil {
                catalogSection(category, providers: categoryProviders, template: template)
            }
        }
    }

    private func catalogSection(
        _ category: ItemCategory,
        providers: [ProviderTemplate],
        template: CustomServiceTemplate?
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            SectionHeader(category.displayName)
                .padding(.horizontal, Spacing.lg)

            PremiumCard {
                VStack(spacing: 0) {
                    ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                        Button {
                            viewModel.selectProvider(provider)
                            formPresentationID += 1
                            isShowingForm = true
                        } label: {
                            catalogRow(provider)
                        }
                        .buttonStyle(.plain)

                        if index < providers.count - 1 || template != nil {
                            Divider()
                                .padding(.leading, SorenListRow.dividerInset)
                        }
                    }

                    if let template {
                        customServiceRow(template)
                    }
                }
            }
            .padding(.horizontal, Spacing.lg)
        }
    }

    private func customServiceRow(_ template: CustomServiceTemplate) -> some View {
        Button {
            viewModel.startManualEntry(category: template.category)
            formPresentationID += 1
            isShowingForm = true
        } label: {
            HStack(spacing: Spacing.sm) {
                template.icon
                    .accessibilityHidden(true)

                Text(template.title)
                    .font(Typography.headline)
                    .foregroundStyle(ColorTokens.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(Typography.caption)
                    .foregroundStyle(ColorTokens.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Spacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(template.accessibilityID)
    }

    private func catalogRow(_ provider: ProviderTemplate) -> some View {
        HStack(spacing: Spacing.sm) {
            ProviderIcon(provider: provider, size: .medium)

            Text(provider.displayName)
                .font(Typography.headline)
                .foregroundStyle(ColorTokens.textPrimary)
                .lineLimit(1)

            Spacer()

            Image(systemName: "chevron.right")
                .font(Typography.caption)
                .foregroundStyle(ColorTokens.textTertiary)
        }
        .padding(.vertical, Spacing.xs)
        .contentShape(Rectangle())
    }
}

private enum CustomServiceTemplate: CaseIterable {
    case vpn, streaming, ai, donations

    var category: ItemCategory {
        switch self {
        case .vpn: .vpn
        case .streaming: .video
        case .ai: .aiTools
        case .donations: .creators
        }
    }

    private var titleResource: LocalizedStringResource {
        switch self {
        case .vpn: "add.customService.vpn"
        case .streaming: "add.customService.streaming"
        case .ai: "add.customService.ai"
        case .donations: "add.customService.donations"
        }
    }

    var title: String { String(localized: titleResource) }

    var accessibilityID: String { "add.customService.\(category.rawValue)" }

    private var aliases: [String] {
        switch self {
        case .vpn: ["vpn", "впн"]
        case .streaming: ["streaming", "стриминг"]
        case .ai: ["ai", "ии"]
        case .donations: ["donation", "донат"]
        }
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }

        let localizedTitles = ["ru", "en"].map { language in
            var resource = titleResource
            resource.locale = Locale(identifier: language)
            return String(localized: resource)
        }
        return (localizedTitles + aliases).contains { $0.range(of: term, options: .caseInsensitive) != nil }
    }

    private var symbolName: String? {
        switch self {
        case .vpn: "globe"
        case .streaming: "play.rectangle"
        case .ai: nil
        case .donations: "heart"
        }
    }

    var icon: some View {
        ZStack(alignment: .topLeading) {
            glyphView
                .frame(width: 24, height: 24)
                .position(x: 16, y: 16)

            Image(systemName: "plus.circle")
                .font(.system(size: 11, weight: .medium))
                .position(x: 32, y: 32)
        }
        .symbolRenderingMode(.monochrome)
        .foregroundStyle(ColorTokens.textPrimary)
        .frame(width: 40, height: 40)
    }

    @ViewBuilder
    private var glyphView: some View {
        if let symbolName {
            Image(systemName: symbolName)
                .font(.system(size: 24, weight: .medium))
        } else {
            // The single system sparkle is solid. Draw the approved outline.
            Path { path in
                path.move(to: CGPoint(x: 12, y: 1))
                path.addQuadCurve(to: CGPoint(x: 23, y: 12), control: CGPoint(x: 13, y: 11))
                path.addQuadCurve(to: CGPoint(x: 12, y: 23), control: CGPoint(x: 13, y: 13))
                path.addQuadCurve(to: CGPoint(x: 1, y: 12), control: CGPoint(x: 11, y: 13))
                path.addQuadCurve(to: CGPoint(x: 12, y: 1), control: CGPoint(x: 11, y: 11))
                path.closeSubpath()
            }
            .stroke(style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        ProviderPickerView(
            viewModel: AddSubscriptionViewModel(
                catalog: InMemoryProviderCatalogRepository(),
                saveRecurringItem: SaveRecurringItem(
                    repository: try! RepositoryContainer(
                        context: SorenModelContainer.inMemory().mainContext
                    ).recurringItems
                )
            )
        )
    }
}
