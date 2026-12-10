import Foundation

/// A language a session can be transcribed in. The compte rendu is written in the same language.
/// Only languages Apple's SpeechTranscriber recognizes are offered.
public enum SpeechLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case french = "fr", german = "de", italian = "it", english = "en", spanish = "es"
    case portugueseBrazil = "pt-BR", portuguesePortugal = "pt-PT"

    public var id: String { rawValue }

    /// Transcriber locales for this language, most common first.
    public var locales: [String] {
        switch self {
        case .french: ["fr-FR", "fr-CH", "fr-BE", "fr-CA"]
        case .german: ["de-DE", "de-CH", "de-AT"]
        case .italian: ["it-IT", "it-CH"]
        case .english: ["en-US", "en-GB", "en-AU", "en-CA", "en-IE", "en-NZ", "en-ZA", "en-IN", "en-SG"]
        case .spanish: ["es-ES", "es-MX", "es-US", "es-CL"]
        case .portugueseBrazil: ["pt-BR"]
        case .portuguesePortugal: ["pt-PT"]
        }
    }

    /// Locales to try, the device's own region first (a Swiss device transcribes German as de-CH).
    public func candidates(region: String? = Locale.current.region?.identifier) -> [String] {
        guard let region, let local = locales.first(where: { $0.hasSuffix("-\(region)") }) else { return locales }
        return [local] + locales.filter { $0 != local }
    }

    /// The language's name in itself ("Deutsch", "Português (Brasil)"), so anyone recognizes their own.
    public var nativeName: String {
        let locale = Locale(identifier: rawValue)
        let name = locale.localizedString(forIdentifier: rawValue) ?? rawValue
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    /// The language's name in the interface language, for sentences ("allemand", "German").
    public var displayName: String { Locale.current.localizedString(forIdentifier: rawValue) ?? rawValue }

    /// The language of a transcriber locale identifier ("de-CH" → German, "pt-BR" → Brazilian Portuguese).
    /// Accepts both separators ("de_CH") and a bare language code; Portuguese without a region
    /// ("pt", "pt-AO") is Brazilian unless it names Portugal, like `deviceDefault`.
    public init?(localeIdentifier: String) {
        let parts = localeIdentifier.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        guard let code = parts.first?.lowercased(), code.count == 2 || code.count == 3 else { return nil }
        let region = parts.dropFirst().last { $0.count == 2 }?.uppercased()
        if code == "pt" { self = region == "PT" ? .portuguesePortugal : .portugueseBrazil; return }
        guard let match = Self(rawValue: code) else { return nil }
        self = match
    }

    /// The first preferred language of the device that Tembra can transcribe, else English.
    public static func deviceDefault(preferred: [String] = Locale.preferredLanguages) -> SpeechLanguage {
        for identifier in preferred {
            let locale = Locale(identifier: identifier)
            guard let code = locale.language.languageCode?.identifier else { continue }
            if code == "pt" { return locale.region?.identifier == "PT" ? .portuguesePortugal : .portugueseBrazil }
            if let language = SpeechLanguage(rawValue: code) { return language }
        }
        return .english
    }

    private static let defaultsKey = "transcriptionLanguage"

    /// The language last chosen on this device, else the device's own language.
    public static var preferred: SpeechLanguage {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(SpeechLanguage.init(rawValue:)) ?? deviceDefault() }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// `Transcript.origin` is stored in French, as stable tokens joined by " · ", so every device can
/// display it in its own language: "Apple SpeechTranscriber · de-CH · voix FluidAudio".
public enum TranscriptOrigin {
    public static func apple(locale: String) -> String { "Apple SpeechTranscriber · \(locale)" }

    public static func display(_ origin: String?) -> String {
        guard let origin, !origin.isEmpty else { return String(localized: "Transcription") }
        return origin.components(separatedBy: " · ").map(token).joined(separator: " · ")
    }

    private static func token(_ value: String) -> String {
        switch value {
        case "Transcription": String(localized: "Transcription")
        case "français": Locale.current.localizedString(forLanguageCode: "fr") ?? value
        case "voix FluidAudio": String(localized: "voix FluidAudio", comment: "Origin of a transcript version whose voices were told apart by the FluidAudio engine.")
        case "Correction manuelle": String(localized: "Correction manuelle")
        case "Correction des intervenants": String(localized: "Correction des intervenants")
        case "Fusion d’intervenants": String(localized: "Fusion d’intervenants")
        case "Transcription locale Apple": String(localized: "Transcription locale Apple")
        case "Texte fictif de test": String(localized: "Texte fictif de test")
        default:
            // A transcriber locale such as "de-CH".
            if SpeechLanguage(localeIdentifier: value) != nil, value.count <= 5 {
                Locale.current.localizedString(forIdentifier: value) ?? value
            } else { value }
        }
    }
}
