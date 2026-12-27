import SwiftUI

@main
struct ZapisnikApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
                .environment(\.locale, Locale(identifier: "cs_CZ"))
        }
    }
}
