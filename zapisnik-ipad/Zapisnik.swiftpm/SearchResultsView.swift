import SwiftUI

/// Co otevřít po klepnutí na výsledek hledání.
struct OpenRequest: Identifiable {
    let id = UUID()
    let document: DocumentMeta
    var page: Int?
    var query: SearchQuery?
}

/// Výsledky hledání v celé knihovně.
struct SearchResultsView: View {
    let query: SearchQuery?
    let open: (OpenRequest) -> Void
    let openFolder: (Folder) -> Void

    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var search: SearchModel
    @State private var expanded: Set<UUID> = []

    private static let shortList = 4

    var body: some View {
        List {
            if let query {
                names(for: query)
                ForEach(search.results) { hits in
                    if let document = store.document(hits.id) {
                        section(for: document, hits: hits, query: query)
                    }
                }
                status
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if isEmpty, let query {
                ContentUnavailableView {
                    Label("Nic nenalezeno", systemImage: "magnifyingglass")
                } description: {
                    Text("„\(query.text)“ v knihovně není.\(unsearchableNote)")
                }
            }
        }
    }

    private var isEmpty: Bool {
        guard let query else { return false }
        return search.finished == query
            && search.results.isEmpty
            && search.waiting == 0
            && folders(for: query).isEmpty
            && documents(for: query).isEmpty
    }

    // MARK: Názvy

    private func folders(for query: SearchQuery) -> [Folder] {
        store.sortedFolders.filter { query.match(in: FoldedText($0.name).bytes) != nil }
    }

    private func documents(for query: SearchQuery) -> [DocumentMeta] {
        store.documents
            .filter { query.match(in: FoldedText($0.name).bytes) != nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @ViewBuilder
    private func names(for query: SearchQuery) -> some View {
        let folders = folders(for: query)
        let documents = documents(for: query)
        if !folders.isEmpty || !documents.isEmpty {
            Section("Názvy") {
                ForEach(folders) { folder in
                    Button {
                        openFolder(folder)
                    } label: {
                        Label(folder.name, systemImage: "folder.fill")
                    }
                }
                ForEach(documents) { document in
                    Button {
                        open(OpenRequest(document: document))
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(document.name)
                                Text(store.folderName(of: document))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: document.kind == .pdf ? "doc.text" : "square.and.pencil")
                        }
                    }
                }
            }
            .foregroundStyle(Color.primary)
        }
    }

    // MARK: Text

    private func section(for document: DocumentMeta, hits: DocumentHits, query: SearchQuery) -> some View {
        let isExpanded = expanded.contains(document.id) || hits.pages.count <= Self.shortList + 1
        let shown = isExpanded ? hits.pages : Array(hits.pages.prefix(Self.shortList))
        return Section {
            ForEach(shown) { hit in
                Button {
                    open(OpenRequest(document: document, page: hit.page, query: query))
                } label: {
                    HitRow(hit: hit, document: document.id, query: query)
                }
                .buttonStyle(.plain)
            }
            if !isExpanded {
                Button("Zobrazit všech \(hits.pages.count) stran") {
                    expanded.insert(document.id)
                }
            }
        } header: {
            Text("\(document.name) · \(store.folderName(of: document))")
                .textCase(nil)
        }
    }

    @ViewBuilder
    private var status: some View {
        if search.waiting > 0 {
            HStack(spacing: 12) {
                ProgressView()
                Text("Ještě připravuji \(Czech.documents(search.waiting)) k hledání")
                    .foregroundStyle(.secondary)
            }
        } else if !isEmpty, !search.unsearchable.isEmpty {
            Text(unsearchableNote.trimmingCharacters(in: .whitespaces))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var unsearchableNote: String {
        let names = search.unsearchable.compactMap { store.document($0)?.name }.sorted()
        guard !names.isEmpty else { return "" }
        let list = names.prefix(3).map { "„\($0)“" }.joined(separator: ", ")
        let rest = names.count > 3 ? " a dalších \(names.count - 3)" : ""
        return " Bez textu, takže nejde prohledat: \(list)\(rest)."
    }
}

private struct HitRow: View {
    let hit: PageHit
    let document: UUID
    let query: SearchQuery

    @State private var loaded: Snippet?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("\(hit.page + 1)")
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(.tint)
                .frame(minWidth: 36, alignment: .trailing)
            snippet
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Strana \(hit.page + 1). \(spoken)")
        .task(id: query) {
            guard hit.snippet == nil else { return }
            loaded = await SearchIndex.shared.snippet(for: query, in: document, page: hit.page)
        }
    }

    private var spoken: String {
        guard let shown = hit.snippet ?? loaded else { return "" }
        return shown.before + shown.match + shown.after
    }

    private var snippet: Text {
        guard let shown = hit.snippet ?? loaded else { return Text(" ") }
        return Text(shown.before).foregroundStyle(.secondary)
            + Text(shown.match).bold()
            + Text(shown.after).foregroundStyle(.secondary)
    }
}

/// Listování nálezy v otevřeném dokumentu.
struct FindBar: View {
    let find: FindState
    let previous: () -> Void
    let next: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(find.text)
                .fontWeight(.medium)
                .lineLimit(1)
                .frame(maxWidth: 260)
                .fixedSize(horizontal: true, vertical: false)
            Text(position)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
            button("Předchozí nález", "chevron.up", previous)
                .disabled(find.total < 2)
            button("Další nález", "chevron.down", next)
                .disabled(find.total < 2)
            button("Skrýt nálezy", "xmark", close)
        }
        .padding(.leading, 20)
        .padding(.trailing, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
    }

    private var position: String {
        guard let index = find.index else { return "Hledám…" }
        return "\(index + 1) z \(find.total)"
    }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}
