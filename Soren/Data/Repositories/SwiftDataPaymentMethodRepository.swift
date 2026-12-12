import Foundation
import SwiftData

// MARK: - SwiftData Repository: Payment Methods

@MainActor
final class SwiftDataPaymentMethodRepository: PaymentMethodRepository {

    private let context: ModelContext
    private let saveContext: (ModelContext) throws -> Void

    init(container: ModelContainer, save: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        self.context = context
        self.saveContext = save
    }

    /// The caller's context only supplies the container.
    convenience init(context: ModelContext) {
        self.init(container: context.container)
    }

    func fetchAll() throws -> [PaymentMethod] {
        let descriptor = FetchDescriptor<SDPaymentMethod>(
            sortBy: [SortDescriptor(\.title)]
        )
        return try context.fetch(descriptor).map(PaymentMethodMapper.toDomain)
    }

    func fetchDefault() throws -> PaymentMethod? {
        let descriptor = FetchDescriptor<SDPaymentMethod>(
            predicate: #Predicate { method in method.isDefault }
        )
        return try context.fetch(descriptor).first.map(PaymentMethodMapper.toDomain)
    }

    func save(_ method: PaymentMethod) throws {
        let sd = PaymentMethodMapper.toSD(method)
        context.insert(sd)
        try commit()
    }

    func delete(id: UUID) throws {
        let targetID = id
        let descriptor = FetchDescriptor<SDPaymentMethod>(
            predicate: #Predicate { sd in sd.id == targetID }
        )
        guard let sd = try context.fetch(descriptor).first else { return }
        context.delete(sd)
        try commit()
    }

    func setDefault(id: UUID) throws {
        let allDescriptor = FetchDescriptor<SDPaymentMethod>()
        let all = try context.fetch(allDescriptor)
        guard let target = all.first(where: { $0.id == id }) else {
            throw RepositoryError.notFound(id)
        }
        for method in all where method.isDefault && method.id != id {
            method.isDefault = false
        }
        target.isDefault = true
        try commit()
    }

    private func commit() throws {
        do { try saveContext(context) }
        catch {
            context.rollback()
            throw error
        }
    }
}
