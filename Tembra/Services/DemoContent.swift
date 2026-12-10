import Foundation

/// Fictional sessions for App Store screenshots. Debug builds only, and only inside the
/// isolated UI-automation storage (TEMBRA_TEST_RUN + TEMBRA_DEMO=1): never the user's library.
/// The sessions follow the app language, so each localized listing shows its own language.
/// No compte rendu: on the iPhone it only comes from the Mac, which the App Store listing does not cover.
enum DemoContent {
    /// Call once the library has been read (`waitUntilLoaded`).
    @MainActor static func seed(capture: CaptureController) {
        #if DEBUG
        guard AppEnvironment.testRunID != nil, ProcessInfo.processInfo.environment["TEMBRA_DEMO"] == "1",
              let store = capture.store, capture.loaded, capture.sessions.isEmpty else { return }
        AppEnvironment.defaults.set(true, forKey: "welcomeRead")
        let text = DemoText.current
        let now = Date()
        func day(_ offset: Int, _ hour: Int, _ minute: Int) -> Date {
            let start = Calendar.current.startOfDay(for: now.addingTimeInterval(Double(offset) * 86_400))
            return start.addingTimeInterval(Double(hour * 3600 + minute * 60))
        }
        let durations: [Double] = [32 * 60, 18 * 60, 25 * 60, 9 * 60]
        let dates = [day(-1, 14, 0), day(-2, 10, 15), day(-4, 8, 45), day(-5, 16, 20)]
        do {
            var sessions = [meeting(text, day(0, 9, 30))]
            for (index, title) in text.otherTitles.enumerated() {
                sessions.append(session(title, dates[index], durations[index]))
            }
            for session in sessions { capture.upsert(try store.save(session)) }
        } catch { capture.errorMessage = error.localizedDescription }
        #endif
    }

    #if DEBUG
    private static func session(_ title: String, _ date: Date, _ duration: Double) -> Session {
        var session = Session(createdAt: date, title: title)
        session.state = .saved; session.duration = duration; session.recordedOn = "iPhone"
        return session
    }

    private static func meeting(_ text: DemoText, _ date: Date) -> Session {
        var session = session(text.meetingTitle, date, 47 * 60 + 12)
        let host = Speaker(id: UUID(), label: text.voiceLabel(1), name: text.host)
        let client = Speaker(id: UUID(), label: text.voiceLabel(2), name: text.client)
        let segments = text.lines.enumerated().map { index, line in
            let start = 4 + Double(index) * 8 + Double(index % 3)
            return TranscriptSegment(start: start, end: start + 7, text: line, speakerID: index.isMultiple(of: 2) ? host.id : client.id)
        }
        var transcript = Transcript(segments: segments, origin: "Transcription locale Apple")
        transcript.language = text.transcriptLocale
        session.speakers = [host, client]
        session.transcripts = [transcript]
        session.selectedTranscriptID = transcript.id
        return session
    }
    #endif
}

#if DEBUG
/// The demo library in one language. Lines alternate between the host (even) and the client (odd).
struct DemoText {
    let transcriptLocale: String
    let voice: String
    let host: String
    let client: String
    let meetingTitle: String
    let otherTitles: [String]
    let lines: [String]
    /// Word found in the meeting transcript only, typed in the search field for the screenshot.
    let searchWord: String

    func voiceLabel(_ number: Int) -> String { "\(voice) \(number)" }

    static var current: DemoText {
        let language = Locale.preferredLanguages.first ?? "fr"
        if language.hasPrefix("pt") { return language.hasPrefix("pt-PT") ? portuguesePortugal : portugueseBrazil }
        switch String(language.prefix(2)) {
        case "en": return english
        case "de": return german
        case "it": return italian
        case "es": return spanish
        default: return french
        }
    }

