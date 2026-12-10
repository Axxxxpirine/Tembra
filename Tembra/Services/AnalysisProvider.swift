import Foundation
protocol AnalysisProvider: Sendable {
    func analyze(transcript: Transcript, speakers: [Speaker], sessionDate: Date) async throws -> Analysis
}
struct ChatGPTProvider: AnalysisProvider {
    static var limitation: String { String(localized: "Sur iPhone, Tembra ne peut pas encore se connecter à ChatGPT avec votre abonnement. Lancez l’analyse depuis Tembra sur Mac : le compte rendu apparaîtra ici après synchronisation iCloud. Rien n’est transmis depuis cet iPhone.") }
    func analyze(transcript: Transcript, speakers: [Speaker], sessionDate: Date) async throws -> Analysis {
        throw Unavailable()
    }
    struct Unavailable: LocalizedError {
        var errorDescription: String? { ChatGPTProvider.limitation }
    }
}
