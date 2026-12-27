import SwiftUI

/// Úvodní obrazovka: předměty.
struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var prompt: NamePrompt?
    @State private var deletion: DeleteRequest?

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 24)]

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Předměty")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Nový předmět", systemImage: "plus") {
                            askForNewFolder()
                        }
                    }
                }
                .navigationDestination(for: Folder.self) { folder in
                    FolderView(folder: folder)
                }
        }
        .namePrompt($prompt)
        .deleteAlert($deletion)
        .errorAlert($store.errorMessage)
    }

    @ViewBuilder
    private var content: some View {
        if store.folders.isEmpty {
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
