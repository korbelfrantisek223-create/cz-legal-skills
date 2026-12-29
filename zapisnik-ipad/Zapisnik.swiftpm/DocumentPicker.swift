import SwiftUI

/// Výběr dokumentu do druhého okna.
struct DocumentPicker: View {
    /// Dokumenty, které už otevřené jsou.
    let excluded: Set<UUID>
    /// Dokument vedle; nový sešit se založí do stejné složky.
    let neighbour: DocumentMeta
    let select: (DocumentMeta) -> Void

    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    var body: some View {
        NavigationStack {
            List {
                if query == nil {
                    Section {
                        Button {
                            if let notebook = store.createNotebook(in: neighbour.folderID, paper: .lined) {
                                select(notebook)
                            }
                        } label: {
                            Label("Nový linkovaný sešit", systemImage: "square.and.pencil")
                        }
                    }
                }
                // Nejdřív složka, ze které je dokument vedle.
                ForEach(folders) { folder in
                    let documents = documents(in: folder)
                    if !documents.isEmpty {
                        Section {
                            ForEach(documents, content: row)
                        } header: {
                            Text(folder.name).textCase(nil)
                        }
                    }
                }
            }
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "Najít dokument")
            .autocorrectionDisabled()
            .navigationTitle("Otevřít vedle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zavřít") { dismiss() }
                }
            }
        }
    }

    private var query: SearchQuery? {
        SearchQuery(filter)
    }

    private var folders: [Folder] {
        let area = store.folders.first { $0.id == neighbour.folderID }?.area ?? .study
        let own = store.sortedFolders.filter { $0.id == neighbour.folderID }
        let near = store.folders(in: area).filter { $0.id != neighbour.folderID }
        return own + near + store.folders(in: area.other)
    }

    private func documents(in folder: Folder) -> [DocumentMeta] {
        let all = store.documents(in: folder.id).filter { !excluded.contains($0.id) }
        guard let query, query.match(in: FoldedText(folder.name).bytes) == nil else { return all }
        return all.filter { query.match(in: FoldedText($0.name).bytes) != nil }
    }

    private func row(_ document: DocumentMeta) -> some View {
        Button {
            select(document)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(document.name)
                        .foregroundStyle(Color.primary)
                    Text(Czech.pages(document.pages.count))
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                }
            } icon: {
                Image(systemName: document.kind == .pdf ? "doc.text" : "square.and.pencil")
            }
        }
    }
}
