import SwiftUI
import SwiftData

@main
struct PaperReaderApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .task {
                    await SubscriptionManager.shared.refreshEntitlements()
                }
        }
        .modelContainer(for: PaperDocument.self)
    }
}
