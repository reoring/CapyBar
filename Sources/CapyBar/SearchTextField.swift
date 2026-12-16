import AppKit
import SwiftUI

/// The panel's search field: a plain AppKit text field, so typing works as in any text
/// field, in every language. Input methods compose (Japanese, Chinese, Korean), dead keys
/// put accents on letters, ⌥ letters type, holding a key offers its accented letters,
/// and the system places their windows by the text.
///
/// The panel's own keys (the arrows, Return, Tab, Escape, Space) are taken before the
/// field by the key monitor in `StatusItemController`, which hands it only the keys that
/// may type. While an input method composes, every key goes to the field; a key it leaves
/// alone comes back to the panel through `onCommand`. The field stays in the panel while
/// its row is folded away (`PanelView`), so the first letter typed lands in it.
@MainActor
final class SearchTextField: NSTextField, NSTextFieldDelegate {
    /// The text changed: what the field holds less what an input method still composes,
    /// and whether one does.
    var onEdit: (_ text: String, _ isComposing: Bool) -> Void = { _, _ in }
    /// A command the field was asked for (`moveDown:`, `insertNewline:`): true when the
    /// panel took it.
    var onCommand: (Selector) -> Bool = { _ in false }

    /// The field's font, also for the grey rest drawn after its text (`PanelView`). The
    /// text starts right at the field's left edge.
    static let textFont = NSFont.preferredFont(forTextStyle: .body)

    /// Off from `stopEditing` until the field takes the keys again: an input method that
    /// commits late, as it lets go of the panel, must not bring text back into a panel
    /// that closed.
    private var isListening = false

    init() {
        super.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        font = Self.textFont
        placeholderString = "Search"
        setAccessibilityLabel("Search")
        lineBreakMode = .byClipping
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        delegate = self
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    private var editor: NSTextView? { currentEditor() as? NSTextView }

    /// An input method is in the middle of something in the field.
    var isComposing: Bool { editor?.hasMarkedText() ?? false }

    /// Makes the field take the keys. Taking them selects all of a field's text, so the
    /// caret goes back to the end, where typing goes on.
    func takeFocus() {
        isListening = true
        guard let window, editor == nil || window.firstResponder !== editor else { return }
        window.makeFirstResponder(self)
        editor?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0)
    }

    /// Shows `query`, which the panel changed itself (Tab, Escape, Space) or cut to its
    /// length limit. Never while an input method composes: what it composes would be lost.
    func show(_ query: String) {
        guard !isComposing, stringValue != query else { return }
        // An input method may hold on to what it last typed (Korean rewrites its last
        // syllable): it starts afresh on the new text.
        editor?.inputContext?.discardMarkedText()
        stringValue = query
        editor?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
    }

    /// Drops what an input method is composing, so it never comes back into a search
    /// that was cleared.
    func discardComposition() {
        guard let editor, editor.hasMarkedText() else { return }
        editor.inputContext?.discardMarkedText()
        // Empty marked text takes what was composed out of the field.
        editor.setMarkedText(
            "", selectedRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// The panel closed: nothing composed or typed is kept.
    func stopEditing() {
        isListening = false
        discardComposition()
        window?.makeFirstResponder(nil)
        stringValue = ""
    }

    /// Reads the field again and reports it, also when it didn't say it changed (an input
    /// method that only commits what it composed).
    func report() {
        guard isListening, let editor else { return }
        var text = editor.string as NSString
        let marked = editor.markedRange()
        let isComposing = editor.hasMarkedText() && marked.location != NSNotFound
        if isComposing, NSMaxRange(marked) <= text.length {
            text = text.replacingCharacters(in: marked, with: "") as NSString
        }
        onEdit(text as String, isComposing)
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        report()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        onCommand(commandSelector)
    }
}

/// Puts the panel's one `SearchTextField` into the search row and keeps it showing the
/// query.
struct SearchTextFieldHost: NSViewRepresentable {
    let field: SearchTextField
    let query: String

    func makeNSView(context: Context) -> SearchTextField { field }

    func updateNSView(_ nsView: SearchTextField, context: Context) {
        nsView.show(query)
    }

    /// As wide as the row allows, as tall as a line of text.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SearchTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: nsView.intrinsicContentSize.height)
    }
}
