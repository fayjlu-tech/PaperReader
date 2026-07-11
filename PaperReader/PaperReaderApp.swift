import SwiftUI
import SwiftData

@main
struct PaperReaderApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .task {
                    // On-device StoreKit entitlement check (no backend).
                    await SubscriptionManager.shared.refreshEntitlements()
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    // The local LLM holds ~1.5GB — free it under memory
                    // pressure; it lazily reloads on the next AI call.
                    Task { await LlamaRuntime.shared.unload() }
                }
        }
        .modelContainer(for: [PaperDocument.self, Excerpt.self])
    }
}
