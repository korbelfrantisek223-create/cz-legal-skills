import SwiftUI
import UniformTypeIdentifiers

/// Obsah jednoho předmětu nebo spisu: PDF a sešity.
struct FolderView: View {
    let folder: Folder

    @EnvironmentObject private var store: LibraryStore
    @State private var isPickingFiles = false
    @State private var isExporting = false
    @State private var openDocument: DocumentMeta?
    @State private var exported: ExportedFile?
    @State private var prompt: NamePrompt?
    @State private var deletion: DeleteRequest?

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 24, alignment: .top)]

    private var documents: [DocumentMeta] {
        store.documents(in: folder.id)
    }

    var body: some View {
        content
            .navigationTitle(folder.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    addMenu
                }
            }
            .overlay {
                busyOverlay
            }
            .fileImporter(
                isPresented: $isPickingFiles,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: true,
                onCompletion: importFiles
            )
            .fullScreenCover(item: $openDocument) { document in
                EditorScreen(OpenRequest(document: document))
            }
            .sheet(item: $exported) { file in
                ShareSheet(url: file.url)
            }
            .namePrompt($prompt)
            .deleteAlert($deletion)
    }

    @ViewBuilder
    private var content: some View {
        if documents.isEmpty {
            emptyState
        } else {
            grid
        }
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if store.isImporting {
            BusyOverlay(title: "Importuji PDF…")
        } else if isExporting {
            BusyOverlay(title: "Připravuji PDF…")
        }
    }

    private var addMenu: some View {
        Menu {
            addActions
        } label: {
            Label("Přidat", systemImage: "plus")
        }
    }

    @ViewBuilder
    private var addActions: some View {
        Button("Importovat PDF", systemImage: "square.and.arrow.down") {
            isPickingFiles = true
        }
        Button("Nový linkovaný sešit", systemImage: "text.justify") {
            createNotebook(.lined)
        }
        Button("Nový čistý sešit", systemImage: "doc") {
            createNotebook(.blank)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Tady zatím nic není", systemImage: "doc.text")
        } description: {
            Text("Importujte PDF ze Souborů, nebo si založte sešit.")
        } actions: {
            Button("Importovat PDF") {
                isPickingFiles = true
            }
            .buttonStyle(.borderedProminent)
            Button("Nový linkovaný sešit") {
                createNotebook(.lined)
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 28) {
                ForEach(documents) { document in
                    card(for: document)
                }
            }
            .padding(24)
        }
    }

    private func card(for document: DocumentMeta) -> some View {
        DocumentCard(
            document: document,
            // Nejdřív složky ze stejné části knihovny.
            otherFolders: (store.folders(in: folder.area) + store.folders(in: folder.area.other))
                .filter { $0.id != folder.id },
            open: { openDocument = document },
            export: { export(document) },
            rename: { askForRename(document) },
            move: { target in store.move(document, to: target) },
            delete: { askForDeletion(document) }
        )
    }

    // MARK: Akce

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            store.importPDFs(urls, into: folder.id)
        case .failure(let error):
            store.errorMessage = "Soubory se nepodařilo otevřít. \(error.localizedDescription)"
        }
    }

    private func createNotebook(_ paper: Paper) {
        openDocument = store.createNotebook(in: folder.id, paper: paper)
    }

    private func export(_ document: DocumentMeta) {
        isExporting = true
        Task {
            do {
                let url = try await PDFExporter.export(document)
                isExporting = false
                exported = ExportedFile(url: url)
            } catch {
                isExporting = false
                store.errorMessage = "Export se nepodařil. \(error.localizedDescription)"
            }
        }
    }

    private func askForRename(_ document: DocumentMeta) {
        prompt = NamePrompt(title: "Přejmenovat", confirm: "Uložit", initial: document.name) { name in
            store.rename(document, to: name)
        }
    }

    private func askForDeletion(_ document: DocumentMeta) {
        deletion = DeleteRequest(
            title: "Smazat „\(document.name)“?",
            message: "Smaže se dokument i všechny poznámky v něm. Nejde to vrátit."
        ) {
            store.delete(document)
        }
    }
}

private struct DocumentCard: View {
    let document: DocumentMeta
    let otherFolders: [Folder]
    let open: () -> Void
    let export: () -> Void
    let rename: () -> Void
    let move: (Folder) -> Void
    let delete: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Button(action: open) {
                DocumentCover(document: document)
            }
            .buttonStyle(.plain)
            .contextMenu { actions }
            .accessibilityLabel(document.name)

            CardCaption(title: document.name, subtitle: subtitle) {
                actions
            }
        }
    }

    private var subtitle: String {
        "\(Czech.pages(document.pages.count)) · \(Czech.date(document.modifiedAt))"
    }

    @ViewBuilder
    private var actions: some View {
        Button("Exportovat PDF", systemImage: "square.and.arrow.up", action: export)
        Button("Přejmenovat", systemImage: "pencil", action: rename)
        if !otherFolders.isEmpty {
            Menu("Přesunout do", systemImage: "folder") {
                ForEach(otherFolders) { folder in
                    Button(folder.name) {
                        move(folder)
                    }
                }
            }
        }
        Button("Smazat", systemImage: "trash", role: .destructive, action: delete)
    }
}

/// Náhled první stránky.
struct DocumentCover: View {
    let document: DocumentMeta
    @State private var image: UIImage?

    var body: some View {
        PagePreview(image: image)
            .task(id: document.modifiedAt) {
                if let cover = await ThumbnailWorker.shared.cover(of: document) {
                    image = cover
                }
            }
    }
}

/// Stránka jako list papíru.
struct PagePreview: View {
    let image: UIImage?

    var body: some View {
        Color.white
            .aspectRatio(0.75, contentMode: .fit)
            .overlay(alignment: .top) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
    }
}
