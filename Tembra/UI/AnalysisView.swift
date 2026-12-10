import SwiftUI
import UniformTypeIdentifiers

struct AnalysisView: View {
    let id: UUID
    @Environment(CaptureController.self) private var capture
    @State private var exporting = false
    @State private var document = TranscriptDocument(text: "")
    @State private var editing: EditTarget?
    @State private var revisedText = ""
    @State private var revisedDue = ""
    @State private var revisedOwnerID: UUID?

    private var session: Session? { capture.sessions.first { $0.id == id } }

    var body: some View {
        List {
            if let session, let analysis = session.currentAnalysis {
                // The cited passages, indexed once for the four lists below.
                let segments = Dictionary(
                    (session.transcripts.first { $0.id == analysis.transcriptID }?.segments ?? []).map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first })
                if session.analysisNeedsReview {
                    Section {
                        Label("La transcription sélectionnée a changé. Vérifiez ce compte rendu avant de le partager.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                Section("Aperçu") {
                    Text(analysis.overview).textSelection(.enabled)
                    Button("Corriger l’aperçu", systemImage: "pencil") {
                        revisedText = analysis.overview
                        editing = EditTarget(analysisID: analysis.id, findingID: nil)
                    }.font(.footnote)
                }
                findings("Sujets", analysis.topics, session: session, analysis: analysis, segments: segments)
                findings("Décisions", analysis.decisions, session: session, analysis: analysis, segments: segments)
                findings("Questions ouvertes", analysis.questions, session: session, analysis: analysis, segments: segments)
                findings("Actions", analysis.actions, session: session, analysis: analysis, segments: segments)
                Section {
                    Text("Créé le \(analysis.createdAt.formatted(date: .long, time: .shortened)) · \(analysis.provider)")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Exporter le compte rendu (.txt)", systemImage: "square.and.arrow.up") {
                        guard let text = TextExport.analysis(session) else { return }
                        document = TranscriptDocument(text: text)
                        exporting = true
                    }
                }
            }
        }
        .navigationTitle("Compte rendu")
        .fileExporter(isPresented: $exporting, document: document, contentType: .plainText, defaultFilename: String(localized: "Tembra-compte-rendu", comment: "Default file name of the exported report, without extension")) { result in
            if case .failure(let error) = result { capture.errorMessage = error.localizedDescription }
        }
        .sheet(item: $editing) { target in
            NavigationStack {
                Form {
                    Section(target.findingID == nil ? "Aperçu corrigé" : "Élément corrigé") {
                        TextEditor(text: $revisedText).frame(minHeight: 150)
                    }
                    if target.findingID != nil, let session {
                        Section("Attribution") {
                            Picker("Responsable", selection: $revisedOwnerID) {
                                Text("Non établi").tag(nil as UUID?)
                                ForEach(session.speakers) { person in
                                    Text(person.displayName).tag(person.id as UUID?)
                                }
                            }
                            TextField("Échéance, si elle est établie", text: $revisedDue)
                        }
                    }
                    Text("Les références aux passages source restent attachées à cet élément.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .navigationTitle("Corriger")
                .sheetFrame()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Annuler") { editing = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Enregistrer") { save(target) }
                            .disabled(revisedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func findings(_ title: LocalizedStringKey, _ items: [Finding], session: Session, analysis: Analysis, segments: [UUID: TranscriptSegment]) -> some View {
        Section(title) {
            if items.isEmpty { Text("Aucun élément relevé.").foregroundStyle(.secondary) }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.text).textSelection(.enabled)
                    if let name = item.ownerID.flatMap({ id in session.speakers.first { $0.id == id }?.displayName }) {
                        Label(name, systemImage: "person").font(.footnote).foregroundStyle(.secondary)
                    }
                    if let due = item.dueText, !due.isEmpty {
                        Label(due, systemImage: "calendar").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(item.sourceIDs, id: \.self) { sourceID in
                        if let segment = segments[sourceID] {
                            Text(verbatim: "[\(TextExport.timestamp(segment.start))] \(segment.text)")
                                .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    Button("Corriger", systemImage: "pencil") {
                        revisedText = item.text
                        revisedDue = item.dueText ?? ""
                        revisedOwnerID = item.ownerID
                        editing = EditTarget(analysisID: analysis.id, findingID: item.id)
                    }.font(.footnote)
                }.padding(.vertical, 3)
            }
        }
    }

    private func save(_ target: EditTarget) {
        let clean = revisedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let owner = revisedOwnerID
        let due = revisedDue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try capture.update(id) { latest in
                guard let index = latest.analyses.indices.last,
                      latest.analyses[index].id == target.analysisID else { throw StoreError.invalidData }
                if let findingID = target.findingID {
                    guard owner.map({ value in latest.speakers.contains { $0.id == value } }) ?? true else { throw StoreError.invalidData }
                    var found = false
                    func revise(_ findings: inout [Finding]) {
                        guard let position = findings.firstIndex(where: { $0.id == findingID }) else { return }
                        findings[position].text = clean
                        findings[position].ownerID = owner
                        findings[position].dueText = due.isEmpty ? nil : due
                        found = true
                    }
                    revise(&latest.analyses[index].topics)
                    revise(&latest.analyses[index].decisions)
                    revise(&latest.analyses[index].questions)
                    revise(&latest.analyses[index].actions)
                    guard found else { throw StoreError.invalidData }
                } else {
                    latest.analyses[index].overview = clean
                }
                latest.markEdited("analysis.\(target.analysisID.uuidString)")
            }
            editing = nil
        } catch { capture.errorMessage = error.localizedDescription }
    }
}

private struct EditTarget: Identifiable {
    let analysisID: UUID
    let findingID: UUID?
    var id: String { analysisID.uuidString + (findingID?.uuidString ?? "overview") }
}
