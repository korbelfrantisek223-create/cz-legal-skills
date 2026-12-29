import Foundation
import CoreGraphics

/// Část knihovny: škola, nebo práce.
enum Area: String, Codable, Hashable, CaseIterable, Identifiable {
    case study = "studium"
    case office = "kancelar"

    var id: String { rawValue }

    var title: String {
        self == .study ? "Studium" : "Kancelář"
    }

    /// Jak se v téhle části říká složkám.
    var foldersTitle: String {
        self == .study ? "Předměty" : "Spisy"
    }

    var newFolderTitle: String {
        self == .study ? "Nový předmět" : "Nový spis"
    }

    var other: Area {
        self == .study ? .office : .study
    }
}

/// Předmět nebo spis – složka v knihovně.
struct Folder: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var createdAt: Date
    var area: Area = .study
}

extension Folder {
    /// Knihovny z verzí bez Kanceláře patří celé do Studia.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        area = (try? values.decode(Area.self, forKey: .area)) ?? .study
    }
}

enum DocumentKind: String, Codable, Hashable {
    case pdf
    case notebook
}

enum Paper: String, Codable, Hashable {
    case blank
    case lined
}

/// Velikost stránky v bodech PDF, už po započtení otočení a ořezu.
struct PageSize: Codable, Hashable {
    var width: Double
    var height: Double

    static let a4 = PageSize(width: 595.28, height: 841.89)

    var cgSize: CGSize {
        CGSize(width: width, height: height)
    }

    /// Velikost stránky v jednotkách, ve kterých se ukládá rukopis.
    var inkSize: CGSize {
        CGSize(width: InkSpace.pageWidth, height: InkSpace.pageWidth * CGFloat(height / width))
    }
}

/// Rukopis se ukládá v souřadnicích stránky, která je vždy 800 jednotek široká.
/// Nezávisí tedy na přiblížení ani na otočení iPadu. Hodnotu nikdy neměnit,
/// jinak by se posunuly už uložené poznámky.
enum InkSpace {
    static let pageWidth: CGFloat = 800
}

/// Jedno PDF nebo jeden sešit.
struct DocumentMeta: Codable, Identifiable, Hashable {
    var id: UUID
    var folderID: UUID
    var name: String
    var kind: DocumentKind
    var paper: Paper
    var pages: [PageSize]
    var createdAt: Date
    var modifiedAt: Date
    var lastPage: Int
    /// Kdy byl dokument naposledy otevřený, pro řadu Pokračovat.
    var openedAt: Date?
}

/// Hlášení chyb srozumitelná uživateli.
struct AppError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}

enum Czech {
    static func pages(_ count: Int) -> String {
        switch count {
        case 1: return "1 strana"
        case 2, 3, 4: return "\(count) strany"
        default: return "\(count) stran"
        }
    }

    static func documents(_ count: Int) -> String {
        switch count {
        case 0: return "Prázdné"
        case 1: return "1 dokument"
        case 2, 3, 4: return "\(count) dokumenty"
        default: return "\(count) dokumentů"
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "cs_CZ")
        formatter.dateFormat = "d. M. yyyy"
        return formatter
    }()

    static func date(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }
}
