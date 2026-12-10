import Foundation
public enum TextExport {
    public static func transcript(_ session: Session) -> String {
        let people = Dictionary(session.speakers.map { ($0.id, $0.displayName) }, uniquingKeysWith: { _, latest in latest })
        let lines: [String] = session.currentTranscript?.segments.map { segment in
            let name = segment.speakerID.flatMap { people[$0] } ?? String(localized: "Voix non attribuée")
            return "[\(timestamp(segment.start))] \(name)\n\(segment.text)"
        } ?? []
        let hasSpeakers = session.currentTranscript?.segments.contains(where: { $0.speakerID != nil }) == true
        let voiceNotice = hasSpeakers ? String(localized: "Attribution automatique des voix à vérifier.") : String(localized: "Les voix ne sont pas distinguées dans cette version.")
        let version = session.currentTranscript?.id.uuidString ?? String(localized: "inconnue", comment: "Unknown transcript version in a text export")
        let metadata = [session.title, session.createdAt.formatted(date: .long, time: .shortened), String(localized: "Transcription sélectionnée · version \(version)"), voiceNotice]
        return (metadata + (lines.isEmpty ? [String(localized: "Aucune parole reconnue.")] : lines)).joined(separator: "\n\n")
    }
    public static func analysis(_ session: Session) -> String? {
        guard let analysis = session.currentAnalysis else { return nil }
        let people = Dictionary(session.speakers.map { ($0.id, $0.displayName) }, uniquingKeysWith: { _, latest in latest })
        let segments = Dictionary((session.transcripts.first { $0.id == analysis.transcriptID }?.segments ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var lines = [session.title, session.createdAt.formatted(date: .long, time: .shortened), String(localized: "Compte rendu · \(analysis.createdAt.formatted(date: .long, time: .shortened))"), String(localized: "Source : transcription \(analysis.transcriptID.uuidString)")]
        if session.analysisNeedsReview { lines.append(String(localized: "À actualiser : la transcription sélectionnée a changé depuis ce compte rendu.")) }
        lines += [String(localized: "Aperçu", comment: "Exported report section heading"), analysis.overview]
        for (heading, findings) in [
            (String(localized: "Sujets", comment: "Exported report section heading"), analysis.topics),
            (String(localized: "Décisions", comment: "Exported report section heading"), analysis.decisions),
            (String(localized: "Questions ouvertes", comment: "Exported report section heading"), analysis.questions),
            (String(localized: "Actions", comment: "Exported report section heading: action items"), analysis.actions),
        ] {
            lines.append(heading)
            if findings.isEmpty { lines.append(String(localized: "Aucun élément relevé.")); continue }
            for item in findings {
                var detail = "• \(item.text)"
                if let name = item.ownerID.flatMap({ people[$0] }) { detail += "\n  " + String(localized: "Responsable : \(name)") }
                if let due = item.dueText, !due.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { detail += "\n  " + String(localized: "Échéance : \(due)") }
                let times = item.sourceIDs.compactMap { segments[$0].map { timestamp($0.start) } }
                if !times.isEmpty { detail += "\n  " + String(localized: "Sources : \(times.joined(separator: ", "))") }
                lines.append(detail)
            }
        }
        return lines.joined(separator: "\n\n")
    }
    public static func timestamp(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.isFinite ? seconds : 0))
        return String(format: "%02d:%02d:%02d", value / 3600, (value % 3600) / 60, value % 60)
    }
}
