// "Add gist to a meeting" (with consent) and the Settings window.
import AppKit
import SwiftUI

@MainActor
final class JoinModel: ObservableObject {
    @Published var link = "" { didSet { if link != oldValue { consent = false; message = "" } } }
    @Published private(set) var chosenLanguage: String?   // a choice made by the user is kept until the app quits
    @Published private(set) var pickedModel: Engine?      // this sheet only: nothing changes until Add
    @Published var consent = false
    @Published private(set) var sending = false
    @Published private(set) var committed = false         // the bot request is on its way
    @Published var message = ""
    @Published var failed = false
    private var cancelled = false
    unowned let app: AppController

    init(app: AppController) { self.app = app }

    var model: Engine { sheetModel(picked: pickedModel, snapshot: app.snapshot, preferred: app.config.preferredEngine) }
    var language: String { chosenLanguage ?? defaultJoinLanguage(engine: model) }
    func chooseLanguage(_ value: String) { chosenLanguage = value }
    func chooseModel(_ value: Engine) { pickedModel = value; message = ""; failed = false }

    var linkProblem: String? {
        if link.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        if case .failure(let error) = checkMeetingLink(link) { return error.message }
        return nil
    }
    /// Said only when the chosen language cannot work with the chosen model.
    var languageProblem: String? {
        guard language == "de" else { return nil }
        switch model {
        case .vaani: return "Vaani is not meant for German."
        case .apex: return "Apex is not meant for German."
        default: return nil
        }
    }
    var canSend: Bool {
        guard consent, !sending, app.busy == nil, case .success = checkMeetingLink(link) else { return false }
        return true
    }

    /// Called as the sheet opens.
    func reset() {
        if sending { return }
        consent = false; message = ""; failed = false; pickedModel = nil
    }

    /// Closes the sheet. While Add is still getting ready, it also stops the bot from being sent.
    func cancel() {
        app.addingMeeting = false
        if sending && !committed {
            cancelled = true
            message = "Cancelling…"
        }
    }

    func send() {
        guard canSend, case .success(let url) = checkMeetingLink(link) else { return }
        let model = self.model, language = self.language, chosen = chosenLanguage != nil
        sending = true; committed = false; cancelled = false; failed = false
        message = "Getting ready…"
        var added: Meeting?
        let steps = JoinSteps(
            snapshot: { await self.app.freshSnapshot() },
            control: { try await self.app.control($0) },
            send: { added = try await self.app.client.sendBot(link: url, language: $0) },
            status: { self.message = $0 },
            cancelled: { self.cancelled },
            committed: { self.committed = true })
        Task {
            do {
                if try await runJoin(model: model, language: language, languageChosen: chosen, steps: steps) {
                    link = ""
                    pickedModel = nil
                    message = ""
                    // The sheet has done its job: close it and open the meeting that just started, so the
                    // new note is what the user is looking at instead of the add form.
                    self.app.finishJoin(added)
                } else {
                    consent = false; pickedModel = nil; message = ""
                }
            } catch {
                failed = true
                message = error.localizedDescription   // the tick and the model stay, so Add tries again
            }
            sending = false
            await app.refresh()
        }
    }
}

