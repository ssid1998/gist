// The main window: the list of meetings in the margin, one meeting's page beside it.
import AppKit
import QuartzCore
import SwiftUI

struct MainView: View {
    @ObservedObject var app: AppController
    @ObservedObject var store: GistStore

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(app: app, store: store).frame(width: 260)
            Rectangle().fill(Color.line).frame(width: 1)
            VStack(spacing: 0) {
                // the bar level with the window buttons names the open meeting
                Text(store.entry?.shortTitle(speakers: store.speakers) ?? "")
                    .font(.gist(TypeSize.small)).foregroundStyle(Color.muted).lineLimit(1)
                    .frame(maxWidth: 640, alignment: .leading).padding(.horizontal, Space.xxl)
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .accessibilityHidden(true)
                Rule()
                if let entry = store.entry {
                    MeetingPage(app: app, store: store, entry: entry).id(entry.id)
                } else {
                    EmptyPage(app: app, store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.bg)
        .ignoresSafeArea()
        .frame(minWidth: 860, minHeight: 560)
        .foregroundStyle(Color.ink)
        .tint(Color.ink)
        .sheet(isPresented: $app.addingMeeting) { AddSheet(app: app, model: app.join) }
    }
}

// The meeting outline is drawn by Core Animation, not by a per-frame SwiftUI redraw: the beam
// travels the rounded path on the render server, so a busy main thread cannot make it stutter.
private struct MeetingOutline: NSViewRepresentable {
    let moving: Bool
    func makeNSView(context: Context) -> BeamOutlineView { BeamOutlineView() }
    func updateNSView(_ view: BeamOutlineView, context: Context) { view.moving = moving }
}

final class BeamOutlineView: NSView {
    private let base = CAShapeLayer()
    private let glow = CAShapeLayer()
    private let fade = CAShapeLayer()
    private let tail = CAShapeLayer()
    private let head = CAShapeLayer()
    private var perimeter: CGFloat = 1
    private var built = false

