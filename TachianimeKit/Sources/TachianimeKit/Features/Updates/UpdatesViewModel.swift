import Combine
import Foundation
import GRDB

/// Observes the normalized GRDB tables for the "Mises à jour" tab and groups new episodes by day.
@MainActor
final class UpdatesViewModel: ObservableObject {
    @Published private(set) var items: [LibraryUpdateItem] = []
    @Published private(set) var groups: [LibraryUpdateGroup] = []
    @Published var errorMessage: String?

    private var cancellables: [AnyDatabaseCancellable] = []

    /// Starts the reactive database observation once. Subsequent calls are ignored.
    func start(using env: AppEnvironment) {
        guard cancellables.isEmpty else { return }
        let cancellable = env.updatesRepository.startObservingUpdates(
            onError: { [weak self] error in
                self?.errorMessage = error.localizedDescription
            },
            onChange: { [weak self] items in
                guard let self else { return }
                self.items = items
                self.groups = UpdatesRepository.groupedByDay(items)
            }
        )
        cancellables.append(cancellable)
    }

    /// Rebuilds the day groups from the latest observed items.
    func regroup() {
        groups = UpdatesRepository.groupedByDay(items)
    }

    func setError(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func setErrorMessage(_ message: String) {
        errorMessage = message
    }

    func clearError() {
        errorMessage = nil
    }
}