    static let french = DemoText(
        transcriptLocale: "fr-CH", voice: "Voix", host: "Claire", client: "M. Rochat",
        meetingTitle: "Rendez-vous client — Résidence Les Vergers",
        otherTitles: ["Point chantier hebdomadaire", "Entretien de suivi — Mme Dubois", "Réunion d’équipe du lundi", "Appel fournisseur menuiseries"],
        lines: [
            "Merci d’être venu. On fait le point sur l’avancement du projet et sur vos questions.",
            "Avec plaisir. Notre priorité reste la date de remise des clés, prévue fin mars.",
            "Le planning tient. Les façades seront terminées d’ici le 15 février.",
            "Parfait. Et pour la cuisine, nous aimerions finalement un plan de travail en pierre.",
            "C’est possible. Je vous envoie un devis complémentaire d’ici vendredi.",
            "Très bien. Il faudrait aussi revoir l’emplacement des prises dans le séjour.",
            "Je le note. On valide les plans électriques ensemble à la prochaine visite.",
            "D’accord. Reste la question du parking : deux places sont-elles envisageables ?",
            "Je dois vérifier avec la gérance. Je reviens vers vous la semaine prochaine.",
        ],
        searchWord: "devis")

    static let english = DemoText(
        transcriptLocale: "en-US", voice: "Voice", host: "Emma", client: "Mr. Carter",
        meetingTitle: "Client meeting — Orchard Court",
        otherTitles: ["Weekly site meeting", "Follow-up interview — Ms. Bennett", "Monday team meeting", "Call with the window supplier"],
        lines: [
            "Thanks for coming in. Let’s review the progress of the project and go through your questions.",
            "My pleasure. Our priority is still the handover date, planned for the end of March.",
            "The schedule is on track. The facades will be finished by February 15.",
            "Great. And for the kitchen, we’d actually like a stone countertop.",
            "That’s possible. I’ll send you an updated quote by Friday.",
            "Very good. We should also move a few outlets in the living room.",
            "Noted. We’ll approve the electrical plans together at the next visit.",
            "All right. That leaves the parking: could we have two spaces?",
            "I need to check with the property manager. I’ll get back to you next week.",
        ],
        searchWord: "quote")

    static let german = DemoText(
        transcriptLocale: "de-DE", voice: "Stimme", host: "Laura", client: "Herr Keller",
        meetingTitle: "Kundentermin — Wohnpark Lindenhof",
        otherTitles: ["Wöchentliche Baubesprechung", "Folgegespräch — Frau Brunner", "Teamsitzung am Montag", "Telefonat mit dem Fensterlieferanten"],
        lines: [
            "Danke, dass Sie gekommen sind. Wir besprechen den Stand des Projekts und Ihre Fragen.",
            "Gern. Unsere Priorität bleibt die Schlüsselübergabe, geplant für Ende März.",
            "Der Zeitplan hält. Die Fassaden sind bis zum 15. Februar fertig.",
            "Sehr gut. Und für die Küche hätten wir nun doch gern eine Arbeitsplatte aus Stein.",
            "Das ist möglich. Ich schicke Ihnen bis Freitag ein ergänzendes Angebot.",
            "Gut. Im Wohnzimmer müssten wir auch die Steckdosen anders anordnen.",
            "Notiert. Die Elektropläne bestätigen wir gemeinsam beim nächsten Besuch.",
            "Einverstanden. Bleibt die Frage der Parkplätze: Wären zwei möglich?",
            "Das kläre ich mit der Verwaltung. Ich melde mich nächste Woche bei Ihnen.",
        ],
        searchWord: "Angebot")

    static let italian = DemoText(
        transcriptLocale: "it-IT", voice: "Voce", host: "Giulia", client: "Sig. Bernasconi",
        meetingTitle: "Incontro cliente — Residenza Le Vigne",
        otherTitles: ["Riunione di cantiere settimanale", "Colloquio di follow-up — Sig.ra Ferrari", "Riunione del lunedì", "Chiamata al fornitore di serramenti"],
        lines: [
            "Grazie di essere venuto. Facciamo il punto sull’avanzamento del progetto e sulle sue domande.",
            "Con piacere. La nostra priorità resta la consegna delle chiavi, prevista per fine marzo.",
            "I tempi sono rispettati. Le facciate saranno finite entro il 15 febbraio.",
            "Perfetto. Per la cucina, alla fine vorremmo un piano di lavoro in pietra.",
            "Si può fare. Le mando un preventivo aggiuntivo entro venerdì.",
            "Molto bene. Bisognerebbe anche spostare alcune prese in soggiorno.",
            "Lo annoto. Approviamo insieme gli schemi elettrici alla prossima visita.",
            "D’accordo. Resta la questione del parcheggio: sono possibili due posti?",
            "Devo verificare con l’amministrazione. Le faccio sapere la settimana prossima.",
        ],
        searchWord: "preventivo")