    var moving = false {
        didSet { if built, oldValue != moving { applyState() } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        build()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        build()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        if !built { build() }
        updateGeometry()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !built { build() }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func build() {
        guard let host = layer else { return }
        for shape in [base, glow, fade, tail, head] {
            shape.fillColor = NSColor.clear.cgColor
            shape.lineJoin = .round
            shape.lineCap = .round
            host.addSublayer(shape)
        }
        base.lineWidth = 1
        glow.lineWidth = 7
        fade.lineWidth = 3
        tail.lineWidth = 2.5
        head.lineWidth = 2
        built = true
        applyColors()
        applyState()
    }

    private func applyColors() {
        let accent = Ink.accent
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.strokeColor = moving ? accent.withAlphaComponent(0.16).cgColor : accent.cgColor
        glow.strokeColor = accent.withAlphaComponent(0.18).cgColor
        fade.strokeColor = accent.withAlphaComponent(0.24).cgColor
        tail.strokeColor = accent.withAlphaComponent(0.50).cgColor
        head.strokeColor = accent.cgColor
        CATransaction.commit()
    }

    private func updateGeometry() {
        guard built else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let radius = max(0, min(Radius.field - 1, min(rect.width, rect.height) / 2))
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let p = max(1, 2 * (rect.width + rect.height) - (8 - 2 * .pi) * radius)
        perimeter = p
        for shape in [base, glow, fade, tail, head] { shape.path = path; shape.frame = bounds }
        let length = CGFloat(beamLength(perimeter: Double(p)))
        let pattern = beamDashPattern(perimeter: Double(p), length: Double(length)).map { NSNumber(value: Double($0)) }
        head.lineDashPattern = pattern
        glow.lineDashPattern = pattern
        let tailLength = min(Double(p), Double(length) * 1.6)
        tail.lineDashPattern = beamDashPattern(perimeter: Double(p), length: tailLength).map { NSNumber(value: $0) }
        let fadeLength = min(Double(p), Double(length) * 2.6)
        fade.lineDashPattern = beamDashPattern(perimeter: Double(p), length: fadeLength).map { NSNumber(value: $0) }
        CATransaction.commit()
        applyState()
    }

    private func applyState() {
        guard built else { return }
        applyColors()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [glow, fade, tail, head] {
            shape.removeAnimation(forKey: "beam")
            shape.isHidden = !moving
            shape.lineDashPhase = 0
        }
        base.removeAnimation(forKey: "beam")
        base.isHidden = false
        CATransaction.commit()
        guard moving else { return }

        let p = perimeter
        let length = CGFloat(beamLength(perimeter: Double(p)))
        // Each tail ends where the head starts, so it trails the bright head. Longer layers are fainter.
        let tailLength = min(p, length * 1.6)
        let fadeLength = min(p, length * 2.6)
        addBeam(to: head, from: 0, to: p)
        addBeam(to: glow, from: 0, to: p)
        addBeam(to: tail, from: -tailLength, to: p - tailLength)
        addBeam(to: fade, from: -fadeLength, to: p - fadeLength)
    }

    private func addBeam(to shape: CAShapeLayer, from: CGFloat, to: CGFloat) {
        let animation = CABasicAnimation(keyPath: "lineDashPhase")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = beamCycleSeconds
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.isRemovedOnCompletion = false
        shape.add(animation, forKey: "beam")
    }
}

// MARK: sidebar

private struct Sidebar: View {
    @ObservedObject var app: AppController
    @ObservedObject var store: GistStore
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 40)   // the window buttons sit here
            Rule()
            HStack(spacing: Space.xs) {
                TextField("", text: $store.query, prompt: Text("Search").foregroundColor(.faint))
                    .textFieldStyle(.plain).font(.gist(TypeSize.small)).focused($searching)
                    .accessibilityLabel("Search meetings")
                    .onExitCommand { store.query = ""; searching = false }
                if !store.query.isEmpty {
                    Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.faint) }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, Space.s).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.field).fill(Color.bg))
            .overlay(RoundedRectangle(cornerRadius: Radius.field).stroke(searching ? Color.accent : Color.line, lineWidth: 1))
            .padding(.horizontal, Space.m).padding(.vertical, Space.m)
            .onChange(of: app.searchRequest) { _, _ in searching = true }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.xs) {
                        if store.query.isEmpty {
                            ForEach(store.rows) { entry in row(entry).id(entry.id) }
                        } else if store.hits.isEmpty {
                            Text("Nothing found.").font(.gist(TypeSize.small)).foregroundStyle(Color.faint).padding(.horizontal, Space.s)
                        } else {
                            ForEach(found, id: \.first!.id) { hits in result(hits) }
                        }
                    }
                    .padding(.horizontal, Space.s)
                }
                .scrollIndicators(.never)
                .onChange(of: store.selection) { _, value in if let value { proxy.scrollTo(value) } }
            }
            Spacer(minLength: 0)
            footer
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.side)
    }

    private func row(_ entry: MeetingEntry) -> some View {
        let selected = entry.id == store.selection
        let under = entry.platformAndDay()
        let title = entry.shortTitle(speakers: entry.saved == nil ? [] : nil)
        return Button { searching = false; store.select(entry.id) } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.gist(TypeSize.small, selected ? .medium : .regular))
                    .foregroundStyle(selected ? Color.ink : Color.muted).lineLimit(3).multilineTextAlignment(.leading)
                Text(under)
                    .font(.gist(TypeSize.detail, entry.isActive ? .semibold : .regular))
                    .foregroundStyle(entry.isActive ? Color.ink : selected ? Color.muted : Color.faint)   // faint is too weak on the selected fill
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s).padding(.vertical, 6)
            .modifier(RowBackground(selected: selected))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("\(title), \(under)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Delete Meeting…") { app.deleteMeeting(entry.id) }.disabled(entry.isActive)
        }
    }

    /// What was found, one group per meeting, in the order of the first find.
    private var found: [[SearchHit]] {
        var order: [Int64] = []
        var groups: [Int64: [SearchHit]] = [:]
        for hit in store.hits {
            if groups[hit.meetingID] == nil { order.append(hit.meetingID) }
            groups[hit.meetingID, default: []].append(hit)
        }
        return order.compactMap { groups[$0] }
    }

    private func result(_ hits: [SearchHit]) -> some View {
        let entry = store.rows.first { $0.saved?.id == hits[0].meetingID }
        let titleHit = hits.first { $0.ref == "title" }
        return VStack(alignment: .leading, spacing: 0) {
            Button { store.open(titleHit ?? hits[0]) } label: {
                VStack(alignment: .leading, spacing: Space.xs) {
                    // a find in the title is marked in the title itself
                    Text(titleHit.map { marked($0.text) } ?? AttributedString(entry?.shortTitle() ?? "Meeting"))
                        .font(.gist(TypeSize.small, .medium)).lineLimit(3).multilineTextAlignment(.leading)
                    if let entry { Text(entry.platformAndDay()).font(.gist(TypeSize.detail)).foregroundStyle(Color.faint) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.s).padding(.vertical, 6)
                .modifier(RowBackground())
            }
            .buttonStyle(.plain)
            ForEach(hits.filter { $0.ref != "title" }) { hit in
                let place = hit.isNote ? "Notes" : [hit.lineNumber.map { "Line \($0)" }, hit.speaker].compactMap { $0 }.joined(separator: " · ")
                Button { store.open(hit) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(marked(hit.text)).font(.gist(TypeSize.detail)).foregroundStyle(Color.muted).lineLimit(3).multilineTextAlignment(.leading)
                        Text(place).font(.gist(TypeSize.detail)).foregroundStyle(Color.faint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
                    .modifier(RowBackground())
                }
                .buttonStyle(.plain)
                .padding(.leading, Space.s)
            }
        }
        .padding(.bottom, Space.s)
    }

    /// The words searched for, tinted; long text starts near the first of them.
    private func marked(_ text: String) -> AttributedString {
        let words = store.query.split(separator: " ").map(String.init)
        var shown = text
        if let first = words.compactMap({ text.range(of: $0, options: .caseInsensitive) }).map(\.lowerBound).min(),
           text.distance(from: text.startIndex, to: first) > 60 {
            let start = text.index(first, offsetBy: -40)
            shown = "…" + String(text[(text[..<start].lastIndex(of: " ").map { text.index(after: $0) } ?? start)...])
        }
        var result = AttributedString(shown)
        for word in words {
            var from = result.startIndex
            while let found = result[from...].range(of: word, options: .caseInsensitive) {
                result[found].backgroundColor = Ink.wash
                from = found.upperBound
            }
        }
        return result
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ForEach(app.snapshot.bots) { bot in
                Button(app.snapshot.bots.count == 1 ? "Remove gist…" : "Remove gist from \(bot.platformName)…") {
                    app.confirmRemove(bot)
                }
                .buttonStyle(WordButton(size: TypeSize.detail)).disabled(app.busy != nil)
                .padding(.horizontal, Space.xs)
            }
            Button { app.showAdd() } label: {
                HStack(spacing: Space.s) {
                    if !isInMeeting(app.snapshot.bots) { Image(systemName: "plus") }
                    Text(sidebarMeetingButtonLabel(app.snapshot.bots))
                }
                    .font(.gist(TypeSize.small)).foregroundStyle(app.busy == nil ? Color.muted : Color.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: Radius.field).fill(Color.bg))
                    .overlay { MeetingOutline(moving: animateMeetingOutline(app.snapshot.bots, reduceMotion: reduceMotion)).accessibilityHidden(true).allowsHitTesting(false) }
                    .contentShape(RoundedRectangle(cornerRadius: Radius.field))
            }
            .buttonStyle(.plain).disabled(app.busy != nil)
            .padding(.horizontal, Space.xs)
            // only said when it needs saying
            if app.busy != nil || !app.snapshot.isUp {
                HStack(alignment: .firstTextBaseline) {
                    Text(app.statusLine).font(.gist(TypeSize.detail)).foregroundStyle(Color.faint).lineLimit(2)
                    Spacer(minLength: Space.xs)
                    if app.canStart {
                        Button("Start") { app.startTranscription() }.buttonStyle(WordButton(size: TypeSize.detail))
                    }
                }
                .padding(.horizontal, Space.s)
            }
        }
        .padding(.horizontal, Space.s).padding(.top, Space.s).padding(.bottom, Space.m)
    }
}

