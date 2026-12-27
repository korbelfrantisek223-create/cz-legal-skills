import Foundation
import PDFKit
import PencilKit

/// Veškerá práce se soubory. Struktura na disku:
///
///     Documents/Zapisnik/library.json            seznam předmětů (+ záložní kopie)
///     Documents/Zapisnik/Dokumenty/<id>/meta.json údaje o dokumentu (+ záložní kopie)
///     Documents/Zapisnik/Dokumenty/<id>/source.pdf původní, nikdy neměněné PDF
///     Documents/Zapisnik/Dokumenty/<id>/ink/00000.drawing rukopis po stránkách
///     Documents/Zapisnik/Dokumenty/<id>/text.json text PDF pro hledání, dá se vytvořit znovu
///
/// Rukopis je oddělený od seznamů: i kdyby se seznam poškodil, dá se
/// knihovna znovu sestavit ze složek na disku.
enum Disk {
    // MARK: Cesty

    static var root: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Zapisnik", isDirectory: true)
    }

    static var documentsRoot: URL {
        root.appendingPathComponent("Dokumenty", isDirectory: true)
    }

    static func directory(of id: UUID) -> URL {
        documentsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func sourcePDF(of id: UUID) -> URL {
        directory(of: id).appendingPathComponent("source.pdf")
    }

    static func thumbnail(of id: UUID) -> URL {
        directory(of: id).appendingPathComponent("thumb.jpg")
    }

    static func text(of id: UUID) -> URL {
        directory(of: id).appendingPathComponent("text.json")
    }

    static func inkDirectory(of id: UUID) -> URL {
        directory(of: id).appendingPathComponent("ink", isDirectory: true)
    }

    static func ink(of id: UUID, page: Int) -> URL {
        inkDirectory(of: id).appendingPathComponent(String(format: "%05d.drawing", page))
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// Smaže zbytky exportů, importů a záloh z minulých spuštění.
    static func cleanTemporaryFiles() {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let ours = ["export-", "import-", "zaloha-", "kontrola-", "obnova-"]
        for name in names where ours.contains(where: name.hasPrefix) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: JSON ve dvou kopiích

    private static func backupURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("zaloha.json")
    }

    static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
        try data.write(to: backupURL(for: url), options: .atomic)
    }

    /// Přečte hlavní soubor, a když nejde, tak záložní kopii.
    /// Poškozený soubor se nemaže, jen se odloží stranou.
    static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        if let value = decode(type, at: url) {
            return value
        }
        if exists(url) {
            try? FileManager.default.copyItem(at: url, to: damagedURL(for: url))
        }
        let backup = backupURL(for: url)
        guard let value = decode(type, at: backup) else { return nil }
        if let data = try? Data(contentsOf: backup) {
            try? data.write(to: url, options: .atomic)
        }
        return value
    }

    private static func decode<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func damagedURL(for url: URL) -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        return url.appendingPathExtension("poskozeno-\(stamp)")
    }

    // MARK: Předměty a dokumenty

    private static var libraryURL: URL {
        root.appendingPathComponent("library.json")
    }

    static func saveFolders(_ folders: [Folder]) throws {
        try makeDirectory(root)
        try writeJSON(folders, to: libraryURL)
    }

    static func loadFolders() -> [Folder] {
        readJSON([Folder].self, from: libraryURL) ?? []
    }

    static func saveMeta(_ meta: DocumentMeta) throws {
        let directory = Disk.directory(of: meta.id)
        try makeDirectory(directory)
        try writeJSON(meta, to: directory.appendingPathComponent("meta.json"))
    }

    static func loadDocuments() -> [DocumentMeta] {
        let contents = try? FileManager.default.contentsOfDirectory(
            at: documentsRoot,
            includingPropertiesForKeys: nil
        )
        var result: [DocumentMeta] = []
        for directory in contents ?? [] {
            guard let id = UUID(uuidString: directory.lastPathComponent) else { continue }
            let metaURL = directory.appendingPathComponent("meta.json")
            if let meta = readJSON(DocumentMeta.self, from: metaURL), !meta.pages.isEmpty {
                result.append(meta)
            } else if let meta = rebuildMeta(id: id) {
                try? saveMeta(meta)
                result.append(meta)
            }
        }
        return result
    }

    /// Znovu sestaví údaje o dokumentu z toho, co je na disku.
    private static func rebuildMeta(id: UUID) -> DocumentMeta? {
        var pages: [PageSize] = []
        var kind = DocumentKind.pdf
        if let pdf = PDFDocument(url: sourcePDF(of: id)) {
            pages = PDFGeometry.pageSizes(of: pdf)
        }
        if pages.isEmpty {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: inkDirectory(of: id).path)) ?? []
            let numbers = files.compactMap { name -> Int? in
                name.hasSuffix(".drawing") ? Int(name.dropLast(".drawing".count)) : nil
            }
            guard let last = numbers.max() else { return nil }
            kind = .notebook
            pages = Array(repeating: PageSize.a4, count: last + 1)
        }
        return DocumentMeta(
            id: id,
            folderID: UUID(),
            name: "Obnovený dokument",
            kind: kind,
            paper: .lined,
            pages: pages,
            createdAt: Date(),
            modifiedAt: Date(),
            lastPage: 0
        )
    }

    static func deleteDocument(_ id: UUID) throws {
        let directory = Disk.directory(of: id)
        if exists(directory) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: Import PDF

    /// Zkopíruje PDF do aplikace. Nejdřív do dočasné složky, na místo se
    /// přesune až hotové – přerušený import tak nenechá v knihovně nic rozbitého.
    static func importPDF(from source: URL, folderID: UUID) throws -> DocumentMeta {
        let id = UUID()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-" + id.uuidString, isDirectory: true)
        try makeDirectory(staging)
        defer { try? FileManager.default.removeItem(at: staging) }

        let target = staging.appendingPathComponent("source.pdf")
        try coordinatedCopy(from: source, to: target)

        let title = source.deletingPathExtension().lastPathComponent
        guard let pdf = PDFDocument(url: target) else {
            throw AppError("Soubor „\(title)“ není platné PDF.")
        }
        if pdf.isLocked {
            throw AppError("PDF „\(title)“ je chráněné heslem. Nejdřív heslo odstraňte.")
        }
        let pages = PDFGeometry.pageSizes(of: pdf)
        guard !pages.isEmpty else {
            throw AppError("PDF „\(title)“ nemá žádné stránky.")
        }

        let now = Date()
        let meta = DocumentMeta(
            id: id,
            folderID: folderID,
            name: title,
            kind: .pdf,
            paper: .blank,
            pages: pages,
            createdAt: now,
            modifiedAt: now,
            lastPage: 0
        )
        try writeJSON(meta, to: staging.appendingPathComponent("meta.json"))
        try makeDirectory(documentsRoot)
        try FileManager.default.moveItem(at: staging, to: directory(of: id))
        return meta
    }

    /// Koordinované čtení zajistí, že se soubor z iCloudu nebo Disku nejdřív stáhne.
    static func coordinatedCopy(from source: URL, to target: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do {
                try FileManager.default.copyItem(at: url, to: target)
            } catch {
                copyError = error
            }
        }
        if let error = coordinationError {
            throw error
        }
        if let error = copyError {
            throw error
        }
    }

    // MARK: Rukopis

    /// Vrátí prázdnou kresbu, když stránka ještě žádnou nemá. Když soubor
    /// existuje, ale nejde přečíst, vyhodí chybu.
    static func readInk(of id: UUID, page: Int) throws -> PKDrawing {
        let url = ink(of: id, page: page)
        guard exists(url) else { return PKDrawing() }
        let data = try Data(contentsOf: url)
        return try PKDrawing(data: data)
    }

    static func writeInk(_ drawing: PKDrawing, of id: UUID, page: Int) throws {
        try makeDirectory(inkDirectory(of: id))
        try drawing.dataRepresentation().write(to: ink(of: id, page: page), options: .atomic)
    }
}