struct AddSheet: View {
    @ObservedObject var app: AppController
    @ObservedObject var model: JoinModel
    @FocusState private var linkFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Add gist").font(.heading(TypeSize.section)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Space.xs) {
                TextField("", text: $model.link, prompt: Text("Meeting link").foregroundColor(.faint))
                    .textFieldStyle(.plain).font(.gist(TypeSize.small)).focused($linkFocused)
                    .accessibilityLabel("Meeting link").disabled(model.sending)
                    .padding(.horizontal, Space.m).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: Radius.field).fill(Color.side))
                    .overlay(RoundedRectangle(cornerRadius: Radius.field).stroke(linkFocused ? Color.accent : Color.line, lineWidth: 1))
                if let problem = model.linkProblem { Text(problem).font(.gist(TypeSize.detail, .semibold)) }
            }
            VStack(alignment: .leading, spacing: Space.m) {
                // each on its own row, so that the model's full name always shows
                Dropdown(label: "Language", options: [("auto", "Detect"), ("en", "English"), ("de", "German"), ("hi", "Hindi")],
                         selection: Binding(get: { model.language }, set: { model.chooseLanguage($0) }))
                    .disabled(model.sending)
                Dropdown(label: "Model", options: Engine.allCases.map { ($0, $0.label) },
                         selection: Binding(get: { model.model }, set: { model.chooseModel($0) }))
                    .disabled(model.sending || modelLock(app.snapshot) != nil)
                if let reason = modelLock(app.snapshot) { Text(reason).font(.gist(TypeSize.detail)).foregroundStyle(Color.muted) }
                if let hint = model.model.languageHint { Text(hint).font(.gist(TypeSize.detail)).foregroundStyle(Color.faint) }
                if let problem = model.languageProblem { Text(problem).font(.gist(TypeSize.detail, .semibold)) }
            }
            VStack(alignment: .leading, spacing: Space.s) {
                Toggle(isOn: $model.consent) {
                    Text("Everyone agreed to transcription").font(.gist(TypeSize.small))
                }
                .toggleStyle(TickBox()).disabled(model.sending)
                Text("gist joins visibly. No recording; audio stays on this Mac.\nNotes use the cloud.")
                    .font(.gist(TypeSize.detail)).foregroundStyle(Color.faint).fixedSize(horizontal: false, vertical: true)
            }
            if !model.message.isEmpty {
                Text(model.message).font(.gist(TypeSize.small, model.failed ? .semibold : .regular))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Space.s) {
                Spacer()
                Button("Cancel") { model.cancel() }.buttonStyle(FilledButton()).keyboardShortcut(.cancelAction)
                    .disabled(model.sending && model.committed)
                Button(model.sending ? "Adding…" : "Add") { model.send() }
                    .buttonStyle(FilledButton(main: true)).disabled(!model.canSend).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.xl)
        .frame(width: 440)
        .background(Color.bg)
        .foregroundStyle(Color.ink)
        .tint(Color.ink)
        .overlay { RoundedRectangle(cornerRadius: Radius.large).strokeBorder(Color.line, lineWidth: 1) }
        .onAppear { linkFocused = true }
    }
}

enum SettingsTab: String, CaseIterable { case general = "General", dictionary = "Dictionary" }

struct SettingsView: View {
    @ObservedObject var app: AppController
    @ObservedObject var store: GistStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WordTabs(options: SettingsTab.allCases.map { ($0, $0.rawValue) }, selection: $app.settingsTab)
                .padding(.horizontal, Space.xl).padding(.top, 52)
            Rule().padding(.horizontal, Space.xl)
            ScrollView {
                Group {
                    if app.settingsTab == .general { GeneralSettings(app: app) } else { DictionarySettings(app: app, store: store) }
                }
                .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 600, height: 600)
        .background(Color.bg)
        .foregroundStyle(Color.ink)
        .tint(Color.ink)
        .ignoresSafeArea()
    }
}

