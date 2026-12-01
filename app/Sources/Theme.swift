// The look: neutral greys, one sparing yellow accent, Google Sans for headings and the system font for
// everything else. See style.md. Every colour, font and control used by the windows is defined here.
import AppKit
import CoreText
import SwiftUI

private func rgb(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
            blue: CGFloat(value & 0xff) / 255, alpha: alpha)
}

private func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
    NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
}

enum Ink {
    static let bg = dynamic(rgb(0xFFFFFF), rgb(0x1E1E1E))
    static let side = dynamic(rgb(0xF6F6F6), rgb(0x262626))
    static let hover = dynamic(rgb(0xE3E3E3), rgb(0x363636))       // pointed at or selected
    static let line = dynamic(rgb(0xE0E0E0), rgb(0x363636))
    static let text = dynamic(rgb(0x222222), rgb(0xDADADA))
    static let muted = dynamic(rgb(0x5A5A5A), rgb(0xBABABA))
    static let faint = dynamic(rgb(0x707070), rgb(0x999999))
    static let accent = dynamic(rgb(0xE0AC00), rgb(0xFEDF1F))
    static let onAccent = dynamic(rgb(0x222222), rgb(0x1E1E1E))
    static let wash = dynamic(rgb(0xE0AC00, 0.28), rgb(0xFEDF1F, 0.26))  // behind words found or jumped to
    static let iconYellow = rgb(0xFEDF1F)                              // the icon's own yellow
    static let onIcon = rgb(0x1E1E1E)                                  // the icon's own dark
}

extension Color {
    static let bg = Color(nsColor: Ink.bg)
    static let side = Color(nsColor: Ink.side)
    static let hover = Color(nsColor: Ink.hover)
    static let line = Color(nsColor: Ink.line)
    static let ink = Color(nsColor: Ink.text)
    static let muted = Color(nsColor: Ink.muted)
    static let faint = Color(nsColor: Ink.faint)
    static let accent = Color(nsColor: Ink.accent)
    static let onAccent = Color(nsColor: Ink.onAccent)
    static let wash = Color(nsColor: Ink.wash)
}

/// A 4 pt grid.
enum Space {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 20, xl: CGFloat = 32, xxl: CGFloat = 48
}

enum Radius {
    static let row: CGFloat = 4, field: CGFloat = 8, large: CGFloat = 10
}

enum TypeSize {
    static let title: CGFloat = 26, section: CGFloat = 17, body: CGFloat = 15, small: CGFloat = 13, detail: CGFloat = 12
}

// MARK: the typefaces — chosen by the user, defined only here

/// Headings are Google Sans (SIL Open Font License), carried inside the app and registered for this app
/// alone. Everything else is the system font. Scripts Google Sans lacks fall back to the system's fonts.
enum Typeface {
    static let file = "Fonts/GoogleSans[GRAD,opsz,wght].ttf"

    static let descriptor: CTFontDescriptor? = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent(file),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first
    }()

    private static let cache = NSCache<NSString, NSFont>()

    static func text(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }

    /// The meeting title is weight 650, other headings 600.
    static func heading(_ size: CGFloat) -> NSFont {
        let weight: Double = size >= TypeSize.title ? 650 : 600
        let key = "\(size)" as NSString
        if let known = cache.object(forKey: key) { return known }
        guard let descriptor else { return .systemFont(ofSize: size, weight: .semibold) }
        var variation: [NSNumber: NSNumber] = [:]
        let base = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        for axis in (CTFontCopyVariationAxes(base) as? [[String: Any]]) ?? [] {
            guard let id = axis[kCTFontVariationAxisIdentifierKey as String] as? NSNumber else { continue }
            if id.intValue == 0x77676874 { variation[id] = NSNumber(value: weight) }                            // wght
            if id.intValue == 0x6F70737A,                                                                       // opsz = point size
               let low = axis[kCTFontVariationAxisMinimumValueKey as String] as? NSNumber,
               let high = axis[kCTFontVariationAxisMaximumValueKey as String] as? NSNumber {
                variation[id] = NSNumber(value: min(high.doubleValue, max(low.doubleValue, Double(size))))
            }
        }
        let styled = CTFontDescriptorCreateCopyWithAttributes(descriptor, [kCTFontVariationAttribute: variation] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(styled, size, nil) as NSFont
        cache.setObject(font, forKey: key)
        return font
    }
}

