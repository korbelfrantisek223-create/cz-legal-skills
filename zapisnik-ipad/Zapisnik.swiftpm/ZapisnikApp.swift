import SwiftUI

@main
struct ZapisnikApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var search = SearchModel()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
                .environmentObject(search)
                .environment(\.locale, Locale(identifier: "cs_CZ"))
        }
    }
}
