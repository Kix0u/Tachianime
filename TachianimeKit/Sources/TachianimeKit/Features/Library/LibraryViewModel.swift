import Combine
import Foundation
import GRDB

/// Observes the normalized GRDB tables through the reactive repositories so the Library screen
/// always reflects real database content.
@MainActor
final class LibraryViewModel: ObservableObject {
    @Published private(set) var summaries: [LibraryAnimeSummary] = []
    @Published private(set) var categories: [LibraryCategorySummary] = []
    @Published var errorMessage: String?

    private var cancellables: [AnyDatabaseCancellable] = []

    /// Starts the GRDB value observations once. Cancellables cancel themselves when released.
    func start(using env: AppEnvironment) {
        guard cancellables.isEmpty else { return }

        let libraryObservation = env.animeRepository.startObservingLibrary(
            onError: { [weak self] error in
                self?.errorMessage = error.localizedDescription
            },
            onChange: { [weak self] summaries in
                self?.summaries = summaries
            }
        )
        cancellables.append(libraryObservation)

        let categoryObservation = env.categoryRepository.startObservingCategories(
            onError: { [weak self] error in
                self?.errorMessage = error.localizedDescription
            },
            onChange: { [weak self] categories in
                self?.categories = categories
            }
        )
        cancellables.append(categoryObservation)
    }
}
