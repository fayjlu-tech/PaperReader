import Foundation

/// The language the on-device/BYOK model should respond in. Derived from the
/// device's preferred language rather than a separate in-app setting — the
/// app only ships zh-Hans and en UI, so this maps 1:1 onto whichever of
/// those the system picked for the app.
enum AppLanguage {
    static var isChinese: Bool {
        Bundle.main.preferredLocalizations.first == "zh-Hans"
    }

    /// The name of the language to ask the model to answer in, used inside
    /// AI prompts (e.g. "请用中文简要总结…" vs "Summarize concisely in
    /// English…"). Kept as a single flag rather than a full Locale, since we
    /// only ever pick between these two prompt templates.
    static var respondInChinese: Bool { isChinese }
}
