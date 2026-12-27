import Foundation
import PDFKit

/// Nalezená stránka.
struct PageHit: Hashable, Identifiable {
    let page: Int
    /// U dlouhých seznamů se ukázka připraví, až když má být vidět.
    let snippet: Snippet?
    var id: Int { page }
}

/// Nálezy v jednom dokumentu.
struct DocumentHits: Identifiable {
    let id: UUID
    let match: SearchQuery.Match
    let pages: [PageHit]
}

/// Text všech PDF v knihovně. Vytáhne se jednou a uloží se vedle PDF, takže
/// další spuštění je okamžité. Nic neopouští iPad.
actor SearchIndex {
    static let shared = SearchIndex()

    enum Content {
        case text
        /// Sken: stránky jsou jen obrázky.
        case empty
        case unreadable
    }

    private struct StoredText: Codable {
        var version: Int
        var pages: [String]
    }

    private struct Entry {
        let pages: [String]
        let folded: [[UInt8]]

        var isEmpty: Bool {
            folded.allSatisfy(\.isEmpty)
        }
    }

    private static let version = 1
    private static let readySnippets = 6
    private var entries: [UUID: Entry] = [:]

    /// Připraví dokument k hledání.
    func prepare(_ id: UUID) async -> Content {
        if let entry = entries[id] {
            return entry.isEmpty ? .empty : .text
        }
        guard let pages = await loadPages(of: id) else { return .unreadable }
        var folded: [[UInt8]] = []
        folded.reserveCapacity(pages.count)
        for (number, page) in pages.enumerated() {
            folded.append(FoldedText(page).bytes)
            // Hledání nesmí čekat, než se zpracuje dlouhý dokument.
            if number % 10 == 9 { await Task.yield() }
        }
        let entry = Entry(pages: pages, folded: folded)
        entries[id] = entry
        return entry.isEmpty ? .empty : .text
    }

    func forget(_ id: UUID) {
        entries[id] = nil
    }

    private func loadPages(of id: UUID) async -> [String]? {
        let url = Disk.text(of: id)
        if let data = try? Data(contentsOf: url),
           let stored = try? JSONDecoder().decode(StoredText.self, from: data),
           stored.version == SearchIndex.version {
            return stored.pages
        }
        guard let pdf = PDFDocument(url: Disk.sourcePDF(of: id)) else { return nil }
        var pages: [String] = []
        for index in 0..<pdf.pageCount {
            let text = autoreleasepool { pdf.page(at: index)?.string ?? "" }
            pages.append(text)
            if index % 5 == 4 { await Task.yield() }
        }
        if let data = try? JSONEncoder().encode(StoredText(version: SearchIndex.version, pages: pages)) {
            // Text se dá kdykoli vytáhnout znovu, proto chyba zápisu nevadí.
            try? data.write(to: url, options: .atomic)
        }
        return pages
    }

    // MARK: Hledání

    /// Přesné nálezy první, v dokumentu pak podle stránek.
    func search(_ query: SearchQuery, in documents: [UUID]) -> [DocumentHits] {
        var result: [DocumentHits] = []
        for id in documents {
            if Task.isCancelled { return [] }
            guard let entry = entries[id] else { continue }
            var found: [(match: SearchQuery.Match, page: Int)] = []
            for (page, bytes) in entry.folded.enumerated() {
                if let match = query.match(in: bytes) {
                    found.append((match, page))
                }
            }
            guard let best = found.map(\.match).min() else { continue }
            found.sort { ($0.match, $0.page) < ($1.match, $1.page) }
            let pages = found.enumerated().map { order, hit in
                PageHit(
                    page: hit.page,
                    snippet: order < SearchIndex.readySnippets ? snippet(for: query, in: id, page: hit.page) : nil
                )
            }
            result.append(DocumentHits(id: id, match: best, pages: pages))
        }
        return result.sorted { ($0.match, -$0.pages.count) < ($1.match, -$1.pages.count) }
    }

    /// Stránky dokumentu, na kterých se hledaný text vyskytuje.
    func pages(matching query: SearchQuery, in id: UUID) -> [Int] {
        guard let entry = entries[id] else { return [] }
        return entry.folded.indices.filter { query.match(in: entry.folded[$0]) != nil }
    }

    func snippet(for query: SearchQuery, in id: UUID, page: Int) -> Snippet? {
        guard let entry = entries[id], entry.pages.indices.contains(page) else { return nil }
        let text = entry.pages[page]
        let folded = FoldedText(text)
        guard let range = query.hits(in: folded.bytes).first?.first else { return nil }
        return Snippet(text: text, range: folded.sourceRange(of: range))
    }
}

/// Místo nálezu na stránce, v jednotkách rukopisu.
struct PlacedHit: Equatable {
    let page: Int
    let rects: [CGRect]
}

/// Zjistí, kde přesně na stránce nález leží.
enum HitLocator {
    static func locate(_ query: SearchQuery, in meta: DocumentMeta, pages: [Int]) async -> [PlacedHit] {
        await Task.detached(priority: .userInitiated) {
            guard let pdf = PDFDocument(url: Disk.sourcePDF(of: meta.id)) else { return [] }
            var result: [PlacedHit] = []
            for index in pages where meta.pages.indices.contains(index) && !Task.isCancelled {
                autoreleasepool {
                    guard let page = pdf.page(at: index), let text = page.string else { return }
                    let folded = FoldedText(text)
                    let transform = PDFGeometry.toInk(page, size: meta.pages[index])
                    for hit in query.hits(in: folded.bytes) {
                        let rects = hit.flatMap { part in
                            lineRects(of: folded.sourceRange(of: part), on: page)
                        }
                        if !rects.isEmpty {
                            result.append(PlacedHit(page: index, rects: rects.map { $0.applying(transform) }))
                        }
                    }
                }
            }
            return result
        }.value
    }

    private static func lineRects(of range: NSRange, on page: PDFPage) -> [CGRect] {
        guard let selection = page.selection(for: range) else { return [] }
        return selection.selectionsByLine()
            .map { $0.bounds(for: page) }
            .filter { $0.width > 0.5 && $0.height > 0.5 }
    }
}
