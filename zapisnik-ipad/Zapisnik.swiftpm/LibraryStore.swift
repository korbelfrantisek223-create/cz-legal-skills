import Foundation
import SwiftUI

/// Obsah knihovny. Každá změna se nejdřív zapíše na disk a teprve potom
/// se projeví na obrazovce, takže obrazovka nikdy neslibuje víc, než je uloženo.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var documents: [DocumentMeta] = []
    @Published private(set) var isImporting = false
    /// Popis právě běžící zálohy nebo obnovy.
    @Published private(set) var backupProgress: String?
    @Published private(set) var lastBackup = UserDefaults.standard.object(forKey: LibraryStore.lastBackupKey) as? Date
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    private static let lastBackupKey = "posledniZaloha"

    init() {
        Disk.cleanTemporaryFiles()
        load()
    }

    private func load() {
        var loadedFolders = Disk.loadFolders()
        let loadedDocuments = Disk.loadDocuments()

        // Dokument bez předmětu se nesmí ztratit: předmět se založí znovu.
        var known = Set(loadedFolders.map(\.id))
        var recovered = false
        for document in loadedDocuments where !known.contains(document.folderID) {
            loadedFolders.append(Folder(id: document.folderID, name: "Obnovené", createdAt: Date()))
            known.insert(document.folderID)
            recovered = true
        }
        if recovered {
            attempt("Obnovený seznam předmětů se nepodařilo uložit") {
                try Disk.saveFolders(loadedFolders)
            }
        }
        folders = loadedFolders
        documents = loadedDocuments
    }

    @discardableResult
    private func attempt(_ what: String, _ work: () throws -> Void) -> Bool {
        do {
            try work()
            return true
        } catch {
            errorMessage = "\(what). \(error.localizedDescription)"
            return false
        }
    }

    // MARK: Předměty

    var sortedFolders: [Folder] {
        folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func folders(in area: Area) -> [Folder] {
        sortedFolders.filter { $0.area == area }
    }

    func createFolder(named name: String, in area: Area) {
        let folder = Folder(id: UUID(), name: name, createdAt: Date(), area: area)
        replaceFolders(folders + [folder], failure: "Složku se nepodařilo vytvořit")
    }

    func move(_ folder: Folder, to area: Area) {
        var updated = folders
        guard let index = updated.firstIndex(where: { $0.id == folder.id }) else { return }
        updated[index].area = area
        replaceFolders(updated, failure: "Složku se nepodařilo přesunout")
    }

    func rename(_ folder: Folder, to name: String) {
        var updated = folders
        guard let index = updated.firstIndex(where: { $0.id == folder.id }) else { return }
        updated[index].name = name
        replaceFolders(updated, failure: "Složku se nepodařilo přejmenovat")
    }

    func delete(_ folder: Folder) {
        for document in documents where document.folderID == folder.id {
            guard delete(document) else { return }
        }
        replaceFolders(folders.filter { $0.id != folder.id }, failure: "Složku se nepodařilo smazat")
    }

    private func replaceFolders(_ updated: [Folder], failure: String) {
        if attempt(failure, { try Disk.saveFolders(updated) }) {
            folders = updated
        }
    }

    // MARK: Dokumenty

    func document(_ id: UUID) -> DocumentMeta? {
        documents.first { $0.id == id }
    }

    func folderName(of document: DocumentMeta) -> String {
        folders.first { $0.id == document.folderID }?.name ?? ""
    }

    /// Naposledy otevřené dokumenty z jedné části, nejnovější první.
    func recentDocuments(in area: Area, limit: Int) -> [DocumentMeta] {
        let ids = Set(folders.filter { $0.area == area }.map(\.id))
        return Array(
            documents
                .filter { ids.contains($0.folderID) && $0.openedAt != nil }
                .sorted { ($0.openedAt ?? .distantPast) > ($1.openedAt ?? .distantPast) }
                .prefix(limit)
        )
    }

    func documents(in folderID: UUID) -> [DocumentMeta] {
        documents
            .filter { $0.folderID == folderID }
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    func createNotebook(in folderID: UUID, paper: Paper) -> DocumentMeta? {
        let now = Date()
        let meta = DocumentMeta(
            id: UUID(),
            folderID: folderID,
            name: freeNotebookName(in: folderID),
            kind: .notebook,
            paper: paper,
            pages: [.a4],
            createdAt: now,
            modifiedAt: now,
            lastPage: 0
        )
        guard attempt("Sešit se nepodařilo vytvořit", { try Disk.saveMeta(meta) }) else { return nil }
        documents.append(meta)
        return meta
    }

    private func freeNotebookName(in folderID: UUID) -> String {
        let used = Set(documents.filter { $0.folderID == folderID }.map(\.name))
        var number = 1
        while used.contains("Sešit \(number)") {
            number += 1
        }
        return "Sešit \(number)"
    }

    /// Uloží změněné údaje; chybu předá volajícímu.
    func save(_ meta: DocumentMeta) throws {
        try Disk.saveMeta(meta)
        if let index = documents.firstIndex(where: { $0.id == meta.id }) {
            documents[index] = meta
        }
    }

    func rename(_ document: DocumentMeta, to name: String) {
        var updated = document
        updated.name = name
        attempt("Dokument se nepodařilo přejmenovat") { try save(updated) }
    }

    func move(_ document: DocumentMeta, to folder: Folder) {
        var updated = document
        updated.folderID = folder.id
        attempt("Dokument se nepodařilo přesunout") { try save(updated) }
    }

    @discardableResult
    func delete(_ document: DocumentMeta) -> Bool {
        guard attempt("Dokument se nepodařilo smazat", { try Disk.deleteDocument(document.id) }) else {
            return false
        }
        documents.removeAll { $0.id == document.id }
        return true
    }

    // MARK: Záloha

    /// Vrátí hotový soubor se zálohou, nebo nil, když se nepovedla.
    func createBackup() async -> URL? {
        guard backupProgress == nil else { return nil }
        backupProgress = "Zálohuji knihovnu…"
        defer { backupProgress = nil }
        do {
            return try await Backup.create()
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Až když je soubor opravdu uložený nebo odeslaný.
    func rememberBackup() {
        let now = Date()
        UserDefaults.standard.set(now, forKey: LibraryStore.lastBackupKey)
        lastBackup = now
    }

    func restoreBackup(from url: URL) {
        guard backupProgress == nil else { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        backupProgress = "Obnovuji ze zálohy…"
        Task {
            do {
                let outcome = try await Backup.restore(from: url)
                infoMessage = LibraryStore.describe(outcome)
            } catch {
                errorMessage = error.localizedDescription
            }
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
            // I po chybě: část dokumentů už mohla přibýt.
            load()
            backupProgress = nil
        }
    }

    private static func describe(_ outcome: Backup.Outcome) -> String {
        if outcome.added == 0, outcome.copied == 0 {
            return "Všechno ze zálohy už v knihovně je."
        }
        var lines: [String] = []
        if outcome.added > 0 {
            lines.append("Přidáno: \(Czech.documents(outcome.added)).")
        }
        if outcome.copied > 0 {
            lines.append("Od zálohy se změnilo: \(Czech.documents(outcome.copied)). Starší verze najdete vedle, mají v názvu „(ze zálohy)“.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Import

    func importPDFs(_ urls: [URL], into folderID: UUID) {
        guard !urls.isEmpty else { return }
        // Přístup k vybraným souborům je potřeba převzít hned.
        let files = urls.map { (url: $0, hasAccess: $0.startAccessingSecurityScopedResource()) }
        isImporting = true
        Task {
            var problems: [String] = []
            for file in files {
                do {
                    let url = file.url
                    let meta = try await Task.detached(priority: .userInitiated) {
                        try Disk.importPDF(from: url, folderID: folderID)
                    }.value
                    documents.append(meta)
                } catch {
                    problems.append(error.localizedDescription)
                }
                if file.hasAccess {
                    file.url.stopAccessingSecurityScopedResource()
                }
            }
            isImporting = false
            if !problems.isEmpty {
                errorMessage = problems.joined(separator: "\n")
            }
        }
    }
}
