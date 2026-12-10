import Foundation

/// Pages of Tembra on xprn.dev, in French for a French interface and in English otherwise
/// (the only two languages of the site).
enum TembraLinks {
    private static var language: String { Locale.current.language.languageCode?.identifier == "fr" ? "fr" : "en" }
    private static func page(_ path: String) -> URL { URL(string: "https://xprn.dev/\(language)/tembra\(path)")! }

    static var support: URL { page("/support") }
    static var privacy: URL { page("/privacy") }
    /// Download page of the Mac app: the latest version, its date and its notes.
    static var macDownload: URL { page("/mac") }

    /// Notices of the open source components shipped in the app.
    static var thirdPartyNotices: String {
        Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}
