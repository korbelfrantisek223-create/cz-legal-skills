import SwiftUI
import UIKit

// MARK: Dotaz na název

/// Popis dialogu, který se ptá na název (nový předmět, přejmenování).
struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let confirm: String
    let initial: String
    let action: (String) -> Void
}

private struct NamePromptModifier: ViewModifier {
    @Binding var prompt: NamePrompt?
    @State private var text = ""
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .onChange(of: prompt?.id) { _, newValue in
                if newValue != nil {
                    text = prompt?.initial ?? ""
                    isShown = true
                }
            }
            .onChange(of: isShown) { _, shown in
                if !shown {
                    prompt = nil
                }
            }
            .alert(prompt?.title ?? "", isPresented: $isShown, presenting: prompt) { current in
                TextField("Název", text: $text)
                Button("Zrušit", role: .cancel) {}
                Button(current.confirm) {
                    confirm(current)
                }
            }
    }

    private func confirm(_ current: NamePrompt) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            current.action(name)
        }
    }
}

// MARK: Chyby

private struct ErrorAlertModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert("Něco se nepovedlo", isPresented: isPresented, presenting: message) { _ in
            Button("OK", role: .cancel) {}
        } message: { text in
            Text(text)
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { message != nil },
            set: { shown in
                if !shown {
                    message = nil
                }
            }
        )
    }
}

private struct InfoAlertModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert("Hotovo", isPresented: isPresented, presenting: message) { _ in
            Button("OK", role: .cancel) {}
        } message: { text in
            Text(text)
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { message != nil },
            set: { shown in
                if !shown {
                    message = nil
                }
            }
        )
    }
}

// MARK: Potvrzení smazání

struct DeleteRequest {
    let title: String
    let message: String
    let action: () -> Void
}

private struct DeleteAlertModifier: ViewModifier {
    @Binding var request: DeleteRequest?

    func body(content: Content) -> some View {
        content.alert(request?.title ?? "", isPresented: isPresented, presenting: request) { current in
            Button("Zrušit", role: .cancel) {}
            Button("Smazat", role: .destructive) {
                current.action()
            }
        } message: { current in
            Text(current.message)
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { request != nil },
            set: { shown in
                if !shown {
                    request = nil
                }
            }
        )
    }
}

extension View {
    func namePrompt(_ prompt: Binding<NamePrompt?>) -> some View {
        modifier(NamePromptModifier(prompt: prompt))
    }

    func errorAlert(_ message: Binding<String?>) -> some View {
        modifier(ErrorAlertModifier(message: message))
    }

    func infoAlert(_ message: Binding<String?>) -> some View {
        modifier(InfoAlertModifier(message: message))
    }

    func deleteAlert(_ request: Binding<DeleteRequest?>) -> some View {
        modifier(DeleteAlertModifier(request: request))
    }
}

// MARK: Sdílení

/// Hotový soubor k odeslání do sdílecí nabídky.
struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// Systémová nabídka sdílení (Disk Google, Soubory, AirDrop…).
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    /// Zavolá se, jen když uživatel soubor opravdu uložil nebo odeslal.
    var onCompleted: () -> Void = {}

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let onCompleted = self.onCompleted
        controller.completionWithItemsHandler = { _, completed, _, _ in
            if completed {
                onCompleted()
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Průběh delší práce přes celou obrazovku.
struct BusyOverlay: View {
    let title: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.15)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text(title)
                    .font(.headline)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        }
    }
}