    static let spanish = DemoText(
        transcriptLocale: "es-ES", voice: "Voz", host: "Lucía", client: "Sr. Ortega",
        meetingTitle: "Reunión con cliente — Residencial Los Olivos",
        otherTitles: ["Reunión semanal de obra", "Entrevista de seguimiento — Sra. Navarro", "Reunión de equipo del lunes", "Llamada al proveedor de ventanas"],
        lines: [
            "Gracias por venir. Repasamos el avance del proyecto y sus preguntas.",
            "Encantado. Nuestra prioridad sigue siendo la entrega de llaves, prevista para finales de marzo.",
            "El calendario se cumple. Las fachadas estarán terminadas antes del 15 de febrero.",
            "Perfecto. Y para la cocina, al final nos gustaría una encimera de piedra.",
            "Es posible. Le envío un presupuesto adicional antes del viernes.",
            "Muy bien. También habría que cambiar de sitio algunos enchufes del salón.",
            "Lo anoto. Validamos juntos los planos eléctricos en la próxima visita.",
            "De acuerdo. Queda el tema del aparcamiento: ¿serían posibles dos plazas?",
            "Tengo que consultarlo con la administración. Le digo algo la semana que viene.",
        ],
        searchWord: "presupuesto")

    static let portugueseBrazil = DemoText(
        transcriptLocale: "pt-BR", voice: "Voz", host: "Ana", client: "Sr. Moreira",
        meetingTitle: "Reunião com cliente — Residencial Jardim das Flores",
        otherTitles: ["Reunião semanal de obra", "Entrevista de acompanhamento — Sra. Almeida", "Reunião de equipe de segunda", "Ligação para o fornecedor de esquadrias"],
        lines: [
            "Obrigada por ter vindo. Vamos revisar o andamento do projeto e as suas dúvidas.",
            "Com prazer. Nossa prioridade continua sendo a entrega das chaves, prevista para o fim de março.",
            "O cronograma está mantido. As fachadas ficam prontas até 15 de fevereiro.",
            "Ótimo. E para a cozinha, no fim queremos uma bancada de pedra.",
            "É possível. Envio um orçamento complementar até sexta-feira.",
            "Muito bem. Também seria bom mudar algumas tomadas da sala.",
            "Anotado. Aprovamos juntos os projetos elétricos na próxima visita.",
            "Combinado. Fica a questão do estacionamento: seriam possíveis duas vagas?",
            "Preciso confirmar com a administração. Retorno para o senhor na semana que vem.",
        ],
        searchWord: "orçamento")

    static let portuguesePortugal = DemoText(
        transcriptLocale: "pt-PT", voice: "Voz", host: "Inês", client: "Sr. Moreira",
        meetingTitle: "Reunião com cliente — Condomínio Quinta das Flores",
        otherTitles: ["Reunião semanal de obra", "Entrevista de acompanhamento — Sra. Almeida", "Reunião de equipa de segunda", "Chamada ao fornecedor de caixilharia"],
        lines: [
            "Obrigada por ter vindo. Vamos rever o andamento do projeto e as suas questões.",
            "Com todo o gosto. A nossa prioridade continua a ser a entrega das chaves, prevista para o fim de março.",
            "O calendário mantém-se. As fachadas estarão concluídas até 15 de fevereiro.",
            "Ótimo. E para a cozinha, afinal gostaríamos de uma bancada em pedra.",
            "É possível. Envio-lhe um orçamento complementar até sexta-feira.",
            "Muito bem. Também seria preciso mudar algumas tomadas da sala.",
            "Tomo nota. Validamos juntos os projetos elétricos na próxima visita.",
            "Combinado. Falta a questão do estacionamento: seriam possíveis dois lugares?",
            "Tenho de confirmar com a administração. Dou-lhe uma resposta na próxima semana.",
        ],
        searchWord: "orçamento")
}
#endif
