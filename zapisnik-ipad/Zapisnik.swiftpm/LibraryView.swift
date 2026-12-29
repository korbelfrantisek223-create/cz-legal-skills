import SwiftUI
import UniformTypeIdentifiers

/// Úvodní obrazovka: Studium a Kancelář.
struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var search: SearchModel
    @AppStorage("castKnihovny") private var area = Area.study
    @State private var path: [Folder] = []
    @State private var opened: OpenRequest?
    @State private var backup: ExportedFile?
    @State private var isPickingBackup = false
    @State private var prompt: NamePrompt?
    @State private var deletion: DeleteRequest?

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 24, alignment: .top)]
    private let recentColumns = [GridItem(.adaptive(minimum: 240, maximum: 380), spacing: 16)]

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Zápisník")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        backupMenu
                        Button(area.newFolderTitle, systemImage: "plus") {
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
                openFolder: { folder in
                    area = folder.area
                    path = [folder]
                }
            )
        } else {
            library
        }
    }

    private var library: some View {
        let folders = store.folders(in: area)
        return VStack(spacing: 0) {
            Picker("Část knihovny", selection: $area) {
                ForEach(Area.allCases) { area in
                    Text(area.title).tag(area)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            .padding(.vertical, 12)

            if folders.isEmpty {
                emptyState
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        recent
                        heading(area.foldersTitle)
                        grid(of: folders)
                    }
                    .padding(24)
                }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Pokračovat

    @ViewBuilder
    private var recent: some View {
        let documents = store.recentDocuments(in: area, limit: 3)
        if !documents.isEmpty {
            heading("Pokračovat")
            LazyVGrid(columns: recentColumns, spacing: 16) {
                ForEach(documents) { document in
                    RecentCard(document: document, folder: store.folderName(of: document)) {
                        opened = OpenRequest(document: document)
                    }
                }
            }
            .padding(.bottom, 20)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(area == .study ? "Zatím žádné předměty" : "Zatím žádné spisy", systemImage: "folder")
        } description: {
            Text(
                area == .study
                    ? "Založte si předmět a do něj vložte PDF nebo sešit."
                    : "Založte si spis a do něj vložte PDF nebo sešit."
            )
        } actions: {
            Button(area.newFolderTitle) {
                askForNewFolder()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func grid(of folders: [Folder]) -> some View {
        LazyVGrid(columns: columns, spacing: 28) {
            ForEach(folders) { folder in
                FolderCard(
                    folder: folder,
                    count: store.documents(in: folder.id).count,
                    rename: { askForRename(folder) },
                    move: { store.move(folder, to: folder.area.other) },
                    delete: { askForDeletion(folder) }
                )
            }
        }
    }

    private func askForNewFolder() {
        let area = self.area
        prompt = NamePrompt(title: area.newFolderTitle, confirm: "Vytvořit", initial: "") { name in
            store.createFolder(named: name, in: area)
        }
    }

    private func askForRename(_ folder: Folder) {
        prompt = NamePrompt(title: "Přejmenovat", confirm: "Uložit", initial: folder.name) { name in
            store.rename(folder, to: name)
        }
    }

    private func askForDeletion(_ folder: Folder) {
        let count = store.documents(in: folder.id).count
        let contents = count == 0
            ? "Složka je prázdná."
            : "Smaže se i všechno uvnitř (\(Czech.documents(count))) včetně poznámek. Nejde to vrátit."
        deletion = DeleteRequest(title: "Smazat „\(folder.name)“?", message: contents) {
            store.delete(folder)
        }
    }
}

/// Naposledy otevřený dokument, klepnutím se pokračuje na stejné straně.
private struct RecentCard: View {
    let document: DocumentMeta
    let folder: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                DocumentCover(document: document)
                    .frame(width: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text(document.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(folder)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("Strana \(document.lastPage + 1) z \(document.pages.count)")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.tint)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pokračovat: \(document.name), strana \(document.lastPage + 1)")
    }
}

private struct FolderCard: View {
    let folder: Folder
    let count: Int
    let rename: () -> Void
    let move: () -> Void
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
        Button(folder.area == .study ? "Přesunout do Kanceláře" : "Přesunout do Studia", systemImage: "arrow.left.arrow.right", action: move)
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
                    .foregroundStyle(Color.secondary)
                    .frame(width: 36, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Další možnosti")
        }
        .padding(.horizontal, 4)
    }
}
