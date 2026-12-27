import SwiftUI
import UniformTypeIdentifiers

/// Úvodní obrazovka: předměty.
struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var search: SearchModel
    @State private var path: [Folder] = []
    @State private var opened: OpenRequest?
    @State private var backup: ExportedFile?
    @State private var isPickingBackup = false
    @State private var prompt: NamePrompt?
    @State private var deletion: DeleteRequest?

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 24, alignment: .top)]

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Předměty")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        backupMenu
                        Button("Nový předmět", systemImage: "plus") {
                            askForNewFolder()
                        }
                    }
                }
                .searchable(
                    text: $search.text,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Hledat ve všem"
                )
                .autocorrectionDisabled()
                .navigationDestination(for: Folder.self) { folder in
                    FolderView(folder: folder)
                }
        }
        .overlay {
            if let progress = store.backupProgress {
                BusyOverlay(title: progress)
            }
        }
        .fullScreenCover(item: $opened) { request in
            EditorScreen(request)
        }
        .sheet(item: $backup) { file in
            ShareSheet(url: file.url) {
                store.rememberBackup()
            }
        }
        .fileImporter(isPresented: $isPickingBackup, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url):
                store.restoreBackup(from: url)
            case .failure(let error):
                store.errorMessage = "Soubor se nepodařilo otevřít. \(error.localizedDescription)"
            }
        }
        .namePrompt($prompt)
        .deleteAlert($deletion)
        .infoAlert($store.infoMessage)
        .errorAlert($store.errorMessage)
        .onChange(of: store.documents, initial: true) { _, documents in
            search.update(with: documents)
        }
    }

    private var backupMenu: some View {
        Menu {
            Section(backupNote) {
                Button("Zálohovat knihovnu", systemImage: "square.and.arrow.up") {
                    Task {
                        if let url = await store.createBackup() {
                            backup = ExportedFile(url: url)
                        }
                    }
                }
                .disabled(store.folders.isEmpty)
                Button("Obnovit ze zálohy", systemImage: "square.and.arrow.down") {
                    isPickingBackup = true
                }
            }
        } label: {
            Label("Záloha", systemImage: "ellipsis.circle")
        }
    }

    private var backupNote: String {
        guard let date = store.lastBackup else { return "Zatím bez zálohy" }
        return "Poslední záloha \(Czech.date(date))"
    }

    @ViewBuilder
    private var content: some View {
        if !search.text.trimmingCharacters(in: .whitespaces).isEmpty {
            SearchResultsView(
                query: search.query,
                open: { opened = $0 },
                openFolder: { path = [$0] }
            )
        } else if store.folders.isEmpty {
            emptyState
        } else {
            grid
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Zatím žádné předměty", systemImage: "folder")
        } description: {
            Text("Založte si předmět a do něj vložte PDF nebo sešit.")
        } actions: {
            Button("Nový předmět") {
                askForNewFolder()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 28) {
                ForEach(store.sortedFolders) { folder in
                    FolderCard(
                        folder: folder,
                        count: store.documents(in: folder.id).count,
                        rename: { askForRename(folder) },
                        delete: { askForDeletion(folder) }
                    )
                }
            }
            .padding(24)
        }
    }

    private func askForNewFolder() {
        prompt = NamePrompt(title: "Nový předmět", confirm: "Vytvořit", initial: "") { name in
            store.createFolder(named: name)
        }
    }

    private func askForRename(_ folder: Folder) {
        prompt = NamePrompt(title: "Přejmenovat předmět", confirm: "Uložit", initial: folder.name) { name in
            store.rename(folder, to: name)
        }
    }

    private func askForDeletion(_ folder: Folder) {
        let count = store.documents(in: folder.id).count
        let contents = count == 0
            ? "Předmět je prázdný."
            : "Smaže se i všechno uvnitř (\(Czech.documents(count))) včetně poznámek. Nejde to vrátit."
        deletion = DeleteRequest(title: "Smazat předmět „\(folder.name)“?", message: contents) {
            store.delete(folder)
        }
    }
}

private struct FolderCard: View {
    let folder: Folder
    let count: Int
    let rename: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            NavigationLink(value: folder) {
                icon
            }
            .buttonStyle(.plain)
            .contextMenu { actions }
            .accessibilityLabel(folder.name)

            CardCaption(title: folder.name, subtitle: Czech.documents(count)) {
                actions
            }
        }
    }

    private var icon: some View {
        Image(systemName: "folder.fill")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.tint)
            .padding(.horizontal, 34)
            .padding(.vertical, 30)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var actions: some View {
        Button("Přejmenovat", systemImage: "pencil", action: rename)
        Button("Smazat", systemImage: "trash", role: .destructive, action: delete)
    }
}

/// Popisek karty s nabídkou „…“.
struct CardCaption<Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                actions()
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Další možnosti")
        }
        .padding(.horizontal, 4)
    }
}
