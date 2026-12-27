import Foundation
import PencilKit

/// Rukopis otevřeného dokumentu. Každá stránka má vlastní soubor.
/// Změny se ukládají samy krátce po dopsání a znovu při každém odchodu z aplikace.
@MainActor
final class InkStore: NSObject {
    private struct Entry {
        var drawing: PKDrawing
        var version = 0
        var savedVersion = 0
    }

    private struct Job {
        let page: Int
        let version: Int
        let drawing: PKDrawing
        let moveDamagedAside: Bool
    }

    var onError: ((String) -> Void)?

    /// Změnilo se od otevření něco?
    private(set) var hasChanges = false

    private let documentID: UUID
    private var entries: [Int: Entry] = [:]
    /// Stránky, jejichž soubor nešel přečíst. Nesmí se bez zálohy přepsat.
    private var unreadable: Set<Int> = []
    private let queue = DispatchQueue(label: "zapisnik.ukladani", qos: .userInitiated)

    init(documentID: UUID) {
        self.documentID = documentID
        super.init()
    }

    // MARK: Čtení

    func drawing(at page: Int) -> PKDrawing {
        if let entry = entries[page] {
            return entry.drawing
        }
        var drawing = PKDrawing()
        do {
            drawing = try Disk.readInk(of: documentID, page: page)
        } catch {
            unreadable.insert(page)
            onError?("Poznámky na straně \(page + 1) se nepodařilo přečíst. Původní soubor zůstal uložený v iPadu. \(error.localizedDescription)")
        }
        entries[page] = Entry(drawing: drawing)
        return drawing
    }

    /// Uvolní z paměti stránku, která není vidět a je uložená.
    func release(page: Int) {
        if let entry = entries[page], entry.version == entry.savedVersion {
            entries[page] = nil
        }
    }

    // MARK: Zápis

    func set(_ drawing: PKDrawing, at page: Int) {
        var entry = entries[page] ?? Entry(drawing: drawing)
        entry.drawing = drawing
        entry.version += 1
        entries[page] = entry
        hasChanges = true
        scheduleSave(after: 0.6)
    }

    private func scheduleSave(after delay: TimeInterval) {
        cancelScheduledSave()
        perform(#selector(saveInBackground), with: nil, afterDelay: delay, inModes: [.common])
    }

    private func cancelScheduledSave() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveInBackground), object: nil)
    }

    private func pendingJobs() -> [Job] {
        entries.compactMap { page, entry in
            guard entry.version != entry.savedVersion else { return nil }
            return Job(
                page: page,
                version: entry.version,
                drawing: entry.drawing,
                moveDamagedAside: unreadable.contains(page)
            )
        }
    }

    @objc private func saveInBackground() {
        let jobs = pendingJobs()
        guard !jobs.isEmpty else { return }
        let id = documentID
        queue.async { [weak self] in
            let errors = InkStore.write(jobs, documentID: id)
            DispatchQueue.main.async { [weak self] in
                self?.finish(jobs, errors: errors, retry: true)
            }
        }
    }

    /// Uloží vše hned a počká na dokončení. Vrací false, když se zápis nepovedl.
    func flush() -> Bool {
        cancelScheduledSave()
        let jobs = pendingJobs()
        guard !jobs.isEmpty else { return true }
        let id = documentID
        let errors = queue.sync {
            InkStore.write(jobs, documentID: id)
        }
        finish(jobs, errors: errors, retry: false)
        return errors.isEmpty
    }

    private func finish(_ jobs: [Job], errors: [Int: String], retry: Bool) {
        for job in jobs where errors[job.page] == nil {
            if var entry = entries[job.page] {
                entry.savedVersion = max(entry.savedVersion, job.version)
                entries[job.page] = entry
            }
            unreadable.remove(job.page)
        }
        if retry, let reason = errors.values.first {
            onError?("Poslední změny se nepodařilo uložit, zkusím to za chvíli znovu. \(reason)")
            scheduleSave(after: 10)
        }
    }

    /// Běží mimo hlavní vlákno. Vrací chyby podle čísla stránky.
    nonisolated private static func write(_ jobs: [Job], documentID: UUID) -> [Int: String] {
        var errors: [Int: String] = [:]
        for job in jobs {
            do {
                let url = Disk.ink(of: documentID, page: job.page)
                if job.moveDamagedAside, Disk.exists(url) {
                    try FileManager.default.moveItem(at: url, to: Disk.damagedURL(for: url))
                }
                try Disk.writeInk(job.drawing, of: documentID, page: job.page)
            } catch {
                errors[job.page] = error.localizedDescription
            }
        }
        return errors
    }
}
