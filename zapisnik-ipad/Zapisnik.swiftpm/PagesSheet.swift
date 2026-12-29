import SwiftUI

/// Přehled stránek pro rychlý skok.
struct PagesSheet: View {
    let meta: DocumentMeta
    let currentPage: Int
    let select: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    private let columns = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 20)]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    grid
                }
                .onAppear {
                    proxy.scrollTo(currentPage, anchor: .center)
                }
            }
            .navigationTitle("Stránky")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zavřít") { dismiss() }
                }
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 22) {
            ForEach(meta.pages.indices, id: \.self) { page in
                PageCell(meta: meta, page: page, isCurrent: page == currentPage) {
                    select(page)
                }
                .id(page)
            }
        }
        .padding(24)
    }
}

private struct PageCell: View {
    let meta: DocumentMeta
    let page: Int
    let isCurrent: Bool
    let action: () -> Void

    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                PagePreview(image: image)
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(.tint, lineWidth: 3)
                        }
                    }
                Text("\(page + 1)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Strana \(page + 1)")
        .task {
            if image == nil {
                image = await ThumbnailWorker.shared.page(page, of: meta, width: 320)
            }
        }
    }
}
