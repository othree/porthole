import Foundation

/// Looks up the app's text in the language macOS chose for it. The Traditional Chinese
/// text is the key, and is what shows when no translation is found. `%@` marks where
/// each argument goes; a translation may reorder them with `%1$@`, `%2$@`. A percent sign is
/// written `%%` in keys and translations alike, so the text always goes through `String(format:)`;
/// `Scripts/l10n.py check` reports a lone `%`.
/// A key may end in `##context` where the same Chinese needs different translations;
/// the context is dropped when no translation is found.
func L(_ key: String, _ args: Any...) -> String {
    let fallback = key.range(of: "##").map { String(key[..<$0.lowerBound]) } ?? key
    let format = Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
    guard format.contains("%") else { return format }
    return String(format: format, arguments: args.map { String(describing: $0) as NSString })
}

/// The translation of a format for `String(format:)`, which may hold `%d` and `%.1f` as well as `%@`.
func LFormat(_ key: String) -> String {
    let fallback = key.range(of: "##").map { String(key[..<$0.lowerBound]) } ?? key
    return Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
}
