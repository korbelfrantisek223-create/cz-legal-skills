import AppleArchive
import Foundation
import System

/// Celá knihovna v jednom souboru a zpátky.
///
/// Záloha je archiv Applu (.aar), na Macu se rozbalí poklepáním. Obnova nikdy
/// nic nepřepíše ani nesmaže: jen přidá, co v knihovně chybí.
enum Backup {
    struct Outcome: Equatable {
        /// Dokumenty, které v knihovně chyběly.
        var added = 0
        /// Dokumenty, které se od zálohy změnily; ze zálohy přibyla druhá kopie.
        var copied = 0
        /// Dokumenty, které už tu jsou ve stejné podobě.
        var unchanged = 0
    }

    // MARK: Zálohování

    static func create() async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let folder = try makeTemporaryDirectory("zaloha")
            do {
                let url = folder.appendingPathComponent(fileName(for: Date()))
                // Kopie na disku Applu nezabírá místo a při zálohování se nemění.
                let snapshot = folder.appendingPathComponent("snimek", isDirectory: true)
                try FileManager.default.copyItem(at: Disk.root, to: snapshot)
                try archive(snapshot, to: url)
                try verify(url, against: snapshot)
                try? FileManager.default.removeItem(at: snapshot)
                return url
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }.value
    }

    /// Zálohu hned zkusí rozbalit a porovná velikost každého souboru.
    private static func verify(_ url: URL, against library: URL) throws {
        let folder = try makeTemporaryDirectory("kontrola")
        defer { try? FileManager.default.removeItem(at: folder) }
        try extract(url, to: folder)
        guard try fileSizes(in: folder) == fileSizes(in: library) else {
            throw AppError("Záloha není úplná. Zkuste to prosím znovu.")
        }
    }

    private static func fileSizes(in directory: URL) throws -> [String: Int] {
        var result: [String: Int] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: directory.path) {
            let url = directory.appendingPathComponent(path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values.isRegularFile == true {
                result[path] = values.fileSize ?? 0
            }
        }
        return result
    }

    private static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return "Zápisník \(formatter.string(from: date)).aar"
    }

    // MARK: Obnova

    static func restore(from source: URL) async throws -> Outcome {
        try await Task.detached(priority: .userInitiated) {
            let folder = try makeTemporaryDirectory("obnova")
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("zaloha.aar")
            try Disk.coordinatedCopy(from: source, to: file)
            let library = folder.appendingPathComponent("Zapisnik", isDirectory: true)
            try Disk.makeDirectory(library)
            do {
                try extract(file, to: library)
            } catch {
                throw AppError("Soubor „\(source.lastPathComponent)“ není záloha Zápisníku, nebo je poškozený.")
            }
            return try merge(library)
        }.value
    }

    private static func merge(_ library: URL) throws -> Outcome {
        let documents = library.appendingPathComponent("Dokumenty", isDirectory: true)
        let savedFolders = Disk.readJSON([Folder].self, from: library.appendingPathComponent("library.json"))
        guard savedFolders != nil || Disk.exists(documents) else {
            throw AppError("V souboru není záloha Zápisníku.")
        }

        // Předměty první: dokument tak nikdy nezůstane bez předmětu.
        var folders = Disk.loadFolders()
        let known = Set(folders.map(\.id))
        folders += (savedFolders ?? []).filter { !known.contains($0.id) }
        try Disk.saveFolders(folders)

        var outcome = Outcome()
        let present = Disk.loadDocuments()
        try Disk.makeDirectory(Disk.documentsRoot)
        let directories = Disk.exists(documents)
            ? try FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)
            : []
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent) else { continue }
            guard Disk.exists(Disk.directory(of: id)) else {
                // I s nečitelnými údaji: knihovna si je umí sestavit znovu.
                try FileManager.default.moveItem(at: directory, to: Disk.directory(of: id))
                outcome.added += 1
                continue
            }
            let metaURL = directory.appendingPathComponent("meta.json")
            guard var meta = Disk.readJSON(DocumentMeta.self, from: metaURL),
                  let current = present.first(where: { $0.id == id }),
                  current.modifiedAt != meta.modifiedAt
            else {
                outcome.unchanged += 1
                continue
            }
            // Změněný dokument: nechá se současná verze a ze zálohy přibude kopie.
            let name = meta.name + " (ze zálohy)"
            if present.contains(where: { $0.name == name && $0.modifiedAt == meta.modifiedAt }) {
                outcome.unchanged += 1
                continue
            }
            meta.id = UUID()
            meta.name = name
            try Disk.writeJSON(meta, to: metaURL)
            try FileManager.default.moveItem(at: directory, to: Disk.directory(of: meta.id))
            outcome.copied += 1
        }
        return outcome
    }

    // MARK: Archiv

    private static func archive(_ directory: URL, to url: URL) throws {
        let failure = AppError("Zálohu se nepodařilo zapsat. Zkontrolujte, jestli má iPad volné místo.")
        guard let keys = ArchiveHeader.FieldKeySet("TYP,PAT,DAT,MOD,MTM"),
              let file = ArchiveByteStream.fileStream(
                path: FilePath(url.path),
                mode: .writeOnly,
                options: [.create, .truncate],
                permissions: FilePermissions(rawValue: 0o644)
              )
        else { throw failure }
        defer { try? file.close() }
        guard let compressed = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: file) else {
            throw failure
        }
        defer { try? compressed.close() }
        guard let encoder = ArchiveStream.encodeStream(writingTo: compressed) else { throw failure }
        defer { try? encoder.close() }
        do {
            try encoder.writeDirectoryContents(archiveFrom: FilePath(directory.path), keySet: keys)
        } catch {
            throw failure
        }
    }

    private static func extract(_ url: URL, to directory: URL) throws {
        let failure = AppError("Zálohu se nepodařilo přečíst.")
        guard let file = ArchiveByteStream.fileStream(
            path: FilePath(url.path),
            mode: .readOnly,
            options: [],
            permissions: FilePermissions(rawValue: 0o644)
        ) else { throw failure }
        defer { try? file.close() }
        guard let decompressed = ArchiveByteStream.decompressionStream(readingFrom: file) else { throw failure }
        defer { try? decompressed.close() }
        guard let decoder = ArchiveStream.decodeStream(readingFrom: decompressed) else { throw failure }
        defer { try? decoder.close() }
        guard let extractor = ArchiveStream.extractStream(
            extractingTo: FilePath(directory.path),
            flags: [.ignoreOperationNotPermitted]
        ) else { throw failure }
        defer { try? extractor.close() }
        _ = try ArchiveStream.process(readingFrom: decoder, writingTo: extractor)
    }

    // MARK: Dočasné soubory

    private static func makeTemporaryDirectory(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(prefix + "-" + UUID().uuidString, isDirectory: true)
        try Disk.makeDirectory(url)
        return url
    }
}
