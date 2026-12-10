import SwiftUI
import UniformTypeIdentifiers

struct TranscriptDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
struct TranscriptView: View {
    let id: UUID
    @Environment(CaptureController.self) private var capture
    @State private var editing: TranscriptSegment?
    @State private var editingVersion: UUID?
    @State private var corrected = ""
    @State private var exporting = false
    @State private var document = TranscriptDocument(text: "")
    @State private var editingSpeaker: Speaker?
    @State private var speakerName = ""
    private var session: Session? { capture.sessions.first { $0.id == id } }
    var body: some View {
        List {
            if let session, let transcript = session.currentTranscript {
                // Built once per rendering, not searched again for every passage shown.
                let speakersByID = Dictionary(session.speakers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                Section {
                    Text(transcript.segments.contains(where: { $0.speakerID != nil })
                         ? "Texte et attribution automatique des voix à relire."
                         : "Texte à relire. Les voix ne sont pas distinguées dans cette version.")
                        .foregroundStyle(.secondary)
                    Button("Exporter cette version (.txt)", systemImage: "square.and.arrow.up") {
                        document = TranscriptDocument(text: TextExport.transcript(session)); exporting = true
                    }.accessibilityIdentifier("transcript.export")
                }
                Section("Version sélectionnée") {
                    if transcript.segments.isEmpty { Text("Aucune parole reconnue.") }
                    ForEach(transcript.segments) { segment in
                        let speaker = segment.speakerID.flatMap { speakersByID[$0] }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(TextExport.timestamp(segment.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                if let speaker {
                                    Text(speaker.displayName).font(.caption.bold()).foregroundStyle(.tint)
                                } else {
                                    Text("Voix non attribuée").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Text(segment.text).textSelection(.enabled)
                            HStack {
                                Button("Corriger le texte", systemImage: "pencil") {
                                    editingVersion = transcript.id; corrected = segment.text; editing = segment
                                }.font(.caption).accessibilityIdentifier("transcript.edit.\(segment.id)")
                                Spacer()
                                Menu(speaker?.displayName ?? String(localized: "Attribuer ce passage"),
                                     systemImage: "person.crop.circle.badge.checkmark") {
                                    Button("Voix non attribuée") {
                                        modify { try $0.assignSpeaker(transcriptID: transcript.id, segmentID: segment.id, speakerID: nil) }
                                    }.disabled(segment.speakerID == nil)
                                    // Keep voices available even after their last passage is reassigned.
                                    ForEach(session.speakers) { person in
                                        Button {
                                            modify { try $0.assignSpeaker(transcriptID: transcript.id, segmentID: segment.id, speakerID: person.id) }
                                        } label: {
                                            if segment.speakerID == person.id {
                                                Label(person.displayName, systemImage: "checkmark")
                                            } else {
                                                Text(person.displayName)
                                            }
                                        }
                                        .disabled(segment.speakerID == person.id)
                                    }
                                    if let person = speaker {
                                        Divider()
                                        Button("Nommer ou renommer \(person.displayName)…", systemImage: "pencil") {
                                            speakerName = person.name ?? ""
                                            editingSpeaker = person
                                        }
                                    }
                                }
                                .font(.caption)
                                .help("Changer l’intervenant de ce passage ou le renommer")
                                .accessibilityLabel("Intervenant de ce passage")
                                .accessibilityValue(speaker?.displayName ?? String(localized: "Voix non attribuée"))
                                .accessibilityIdentifier("transcript.assign.\(segment.id)")
                            }
                        }.padding(.vertical, 4)
                    }
                }
                let people = speakers(in: session, transcript: transcript)
                if !people.isEmpty {
                    Section("Intervenants de cette version") {
                        ForEach(people) { person in
                            HStack {
                                Label(person.displayName, systemImage: "person.wave.2")
                                Spacer()
                                Menu("Modifier", systemImage: "ellipsis.circle") {
                                    Button("Renommer", systemImage: "pencil") {
                                        speakerName = person.name ?? ""
                                        editingSpeaker = person
                                    }
                                    ForEach(people.filter { $0.id != person.id }) { target in
                                        Button("Fusionner avec \(target.displayName)", systemImage: "arrow.triangle.merge") {
                                            modify { try $0.mergeSpeaker(transcriptID: transcript.id, sourceID: person.id, targetID: target.id) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    ForEach(session.transcripts.reversed()) { version in
                        Button {
                            modify { try $0.selectTranscript(version.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(verbatim: TranscriptOrigin.display(version.origin))
                                    Text(version.createdAt, format: .dateTime.day().month().hour().minute().second()).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if version.id == transcript.id { Image(systemName: "checkmark.circle.fill").accessibilityLabel("Sélectionnée") }
                            }
                        }.accessibilityIdentifier("transcript.version.\(version.id)")
                    }
                } header: { Text("Versions conservées") } footer: { Text("Touchez une version pour la relire et l’exporter. Les autres versions restent conservées.") }
            }
        }
        .navigationTitle("Transcription")
        .alert("Renommer l’intervenant", isPresented: Binding(
            get: { editingSpeaker != nil },
            set: { if !$0 { editingSpeaker = nil } }
        )) {
            TextField("Nom", text: $speakerName)
            Button("Annuler", role: .cancel) { editingSpeaker = nil }
            Button("Enregistrer") {
                guard let person = editingSpeaker else { return }
                if modify({ try $0.renameSpeaker(person.id, name: speakerName) }) { editingSpeaker = nil }
            }
        } message: {
            if let label = editingSpeaker?.label {
                Text("Ce nom s’applique à tous les passages de cet intervenant dans la séance, y compris les versions conservées. Laissez le champ vide pour revenir au libellé \(label).")
            } else {
                Text("Ce nom s’applique à tous les passages de cet intervenant dans la séance, y compris les versions conservées. Laissez le champ vide pour revenir au libellé automatique.")
            }
        }
        .sheet(item: $editing) { segment in
            NavigationStack {
                Form {
                    Section("Correction du passage à \(TextExport.timestamp(segment.start))") {
                        TextEditor(text: $corrected).frame(minHeight: 180).accessibilityIdentifier("transcript.editor")
                    }
                    Text("L’original sera conservé dans les versions précédentes.").font(.footnote)
                }
                .navigationTitle("Corriger")
                .sheetFrame()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Annuler") { editing = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Enregistrer") {
                            guard let version = editingVersion else { return }
                            if modify({ try $0.correctSegment(transcriptID: version, segmentID: segment.id, text: corrected) }) { editing = nil }
                        }.disabled(corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .plainText, defaultFilename: String(localized: "Tembra-transcription", comment: "Default file name of the exported transcript, without extension")) { result in
            if case .failure(let error) = result { capture.errorMessage = error.localizedDescription }
        }
    }
    @discardableResult private func modify(_ change: (inout Session) throws -> Void) -> Bool {
        do { try capture.update(id, change); return true }
        catch { capture.errorMessage = error.localizedDescription; return false }
    }
    private func speakers(in session: Session, transcript: Transcript) -> [Speaker] {
        let used = Set(transcript.segments.compactMap(\.speakerID))
        return session.speakers.filter { used.contains($0.id) }
    }
}

struct TranscriptionSection: View {
    let session: Session
    @Environment(CaptureController.self) private var capture
    @Environment(TranscriptionController.self) private var transcription
    var body: some View {
        @Bindable var transcription = transcription
        Section("Transcription locale") {
            if let transcript = session.currentTranscript {
                NavigationLink { TranscriptView(id: session.id) } label: {
                    Label("Relire la transcription · \(transcript.segments.count) passages", systemImage: "text.alignleft")
                }.accessibilityIdentifier("transcript.open")
            }
            if let job = session.latestTranscriptionJob {
                Label(job.stage.isActive && runsElsewhere(job.deviceID) ? String(localized: "Transcription sur un autre appareil") : job.stage.label,
                      systemImage: job.stage == .completed ? "checkmark.circle" : "text.bubble")
                if let message = job.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if job.stage.isActive {
                    ProgressView()
                    if runsElsewhere(job.deviceID) {
                        Text("Transcription en cours sur un autre appareil. Le texte arrivera ici par iCloud.").font(.footnote)
                    } else {
                        Text("Gardez Tembra ouvert. Les passages reconnus sont sauvegardés au fur et à mesure.").font(.footnote)
                        Button("Annuler la transcription", role: .cancel) { transcription.cancel() }
                    }
                }
            }
            if let drafts = session.transcriptionJobs?.filter({ !$0.stage.isActive && $0.stage != .completed && !$0.segments.isEmpty }), !drafts.isEmpty {
                NavigationLink("Textes partiels conservés (\(drafts.count))") {
                    List {
                        Text("Ces traitements incomplets ne constituent pas des versions terminées.")
                        ForEach(drafts.reversed()) { draft in
                            Section {
                                ForEach(draft.segments) { segment in
                                    VStack(alignment: .leading) {
                                        Text(TextExport.timestamp(segment.start)).font(.caption)
                                        Text(segment.text).textSelection(.enabled)
                                    }
                                }
                            } header: {
                                Text(draft.startedAt, format: .dateTime.day().month().hour().minute())
                            } footer: { Text(draft.stage.label) }
                        }
                    }.navigationTitle("Textes partiels")
                }
            }
            if session.latestTranscriptionJob?.stage.isActive != true {
                Picker("Langue de la séance", selection: $transcription.language) {
                    ForEach(SpeechLanguage.allCases) { language in
                        Text(verbatim: language.nativeName).tag(language)
                    }
                }
                .disabled(transcription.activeSessionID != nil)
                .accessibilityIdentifier("transcription.language")
                Text(transcription.availability?.detail ?? String(localized: "Vérification de la disponibilité du modèle de reconnaissance vocale…")).font(.footnote).foregroundStyle(.secondary)
                Button(session.currentTranscript == nil ? Self.transcribeHere : "Créer une nouvelle transcription", systemImage: "waveform") {
                    transcription.start(session.id, capture: capture)
                }.disabled(transcription.activeSessionID != nil || capture.current != nil || !capture.reservedIDs.isEmpty || transcription.availability == nil || transcription.availability?.status == .unavailable)
                    .accessibilityIdentifier("transcription.start")
            }
        }
        .task(id: transcription.language) { await transcription.refreshAvailability() }
    }
    #if os(macOS)
    private static let transcribeHere: LocalizedStringKey = "Transcrire sur ce Mac"
    #else
    private static let transcribeHere: LocalizedStringKey = "Transcrire sur cet iPhone"
    #endif
}