private struct EmptyPage: View {
    @ObservedObject var app: AppController
    @ObservedObject var store: GistStore
    var body: some View {
        // sits where a meeting page would, not in the middle like a placeholder
        VStack(alignment: .leading, spacing: Space.s) {
            Text("No meetings yet").font(.heading(TypeSize.title))
            Text(store.problem.isEmpty ? "Add gist to a meeting. Its transcript and notes appear here on their own." : store.problem)
                .font(.gist(TypeSize.body)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, Space.xxl).padding(.top, Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: page

private struct MeetingPage: View {
    @ObservedObject var app: AppController
    @ObservedObject var store: GistStore
    let entry: MeetingEntry
    @State private var newTitle = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    WordTabs(options: PageTab.allCases.map { ($0, $0.rawValue) }, selection: $store.tab)
                        .padding(.top, Space.l)
                    Rule()
                    if !store.problem.isEmpty {
                        Text(store.problem).font(.gist(TypeSize.detail)).padding(.top, Space.m).textSelection(.enabled)
                    }
                    Group {
                        if store.tab == .notes { NotesPage(app: app, store: store, entry: entry) }
                        else { TranscriptPage(store: store, entry: entry) }
                    }
                    .padding(.top, Space.l)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.horizontal, Space.xxl).padding(.top, Space.xl).padding(.bottom, Space.xxl)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
            .onAppear { scroll(proxy) }
            .onChange(of: store.highlight) { _, _ in scroll(proxy) }
            .onChange(of: store.tab) { _, _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard store.tab == .transcript, let line = store.highlight else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { proxy.scrollTo("line-\(line)", anchor: .center) }
    }

    // title, then platform and date, attendees, times: each on its own line
    private var header: some View {
        let speakers = store.speakers
        let times = GistText.times(start: entry.start, end: entry.end, active: entry.isActive)
        return VStack(alignment: .leading, spacing: Space.s) {
            if app.renaming && entry.saved != nil {
                VStack(alignment: .leading, spacing: Space.xs) {
                    PageText(text: $newTitle, placeholder: "Title (empty for the automatic one)", size: TypeSize.title, heading: true,
                             focus: true, label: "Meeting title", onReturn: { finishRename() }, onEnd: { finishRename() })
                        .onExitCommand { app.renaming = false }
                    Rectangle().fill(Color.ink).frame(height: 1)
                }
                .onAppear { newTitle = entry.saved?.title ?? "" }
            } else {
                Text(entry.shortTitle(speakers: speakers)).font(.heading(TypeSize.title))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .onTapGesture(count: 2) { if entry.saved != nil { app.renaming = true } }
                    .help("Double-click to rename")
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(entry.platformAndDay())
                if !speakers.isEmpty {
                    Text("Attendees: " + speakers.joined(separator: ", "))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Space.xs) {
                    Text(times).foregroundStyle(Color.faint)
                    InfoMark(label: "About this meeting") { details }
                }
            }
            .font(.gist(TypeSize.small)).foregroundStyle(Color.muted).textSelection(.enabled)
        }
    }

    private func finishRename() {
        guard app.renaming else { return }
        app.renaming = false
        store.rename(newTitle)
    }

    @ViewBuilder private var details: some View {
        Text("Attendees lists only the people who spoke. Silent attendees are not recorded.")
        Text("Start and end are when gist joined and left the meeting.")
        Rule()
        if let saved = entry.saved {
            Text("Meeting code \(saved.nativeID)").textSelection(.enabled)
            Text("\(saved.lineCount) transcript lines")
        }
        if let notes = store.notes {
            Text("Notes by \(notes.engine)").textSelection(.enabled)
            Text("Written \(parseTime(notes.draftedAt).map { GistText.day($0) + " at " + GistText.clock($0) } ?? "—")" + (notes.status == "draft" ? "" : " · changed by you"))
            ForEach(notes.warnings.filter { !$0.hasPrefix("Written by a cloud model") }, id: \.self) { Text($0) }
            if notes.transcriptHash != transcriptFingerprint(store.lines) && !store.lines.isEmpty {
                Text("The transcript changed after these notes were written.")
            }
        }
    }
}

// MARK: notes

private struct NotesPage: View {
    @ObservedObject var app: AppController
    @ObservedObject var store: GistStore
    let entry: MeetingEntry
    @State private var writing: String?   // the point with the cursor

    var body: some View {
        if let notes = store.notes {
            page(notes)
        } else {
            status
        }
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if entry.isActive {
                quiet("The meeting is in progress. Notes are written when it ends.", busy: false)
            } else if store.lines.isEmpty {
                quiet("No speech was captured, so there is nothing to write notes from.", busy: false)
            } else {
                switch store.progress {
                case .writing: quiet("Writing the notes. This usually takes under a minute.", busy: true)
                case .settling: quiet("The meeting has ended. Notes start in a moment.", busy: true)
                case .waiting(let why):
                    quiet("Waiting to write the notes" + (why.isEmpty ? "." : ": " + why), busy: true)
                case .failed(let why):
                    HStack(spacing: Space.s) {
                        Text("The notes did not arrive.").font(.gist(TypeSize.body))
                        InfoMark(label: "What went wrong") { Text(why).textSelection(.enabled) }
                    }
                    Button("Retry") { store.retryNotes() }.buttonStyle(FilledButton(main: true))
                case .none: quiet("There are no notes for this meeting.", busy: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quiet(_ text: String, busy: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if busy { Pulse() }
            Text(text).font(.gist(TypeSize.body)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func page(_ notes: NoteSet) -> some View {
        let open = notes.items.filter { $0.kind == .question }
        return VStack(alignment: .leading, spacing: Space.l) {
            if case .failed(let why) = store.progress {
                HStack(spacing: Space.s) {
                    Text("A title could not be written.").font(.gist(TypeSize.detail)).foregroundStyle(Color.muted)
                    InfoMark(label: "What went wrong") { Text(why).textSelection(.enabled) }
                    Button("Retry") { store.retryNotes() }.buttonStyle(WordButton(size: TypeSize.detail))
                }
                .padding(.bottom, -Space.s)
            }
            NoteSection(title: "Summary") {
                PageText(text: Binding(get: { store.notes?.summary ?? "" }, set: { value in store.edit { $0.summary = value } }),
                         placeholder: "Write a summary", paragraphs: true, label: "Summary")
                if !open.isEmpty {
                    Text("Still open").font(.gist(TypeSize.small)).foregroundStyle(Color.muted).padding(.top, Space.s)
                    ForEach(open) { item in point(item) }
                }
            }
            ForEach([ItemKind.decision, .action, .suggestion], id: \.self) { kind in
                let items = notes.items.filter { $0.kind == kind }
                NoteSection(title: kind.heading, note: kind == .suggestion ? "gist’s ideas, not said in the meeting" : nil,
                            addLabel: "Add \(kind.rawValue)", add: items.isEmpty ? nil : { writing = store.addItem(kind) }) {
                    ForEach(items) { item in point(item) }
                    if items.isEmpty {
                        Button(kind == .suggestion ? "Add an idea" : "None noted. Add one") { writing = store.addItem(kind) }
                            .buttonStyle(WordButton(size: TypeSize.detail))
                            .padding(.leading, -Space.s)
                            .accessibilityLabel("Add \(kind.rawValue)")
                    }
                }
            }
        }
    }

    private func point(_ item: NoteItem) -> some View {
        let current = writing == item.id
        return HStack(alignment: .top, spacing: Space.s) {
            Bullet().frame(width: 16).padding(.top, 7)
            VStack(alignment: .leading, spacing: 2) {
                PageText(text: text(item.id, \.text), placeholder: "Type here", focus: current, label: item.kind.heading + " point",
                         onReturn: { writing = store.addItem(item.kind, after: item.id) },
                         onDeleteEmpty: { writing = store.removeItem(item.id) },
                         onFocus: { if writing != item.id { writing = item.id } })
                // empty owner or date fields show only while the point is being written
                if item.kind == .action && (current || !item.owner.isEmpty || !item.due.isEmpty) {
                    HStack(alignment: .center, spacing: Space.xs) {
                        if current || !item.owner.isEmpty {
                            PageText(text: text(item.id, \.owner), placeholder: "Who", size: TypeSize.detail, soft: true,
                                     label: "Owner", onFocus: { writing = item.id })
                                .frame(width: ownerWidth(item.owner))
                        }
                        if current || (!item.owner.isEmpty && !item.due.isEmpty) { Text("·").foregroundStyle(Color.faint) }
                        if current || !item.due.isEmpty {
                            PageText(text: text(item.id, \.due), placeholder: "When", size: TypeSize.detail, soft: true,
                                     label: "Due", onFocus: { writing = item.id })
                        }
                    }
                }
            }
            if !item.refs.isEmpty || !item.flags.isEmpty {
                InfoMark(label: "Where this comes from") { source(item) }
            } else {
                Color.clear.frame(width: 20, height: 1)
            }
        }
    }

    private func ownerWidth(_ owner: String) -> CGFloat {
        let text = owner.isEmpty ? "Who" : owner
        return ceil((text as NSString).size(withAttributes: [.font: Typeface.text(TypeSize.detail)]).width) + 1
    }

    private func text(_ id: String, _ field: WritableKeyPath<NoteItem, String>) -> Binding<String> {
        Binding(get: { store.notes?.items.first { $0.id == id }?[keyPath: field] ?? "" },
                set: { store.setText(id, field, $0) })
    }

    @ViewBuilder private func source(_ item: NoteItem) -> some View {
        let cited = item.refs.compactMap { key in store.lines.first { $0.key == key } }
        if item.kind == .suggestion { Text("An idea from the notes model, related to:").foregroundStyle(Color.muted) }
        ForEach(cited) { line in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("\(line.speaker) · \(line.clock)").font(.gist(TypeSize.detail, .semibold))
                    Spacer()
                    Button("Show") { store.show(line: line.key) }.buttonStyle(WordButton(size: TypeSize.detail))
                        .accessibilityLabel("Show line \(line.number) in the transcript")
                }
                Text("“\(line.text)”").lineLimit(5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text("Line \(line.number)").font(.gist(TypeSize.detail)).foregroundStyle(Color.faint)
            }
        }
        if cited.isEmpty && !item.refs.isEmpty { Text("The lines are no longer in the transcript.") }
        ForEach(item.flags, id: \.self) { Text($0).foregroundStyle(Color.muted) }
    }
}

/// A heading and what is under it. "+" appears beside the heading while the pointer is in the section.
private struct NoteSection<Content: View>: View {
    let title: String
    var note: String? = nil
    var addLabel = ""
    var add: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content
    @State private var over = false
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .center, spacing: Space.s) {
                Text(title).font(.heading(TypeSize.section)).accessibilityAddTraits(.isHeader)
                if let note { Text(note).font(.gist(TypeSize.detail)).foregroundStyle(Color.faint) }
                Spacer(minLength: 0)
                if let add {
                    Button(action: add) {
                        Image(systemName: "plus").font(.system(size: TypeSize.small)).foregroundStyle(Color.faint)
                            .frame(width: 20, height: 20).modifier(RowBackground())
                    }
                    .buttonStyle(.plain).help(addLabel).accessibilityLabel(addLabel)
                    .opacity(over ? 1 : 0.001)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { over = $0 }
    }
}

/// A small accent dot that breathes while something is being done.
private struct Pulse: View {
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Circle().fill(Color.accent)
            .frame(width: 8, height: 8).opacity(dim ? 0.35 : 1)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { dim = true } } }
    }
}

// MARK: transcript

private struct TranscriptPage: View {
    @ObservedObject var store: GistStore
    let entry: MeetingEntry

    var body: some View {
        if store.lines.isEmpty {
            Text(entry.isActive ? "Nothing has been said yet." : "No speech was captured in this meeting.")
                .font(.gist(TypeSize.body)).foregroundStyle(Color.muted)
        } else {
            LazyVStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(store.lines.enumerated()), id: \.element.number) { index, line in
                    let newTurn = index == 0 || store.lines[index - 1].speaker != line.speaker
                    VStack(alignment: .leading, spacing: Space.xs) {
                        if newTurn {
                            Text("\(line.speaker)  \(line.clock)").font(.gist(TypeSize.detail, .semibold).monospacedDigit())
                                .foregroundStyle(Color.faint)
                        }
                        Text(line.text).font(.gist(TypeSize.body)).lineSpacing(4).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Space.xs)
                            .background(RoundedRectangle(cornerRadius: Radius.row).fill(store.highlight == line.number ? Color.wash : Color.clear))
                            .padding(.horizontal, -Space.xs)
                            .help(line.clock)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, newTurn && index > 0 ? Space.m : 0)
                    .id("line-\(line.number)")
                }
            }
        }
    }
}
