import Foundation

/// The relay API key now lives server-side only (see PaperReader/backend) —
/// the client just needs to know which backend to talk to.
enum AppConfig {
    static var baseURL: String {
        get { UserDefaults.standard.string(forKey: "backendBaseURL") ?? "https://paper.wenzheng-app.cn" }
        set { UserDefaults.standard.set(newValue, forKey: "backendBaseURL") }
    }
}
