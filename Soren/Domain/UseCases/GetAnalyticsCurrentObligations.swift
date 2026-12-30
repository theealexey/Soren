import Foundation

/// Current non-trial obligations used for normalized cost, independently of
/// the complete scheduled-occurrence forecast.
@MainActor
struct GetAnalyticsCurrentObligations {
    private let repository: any RecurringItemRepository

    init(repository: any RecurringItemRepository) {
        self.repository = repository
    }

    func execute(today: CivilDate) throws -> [RecurringItem] {
        try repository.fetchAll().filter { try $0.isCurrentObligation(on: today) }
    }
}