private struct Heading: View {
    let title: String
    var body: some View {
        Text(title).font(.heading(TypeSize.section)).accessibilityAddTraits(.isHeader)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var app: AppController

    var body: some View {
        let locked = app.busy != nil || !app.snapshot.bots.isEmpty || !app.snapshot.botsKnown || app.snapshot.state == .checking
        VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.m) {
                Heading(title: "Speech engine")
                ForEach(Engine.allCases, id: \.self) { engine in
                    let selected = app.snapshot.preferred == engine.rawValue
                    Button { app.chooseEngine(engine) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            Circle().fill(selected ? Color.accent : Color.clear).overlay(Circle().stroke(selected ? Color.accent : Color.faint, lineWidth: 1))
                                .frame(width: 11, height: 11)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(engine.label).font(.gist(TypeSize.body, selected ? .medium : .regular))
                                Text(engine.note).font(.gist(TypeSize.detail)).foregroundStyle(Color.faint)
                                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(locked && !selected)
                    .accessibilityLabel(engine.label).accessibilityAddTraits(selected ? .isSelected : [])
                }
                if !app.snapshot.bots.isEmpty {
                    Text("Remove gist from the meeting before switching.").font(.gist(TypeSize.detail, .semibold))
                }
                if case .running(let running) = app.snapshot.state, running.rawValue != app.snapshot.preferred {
                    Text("Your choice could not start; \(running.title) is running instead.").font(.gist(TypeSize.detail, .semibold))
                }
            }
            VStack(alignment: .leading, spacing: Space.m) {
                Heading(title: "Transcription")
                Text(app.statusLine).font(.gist(TypeSize.body)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s) {
                    if app.snapshot.isUp || app.snapshot.state == .notReady {
                        Button("Stop") { app.stopTranscription(quitDocker: false) }.buttonStyle(FilledButton())
                    } else {
                        Button("Start") { app.startTranscription() }.buttonStyle(FilledButton(main: true))
                    }
                    if app.snapshot.state != .dockerOff {
                        Button("Stop and quit Docker") { app.stopTranscription(quitDocker: true) }.buttonStyle(FilledButton())
                    }
                }
                .disabled(app.busy != nil || app.snapshot.state == .checking)
                Text("Runs on this Mac. Recording is off.").font(.gist(TypeSize.detail)).foregroundStyle(Color.faint)
            }
            VStack(alignment: .leading, spacing: Space.m) {
                Heading(title: "Notes")
                Text("When a meeting ends, the notes agent “\(app.config.notesAgent.name)” writes its title and notes. The transcript text goes to that agent’s cloud model; audio stays on this Mac. gist and OpenBot need to be running.")
                    .font(.gist(TypeSize.small)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DictionarySettings: View {
    @ObservedObject var app: AppController
    @ObservedObject var store: GistStore
    @State private var entries: [DictionaryEntry] = []
    @State private var heard: [String: String] = [:]
    @State private var writing: String?
    @State private var imported = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Names and words gist should recognise. “Heard as” takes the wrong spellings you have seen, separated by commas; each is replaced by your word.")
                .font(.gist(TypeSize.small)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.m) {
                Text("Write as").frame(width: 192, alignment: .leading)
                Text("Heard as")
            }
            .font(.gist(TypeSize.detail, .semibold)).foregroundStyle(Color.muted)
            .padding(.top, Space.s)
            Rule()
            if entries.isEmpty { Text("No words yet.").font(.gist(TypeSize.small)).foregroundStyle(Color.faint) }
            LazyVStack(alignment: .leading, spacing: Space.s) {
                ForEach(entries) { entry in
                    VStack(spacing: Space.s) {
                        HStack(alignment: .center, spacing: Space.m) {
                            PageText(text: word(entry.id), placeholder: "Name or term", focus: writing == entry.id, label: "Write as",
                                     onReturn: { add() }, onFocus: { writing = entry.id })
                                .frame(width: 192)
                            PageText(text: heardText(entry.id), placeholder: "—", size: TypeSize.small, soft: true, label: "Heard as", onReturn: { add() })
                            Button("Remove") { remove(entry.id) }.buttonStyle(WordButton(size: TypeSize.detail))
                                .accessibilityLabel("Remove \(entry.word)")
                        }
                        Rule()
                    }
                }
            }
            HStack(spacing: Space.s) {
                Button("Add word") { add() }.buttonStyle(FilledButton(main: true))
                if FileManager.default.fileExists(atPath: app.wordListToImport.path) {
                    Button("Import words from EnviousWispr") { importWords() }.buttonStyle(FilledButton())
                }
                Spacer()
            }
            if !imported.isEmpty { Text(imported).font(.gist(TypeSize.detail, .semibold)) }
            Text("Applies to new speech with Vaani and Whisper turbo, not with Whisper small and not to earlier transcripts. The words only nudge recognition: rare names can still come out wrong, and a long list uses only the first part as a hint. Corrections always apply. Your spellings are also given to the notes agent.")
                .font(.gist(TypeSize.detail)).foregroundStyle(Color.faint).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            store.loadWords()
            entries = store.words
            heard = Dictionary(entries.map { ($0.id, $0.heard.joined(separator: ", ")) }, uniquingKeysWith: { a, _ in a })
        }
    }

    private func save() {
        store.saveWords(entries.map { entry in
            var copy = entry
            copy.heard = WordList.heardList(heard[entry.id] ?? "")
            return copy
        })
    }
    private func word(_ id: String) -> Binding<String> {
        Binding(get: { entries.first { $0.id == id }?.word ?? "" }, set: { value in
            if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].word = value; save() }
        })
    }
    private func heardText(_ id: String) -> Binding<String> {
        Binding(get: { heard[id] ?? "" }, set: { heard[id] = $0; save() })
    }
    private func add() {
        if let empty = entries.first(where: { $0.word.isEmpty }) { writing = empty.id; return }
        let entry = DictionaryEntry(word: "")
        entries.append(entry)
        writing = entry.id
    }
    private func remove(_ id: String) { entries.removeAll { $0.id == id }; heard[id] = nil; save() }
    private func importWords() {
        do {
            let new = try WordList.importable(from: app.wordListToImport, existing: entries)
            entries += new
            save()
            imported = new.isEmpty ? "No new words to import." : "Added \(new.count) word\(new.count == 1 ? "" : "s")."
        } catch { imported = error.localizedDescription }
    }
}