extension Font {
    static func gist(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static func heading(_ size: CGFloat) -> Font { Font(Typeface.heading(size) as CTFont) }
}

struct Rule: View {
    var body: some View { Rectangle().fill(Color.line).frame(height: 1) }
}

/// A small action in words; a grey fill appears under the pointer.
struct WordButton: ButtonStyle {
    var size: CGFloat = TypeSize.small
    func makeBody(configuration: Configuration) -> some View { Words(configuration: configuration, size: size) }
    private struct Words: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        @Environment(\.isEnabled) private var enabled
        @State private var over = false
        var body: some View {
            configuration.label.font(.gist(size, .medium)).foregroundStyle(enabled ? Color.muted : Color.faint)
                .padding(.horizontal, Space.s).padding(.vertical, Space.xs)
                .background(RoundedRectangle(cornerRadius: Radius.row).fill(over && enabled ? Color.hover : Color.clear))
                .opacity(configuration.isPressed ? 0.6 : 1)
                .contentShape(Rectangle())
                .onHover { over = $0 }
        }
    }
}

/// A button with a grey fill (secondary) or, for the one main action of a view, the accent.
struct FilledButton: ButtonStyle {
    var main = false
    func makeBody(configuration: Configuration) -> some View { Filled(configuration: configuration, main: main) }
    private struct Filled: View {
        let configuration: ButtonStyleConfiguration
        let main: Bool
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label.font(.gist(TypeSize.small, .medium))
                .foregroundStyle(!enabled ? Color.faint : main ? Color.onAccent : Color.ink)
                .padding(.horizontal, Space.m).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: Radius.field).fill(!enabled ? Color.clear : main ? Color.accent : Color.hover))
                .overlay(RoundedRectangle(cornerRadius: Radius.field).stroke(enabled ? Color.clear : Color.line, lineWidth: 1))
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(Rectangle())
        }
    }
}

/// A row that can be pointed at and selected.
struct RowBackground: ViewModifier {
    var selected = false
    @State private var over = false
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: Radius.row).fill(selected ? Color.hover : over ? Color.hover.opacity(0.55) : Color.clear))
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

/// A small circled "i" that opens detail the page does not need.
struct InfoMark<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: TypeSize.small))
                .foregroundStyle(open ? Color.ink : Color.faint)
                .frame(width: 16, height: 16)
                .background(RoundedRectangle(cornerRadius: Radius.row).fill(open ? Color.hover : Color.clear))
                .padding(2).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Space.s) { content() }
                .font(.gist(TypeSize.detail)).foregroundStyle(Color.ink)
                .padding(Space.m).frame(width: 340, alignment: .leading)
                .background(Color.side)
                .tint(Color.ink)
        }
    }
}

/// The round bullet of a point.
struct Bullet: View {
    var body: some View { Circle().fill(Color.faint).frame(width: 5, height: 5) }
}

/// A labelled choice from a short list: a field that opens the system's menu.
struct Dropdown<Value: Hashable>: View {
    let label: String
    let options: [(Value, String)]
    @Binding var selection: Value
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        let current = options.first { $0.0 == selection }?.1 ?? ""
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(label).font(.gist(TypeSize.detail, .semibold)).foregroundStyle(Color.muted)
            Menu {
                Picker(label, selection: $selection) {
                    ForEach(options, id: \.0) { value, title in Text(title).tag(value) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: Space.s) {
                    Text(current).font(.gist(TypeSize.small))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.faint)
                }
                .foregroundStyle(enabled ? Color.ink : Color.faint)
                .padding(.horizontal, Space.m).frame(maxWidth: .infinity).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: Radius.field).fill(enabled ? Color.side : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: Radius.field).stroke(Color.line, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel(label).accessibilityValue(current)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A tick box.
struct TickBox: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.row).fill(configuration.isOn ? Color.accent : Color.clear)
                    RoundedRectangle(cornerRadius: Radius.row).stroke(configuration.isOn ? Color.accent : Color.faint, lineWidth: 1)
                    if configuration.isOn {
                        Path { path in path.move(to: CGPoint(x: 3, y: 7.5)); path.addLine(to: CGPoint(x: 6, y: 10.5)); path.addLine(to: CGPoint(x: 11, y: 3.5)) }
                            .stroke(Color.onAccent, lineWidth: 1.6)
                    }
                }
                .frame(width: 14, height: 14).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                configuration.label.fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        .accessibilityValue(configuration.isOn ? "ticked" : "not ticked")
    }
}

