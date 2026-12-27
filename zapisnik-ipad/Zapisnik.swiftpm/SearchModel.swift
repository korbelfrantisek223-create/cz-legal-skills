import Foundation

/// Hledání napříč celou knihovnou.
@MainActor
final class SearchModel: ObservableObject {
    @Published var text = "" {
        didSet {
            if text != oldValue { schedule() }
        }
    }
    @Published private(set) var results: [DocumentHits] = []
    /// Dotaz, ke kterému výsledky patří.
    @Published private(set) var finished: SearchQuery?
    /// Kolik PDF se ještě připravuje.
    @Published private(set) var waiting = 0
    /// Skeny a nečitelná PDF, ve kterých hledat nejde.
    @Published private(set) var unsearchable: Set<UUID> = []

    private var prepared: Set<UUID> = []
    private var known: [UUID] = []
    private var preparing: Task<Void, Never>?
    private var searching: Task<Void, Never>?

    var query: SearchQuery? {
        SearchQuery(text)
    }

    /// Zavolá se po každé změně v knihovně.
    func update(with documents: [DocumentMeta]) {
        let ids = documents.filter { $0.kind == .pdf }.map(\.id)
        let removed = Set(known).subtracting(ids)
        known = ids
        prepared.subtract(removed)
        unsearchable.subtract(removed)
        if !removed.isEmpty {
            Task {
                for id in removed { await SearchIndex.shared.forget(id) }
            }
            schedule()
        }
        prepareNext()
    }

    private func prepareNext() {
        waiting = known.filter { !prepared.contains($0) }.count
        guard preparing == nil, waiting > 0 else { return }
        preparing = Task(priority: .utility) { [weak self] in
            while let id = self?.nextToPrepare() {
                let content = await SearchIndex.shared.prepare(id)
                self?.finishPreparing(id, content)
            }
            self?.preparing = nil
        }
    }

    private func nextToPrepare() -> UUID? {
        known.first { !prepared.contains($0) }
    }

    private func finishPreparing(_ id: UUID, _ content: SearchIndex.Content) {
        prepared.insert(id)
        if content != .text {
            unsearchable.insert(id)
        }
        waiting = known.filter { !prepared.contains($0) }.count
        if query != nil {
            schedule()
        }
    }

    private func schedule() {
        searching?.cancel()
        guard let query else {
            results = []
            finished = nil
            return
        }
        let ids = known
        searching = Task { [weak self] in
            // Počká, až se dopíše slovo.
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let found = await SearchIndex.shared.search(query, in: ids)
            guard !Task.isCancelled, let self else { return }
            self.results = found
            self.finished = query
        }
    }
}