/// A row of words, one of them underlined in the accent.
struct WordTabs<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var body: some View {
        HStack(spacing: Space.l) {
            ForEach(options, id: \.0) { value, title in
                Button { selection = value } label: {
                    Text(title).font(.gist(TypeSize.small, selection == value ? .semibold : .regular))
                        .foregroundStyle(selection == value ? Color.ink : Color.faint)
                        .padding(.bottom, Space.s)
                        .overlay(alignment: .bottom) { Rectangle().fill(selection == value ? Color.accent : Color.clear).frame(height: 2) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
    }
}

// MARK: writing on the page

/// Text typed straight onto the page: no box, grows with its words, saves as you type.
struct PageText: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    var size: CGFloat = TypeSize.body
    var heading = false
    var soft = false
    var paragraphs = false                 // Return starts a new paragraph instead of a new point
    var focus = false
    var label = ""
    var onReturn: (() -> Void)?
    var onDeleteEmpty: (() -> Void)?
    var onFocus: (() -> Void)?
    var onEnd: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> GrowingTextView {
        let view = GrowingTextView(frame: .zero)
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.size = NSSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.insertionPointColor = Ink.text
        view.selectedTextAttributes = [.backgroundColor: Ink.wash, .foregroundColor: Ink.text]
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apply(to: view)
        view.string = text
        view.restyle()
        return view
    }

    func updateNSView(_ view: GrowingTextView, context: Context) {
        context.coordinator.parent = self
        apply(to: view)
        if view.string != text && !view.hasMarkedText() {
            view.string = text
        }
        view.restyle()
        if focus && !context.coordinator.focused {
            context.coordinator.focused = true
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
        if !focus { context.coordinator.focused = false }
    }

    private func apply(to view: GrowingTextView) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = size >= TypeSize.body ? 4 : 2
        view.attributes = [.font: heading ? Typeface.heading(size) : Typeface.text(size), .foregroundColor: soft ? Ink.faint : Ink.text, .paragraphStyle: style]
        view.placeholder = placeholder
        view.setAccessibilityLabel(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: GrowingTextView, context: Context) -> CGSize? {
        // takes whatever width it is offered; asked for its ideal width, a full line of the page
        let offered = proposal.width ?? 560
        let width = offered.isFinite ? max(offered, 24) : 560
        return CGSize(width: width, height: nsView.height(for: width))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PageText
        var focused = false
        init(_ parent: PageText) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? GrowingTextView, !view.hasMarkedText() else { return }
            parent.text = view.string
            view.invalidateIntrinsicContentSize()
        }
        func textDidBeginEditing(_ notification: Notification) { parent.onFocus?() }
        func textDidEndEditing(_ notification: Notification) { parent.onEnd?() }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) && !parent.paragraphs {
                if let onReturn = parent.onReturn { onReturn() } else { view.window?.makeFirstResponder(nil) }
                return true
            }
            if selector == #selector(NSResponder.deleteBackward(_:)) && view.string.isEmpty, let remove = parent.onDeleteEmpty {
                remove()
                return true
            }
            if selector == #selector(NSResponder.insertTab(_:)) { view.window?.selectNextKeyView(nil); return true }
            if selector == #selector(NSResponder.insertBacktab(_:)) { view.window?.selectPreviousKeyView(nil); return true }
            return false
        }
    }
}

final class GrowingTextView: NSTextView {
    var placeholder = ""
    var attributes: [NSAttributedString.Key: Any] = [:]

    func restyle() {
        typingAttributes = attributes
        if let storage = textStorage, storage.length > 0, !hasMarkedText() {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        needsDisplay = true
    }

    /// Measured apart from the view, so that asking about a width never changes the view.
    func height(for width: CGFloat) -> CGFloat {
        let sample = string.isEmpty ? (placeholder.isEmpty ? " " : placeholder) : string + (string.hasSuffix("\n") ? " " : "")
        let storage = NSTextStorage(string: sample, attributes: attributes)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        textContainer?.size = NSSize(width: newSize.width, height: CGFloat.greatestFiniteMagnitude)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholder.isEmpty {
            var faded = attributes
            faded[.foregroundColor] = Ink.faint.withAlphaComponent(0.8)
            NSAttributedString(string: placeholder, attributes: faded)
                .draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
}
